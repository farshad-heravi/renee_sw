#!/usr/bin/env python3
"""Relocalize the rover on demand: std_srvs/Trigger /relocalize and /relocalize_global.

Republishes the current localization estimate (TF map_frame -> base_frame) on /initialpose
(PoseWithCovarianceStamped, planar covariance), so slam_toolbox (localization mode) restarts its
scan matching from where the robot is believed to be, then waits settle_s for the estimate to
settle. Meant to be called right before a task that uses robot_map, e.g. the grasp BT
(CallTrigger service_name="/relocalize") before aligning the Campetella or detecting.

Response: success=false if the TF is unavailable before/after (timeout_s); the message gives the
correction applied by the relocalization (dx, dy in m, dyaw in deg), and whether it was above
warn_jump_m (localization jumped: anything in robot_map, e.g. the Campetella, needs updating).

/relocalize_global finds the pose with NO initial guess, for when the robot is lost (e.g. slam_toolbox
started near the map origin): the current scans (scan_topics, in base_frame via TF) are matched
against the whole /map (likelihood field over every free cell and yaw, then ICP), the scan support
around machine_frame (e.g. the Campetella stands) is reported, and if the ICP inlier ratio is
>= min_inlier_ratio the pose is published on /initialpose (same covariance and settle_s as above).
Otherwise success=false with the numbers and nothing is published. Ambiguous (symmetric) maps can
give a wrong but confident pose: check the machine support and the jump in the response.

    relocalize_service --ros-args -p map_frame:=robot_map -p base_frame:=robot_base_footprint
    ros2 service call /relocalize_global std_srvs/srv/Trigger

Author: Alexis Fraudita (alexis.fraudita@iit.it)
"""
import math
import threading
import time
from typing import List, Optional, Tuple

import numpy as np
import rclpy
from geometry_msgs.msg import PoseWithCovarianceStamped
from nav_msgs.msg import OccupancyGrid
from rclpy.callback_groups import ReentrantCallbackGroup
from rclpy.executors import MultiThreadedExecutor
from rclpy.node import Node
from rclpy.qos import DurabilityPolicy, QoSProfile, ReliabilityPolicy, qos_profile_sensor_data
from rclpy.time import Time
from sensor_msgs.msg import LaserScan
from std_srvs.srv import Trigger
import tf2_ros

from renee_bringup_utils import scan_map_match as smm

# Global relocalization constants (tuned for the 0.1 m map and the RB-Vogui 2D lasers).
FIELD_SIGMA_M = 0.1      # likelihood field width: about the map resolution
ICP_ITERATIONS = 30
ICP_MAX_PAIR_M = 0.3     # scan point / map cell pairs farther than this are ignored by ICP
MACHINE_RADIUS_M = 3.0   # scan points within this of machine_frame are checked against the map
MACHINE_TOL_M = 0.1      # a scan point this close to an occupied cell supports the map


def _yaw(q) -> float:
    return math.atan2(2.0 * (q.w * q.z + q.x * q.y), 1.0 - 2.0 * (q.y * q.y + q.z * q.z))


def _rotation_matrix(q) -> np.ndarray:
    """3x3 rotation of a geometry_msgs Quaternion (x, y, z, w)."""
    x, y, z, w = q.x, q.y, q.z, q.w
    return np.array([[1 - 2 * (y * y + z * z), 2 * (x * y - w * z), 2 * (x * z + w * y)],
                     [2 * (x * y + w * z), 1 - 2 * (x * x + z * z), 2 * (y * z - w * x)],
                     [2 * (x * z - w * y), 2 * (y * z + w * x), 1 - 2 * (x * x + y * y)]])


class RelocalizeService(Node):
    """Trigger service republishing the current pose estimate as /initialpose."""

    def __init__(self) -> None:
        super().__init__('relocalize_service')
        self.map_frame = str(self.declare_parameter('map_frame', 'robot_map').value)
        self.base_frame = str(self.declare_parameter('base_frame', 'robot_base_footprint').value)
        self.settle_s = float(self.declare_parameter('settle_s', 2.0).value)
        self.timeout_s = float(self.declare_parameter('timeout_s', 5.0).value)
        self.std_xy = float(self.declare_parameter('std_xy_m', 0.05).value)
        self.std_yaw = math.radians(float(self.declare_parameter('std_yaw_deg', 3.0).value))
        self.warn_jump = float(self.declare_parameter('warn_jump_m', 0.02).value)
        self.scan_topics: List[str] = list(self.declare_parameter(
            'scan_topics', ['/robot/front_laser/scan_filtered', '/robot/rear_laser/scan_filtered']).value)
        self.machine_frame = str(self.declare_parameter('machine_frame', 'campetella_base_link').value)
        self.min_inlier_ratio = float(self.declare_parameter('min_inlier_ratio', 0.6).value)
        self.yaw_step_deg = float(self.declare_parameter('yaw_step_deg', 2.0).value)
        if self.settle_s < 0.0 or self.timeout_s <= 0.0 or self.std_xy <= 0.0 or self.std_yaw <= 0.0:
            raise ValueError('settle_s >= 0, timeout_s, std_xy_m and std_yaw_deg > 0 required')
        if not self.scan_topics or not 0.0 < self.min_inlier_ratio <= 1.0 or not 0.0 < self.yaw_step_deg <= 30.0:
            raise ValueError('scan_topics non-empty, min_inlier_ratio in (0, 1], yaw_step_deg in (0, 30] required')
        self._tf = tf2_ros.Buffer()
        self._listener = tf2_ros.TransformListener(self._tf, self)
        self._pub = self.create_publisher(PoseWithCovarianceStamped, '/initialpose', 1)
        self._busy = threading.Lock()
        group = ReentrantCallbackGroup()
        self.create_service(Trigger, '/relocalize', self._handle, callback_group=group)
        self.create_service(Trigger, '/relocalize_global', self._handle_global, callback_group=group)
        # Last map (precomputed once per message) and last scan of each topic.
        self._map: Optional[dict] = None
        self._scans: dict = {}
        latched = QoSProfile(depth=1, reliability=ReliabilityPolicy.RELIABLE,
                             durability=DurabilityPolicy.TRANSIENT_LOCAL)
        self.create_subscription(OccupancyGrid, '/map', self._on_map, latched, callback_group=group)
        for topic in self.scan_topics:
            self.create_subscription(LaserScan, topic, lambda m, t=topic: self._scans.__setitem__(t, (time.monotonic(), m)),
                                     qos_profile_sensor_data, callback_group=group)
        self.get_logger().info(f'/relocalize and /relocalize_global ready ({self.map_frame} -> {self.base_frame})')

    def _on_map(self, msg: OccupancyGrid) -> None:
        """Keep the grid with its likelihood field, free mask and occupied points (map_frame)."""
        occupied, free = smm.occupancy_from_grid(msg.data, msg.info.width, msg.info.height)
        res = msg.info.resolution
        origin = (msg.info.origin.position.x, msg.info.origin.position.y)
        self._map = {'resolution': res, 'origin': origin, 'free': free,
                     'field': smm.likelihood_field(occupied, res, FIELD_SIGMA_M),
                     'occupied_points': smm.cell_centers(occupied, origin, res)}
        self.get_logger().info(f'map received: {msg.info.width}x{msg.info.height} at {res} m, '
                               f'{len(self._map["occupied_points"])} occupied cells')

    def _scan_points(self) -> Tuple[np.ndarray, List[str]]:
        """Fresh scans (age <= timeout_s) as (N, 2) points in base_frame, and the topics used."""
        pts, used = [], []
        for topic, (stamp, scan) in list(self._scans.items()):
            if time.monotonic() - stamp > self.timeout_s:
                continue
            try:
                t = self._tf.lookup_transform(self.base_frame, scan.header.frame_id, Time()).transform
            except tf2_ros.TransformException as exc:
                self.get_logger().warn(f'no TF {self.base_frame} -> {scan.header.frame_id}: {exc}')
                continue
            r = np.asarray(scan.ranges, dtype=float)
            a = scan.angle_min + scan.angle_increment * np.arange(len(r))
            ok = np.isfinite(r) & (r >= scan.range_min) & (r <= scan.range_max)
            # Full 3D rotation of the laser frame: the rover's lasers are mounted upside down
            # (roll = pi), so the yaw alone would mirror the scan. Planar result: drop z.
            local = np.column_stack((r[ok] * np.cos(a[ok]), r[ok] * np.sin(a[ok]), np.zeros(int(ok.sum()))))
            rot = _rotation_matrix(t.rotation)
            pts.append((local @ rot.T)[:, :2] + (t.translation.x, t.translation.y))
            used.append(topic)
        return (np.vstack(pts) if pts else np.empty((0, 2))), used

    def _pose(self) -> Optional[Tuple[float, float, float, object]]:
        """Current (x, y, yaw, transform) of base_frame in map_frame, or None after timeout_s."""
        deadline = time.monotonic() + self.timeout_s
        while time.monotonic() < deadline:
            try:
                t = self._tf.lookup_transform(self.map_frame, self.base_frame, Time()).transform
                return t.translation.x, t.translation.y, _yaw(t.rotation), t
            except tf2_ros.TransformException:
                time.sleep(0.1)
        return None

    def _handle(self, _req: Trigger.Request, res: Trigger.Response) -> Trigger.Response:
        if not self._busy.acquire(blocking=False):
            res.success, res.message = False, 'a relocalization is already running'
            return res
        try:
            before = self._pose()
            if before is None:
                res.success, res.message = False, f'no TF {self.map_frame} -> {self.base_frame}'
                self.get_logger().warn(res.message)
                return res
            msg = PoseWithCovarianceStamped()
            msg.header.frame_id = self.map_frame
            msg.header.stamp = self.get_clock().now().to_msg()
            msg.pose.pose.position.x = before[3].translation.x
            msg.pose.pose.position.y = before[3].translation.y
            msg.pose.pose.orientation = before[3].rotation
            cov = [0.0] * 36
            cov[0] = cov[7] = self.std_xy ** 2
            cov[35] = self.std_yaw ** 2
            msg.pose.covariance = cov
            self._pub.publish(msg)
            time.sleep(self.settle_s)
            after = self._pose()
            if after is None:
                res.success, res.message = False, f'TF {self.map_frame} -> {self.base_frame} lost after /initialpose'
                self.get_logger().warn(res.message)
                return res
            dx, dy = after[0] - before[0], after[1] - before[1]
            dyaw = math.degrees(math.atan2(math.sin(after[2] - before[2]), math.cos(after[2] - before[2])))
            jump = math.hypot(dx, dy)
            res.success = True
            res.message = (f'relocalized at ({after[0]:.3f}, {after[1]:.3f}, {math.degrees(after[2]):.1f} deg); '
                           f'correction dx {dx:+.3f} dy {dy:+.3f} m, dyaw {dyaw:+.2f} deg'
                           + (' (jump: update what is anchored to the map)' if jump > self.warn_jump else ''))
            self.get_logger().info(res.message)
            return res
        finally:
            self._busy.release()


    def _handle_global(self, _req: Trigger.Request, res: Trigger.Response) -> Trigger.Response:
        if not self._busy.acquire(blocking=False):
            res.success, res.message = False, 'a relocalization is already running'
            return res
        try:
            res.success, res.message = self._relocalize_global()
            (self.get_logger().info if res.success else self.get_logger().warn)(res.message)
            return res
        finally:
            self._busy.release()

    def _relocalize_global(self) -> Tuple[bool, str]:
        """Match the scans against the whole map, publish /initialpose if accepted; (success, message)."""
        grid = self._map
        if grid is None:
            return False, 'no /map received yet'
        points, used = self._scan_points()
        if len(points) < 20:
            return False, f'not enough fresh scan points ({len(points)}) on {self.scan_topics}'
        res_m, origin = grid['resolution'], grid['origin']
        try:
            x, y, yaw, score = smm.global_match(points, grid['field'], grid['free'], origin, res_m, self.yaw_step_deg)
        except ValueError as exc:
            return False, f'global match failed: {exc}'
        x, y, yaw, rms, inliers = smm.refine_icp(points, grid['occupied_points'], x, y, yaw,
                                                 ICP_ITERATIONS, ICP_MAX_PAIR_M)
        stats = (f'pose ({x:.3f}, {y:.3f}, {math.degrees(yaw):.1f} deg); match score {score:.2f}; '
                 f'ICP rms {rms * 100:.1f} cm, inliers {inliers * 100:.0f}% of {len(points)} points ({", ".join(used)})')
        # Machine region check: does the scan agree with the map around the machine?
        machine = '; machine check skipped (no TF %s -> %s)' % (self.map_frame, self.machine_frame)
        try:
            m = self._tf.lookup_transform(self.map_frame, self.machine_frame, Time()).transform.translation
            c, s = math.cos(yaw), math.sin(yaw)
            in_map = np.column_stack((c * points[:, 0] - s * points[:, 1] + x, s * points[:, 0] + c * points[:, 1] + y))
            n, ratio = smm.region_support(in_map, grid['occupied_points'], (m.x, m.y), MACHINE_RADIUS_M, MACHINE_TOL_M)
            machine = f'; machine support {n} points, {ratio * 100:.0f}% on the map'
        except tf2_ros.TransformException:
            pass
        if inliers < self.min_inlier_ratio:
            return False, f'rejected (inliers < {self.min_inlier_ratio * 100:.0f}%): {stats}{machine}'
        try:
            prev = self._tf.lookup_transform(self.map_frame, self.base_frame, Time()).transform
            jump = (f'; jump vs previous estimate {math.hypot(x - prev.translation.x, y - prev.translation.y):.2f} m, '
                    f'{math.degrees(math.atan2(math.sin(yaw - _yaw(prev.rotation)), math.cos(yaw - _yaw(prev.rotation)))):+.1f} deg')
        except tf2_ros.TransformException:
            jump = ''
        msg = PoseWithCovarianceStamped()
        msg.header.frame_id = self.map_frame
        msg.header.stamp = self.get_clock().now().to_msg()
        msg.pose.pose.position.x, msg.pose.pose.position.y = x, y
        msg.pose.pose.orientation.z, msg.pose.pose.orientation.w = math.sin(yaw / 2.0), math.cos(yaw / 2.0)
        cov = [0.0] * 36
        cov[0] = cov[7] = self.std_xy ** 2
        cov[35] = self.std_yaw ** 2
        msg.pose.covariance = cov
        self._pub.publish(msg)
        time.sleep(self.settle_s)
        return True, f'published /initialpose: {stats}{machine}{jump}'


def main() -> None:
    rclpy.init()
    node = RelocalizeService()
    executor = MultiThreadedExecutor(num_threads=4)
    executor.add_node(node)
    try:
        executor.spin()
    except KeyboardInterrupt:
        pass
    finally:
        node.destroy_node()
        if rclpy.ok():
            rclpy.shutdown()


if __name__ == '__main__':
    main()

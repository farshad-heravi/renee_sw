"""ROS2 bridge to the WiFi screwdriver.

  service  ~/set_mode  (screwdriver_interfaces/srv/SetMode)
  topic    ~/status    (screwdriver_interfaces/msg/Status, 2 Hz)

With the default node name these are /screwdriver/set_mode and /screwdriver/status.
"""
import rclpy
from rclpy.callback_groups import MutuallyExclusiveCallbackGroup, ReentrantCallbackGroup
from rclpy.executors import ExternalShutdownException, MultiThreadedExecutor
from rclpy.node import Node

from screwdriver_interfaces.msg import Status
from screwdriver_interfaces.srv import SetMode

from .protocol import (FLAG_BOOT_BROWNOUT, FLAG_BOOT_WATCHDOG, FLAG_FAILSAFE, FLAG_LOW_BATT,
                       FLAG_MAX_ON, FLAG_SAVED, FLAG_SERVO_ON, MODE_NAMES, ScrewdriverLink)


class ScrewdriverBridge(Node):

    def __init__(self):
        super().__init__('screwdriver')
        host = self.declare_parameter('host', '192.168.0.150').value
        port = self.declare_parameter('port', 4210).value
        status_rate = self.declare_parameter('status_rate_hz', 2.0).value
        self.link = ScrewdriverLink(
            host, port,
            heartbeat_period=self.declare_parameter('heartbeat_period', 0.25).value,
            ack_timeout=self.declare_parameter('ack_timeout', 0.3).value,
            retries=self.declare_parameter('retries', 5).value,
            link_timeout=self.declare_parameter('link_timeout', 1.5).value,
            completion_margin=self.declare_parameter('completion_margin', 2.0).value,
            log=self._link_log)
        self.link.start()

        self._status_pub = self.create_publisher(Status, '~/status', 10)
        # reentrant: a long timed run must not block an IDLE request or the status timer
        self.create_service(SetMode, '~/set_mode', self._on_set_mode,
                            callback_group=ReentrantCallbackGroup())
        self.create_timer(1.0 / status_rate, self._publish_status,
                          callback_group=MutuallyExclusiveCallbackGroup())
        self._link_was_ok = None
        self.get_logger().info(f'bridging to screwdriver at {host}:{port}')

    def _publish_status(self):
        ok = self.link.link_ok
        if ok != self._link_was_ok:
            if ok:
                self.get_logger().info('screwdriver link up')
            else:
                self.get_logger().warn('screwdriver link DOWN (no messages from the board)')
            self._link_was_ok = ok

        msg = Status()
        msg.stamp = self.get_clock().now().to_msg()
        msg.link_ok = ok
        st = self.link.status
        if st is not None:
            msg.state = st.state
            msg.state_name = MODE_NAMES[st.state] if st.state < len(MODE_NAMES) else str(st.state)
            msg.servo_angle_deg = st.angle_deg
            msg.battery_mv = st.battery_mv
            msg.low_battery = bool(st.flags & FLAG_LOW_BATT)
            msg.servo_powered = bool(st.flags & FLAG_SERVO_ON)
            msg.failsafe_tripped = bool(st.flags & FLAG_FAILSAFE)
            msg.max_on_tripped = bool(st.flags & FLAG_MAX_ON)
            msg.settings_saved = bool(st.flags & FLAG_SAVED)
            msg.rebooted_supply_dip = bool(st.flags & FLAG_BOOT_BROWNOUT)
            msg.rebooted_watchdog = bool(st.flags & FLAG_BOOT_WATCHDOG)
        else:
            msg.state_name = 'UNKNOWN'
        self._status_pub.publish(msg)

    def _on_set_mode(self, request, response):
        name = MODE_NAMES[request.mode] if request.mode < len(MODE_NAMES) else str(request.mode)
        self.get_logger().info(f'set_mode {name} duration {request.duration_s:.2f} s')
        try:
            result = self.link.set_mode(request.mode, request.duration_s)
            response.success, response.state, response.message = (
                result.success, result.state, result.message)
        except TimeoutError as e:
            response.success, response.state = False, self.link.state
            response.message = f'screwdriver not reachable: {e}'
        # separate call sites: rclpy refuses different severities from one logging line
        if response.success:
            self.get_logger().info(f'set_mode {name}: {response.message}')
        else:
            self.get_logger().warn(f'set_mode {name}: {response.message}')
        return response

    def _link_log(self, level, msg):
        if level == 'warn':
            self.get_logger().warn(msg)
        elif level == 'error':
            self.get_logger().error(msg)
        else:
            self.get_logger().info(msg)

    def destroy_node(self):
        self.link.stop(release=True)                 # leave the screwdriver in IDLE
        super().destroy_node()


def main(args=None):
    rclpy.init(args=args)
    node = ScrewdriverBridge()
    executor = MultiThreadedExecutor()
    executor.add_node(node)
    try:
        executor.spin()
    except (KeyboardInterrupt, ExternalShutdownException):
        pass
    finally:
        node.destroy_node()
        rclpy.try_shutdown()


if __name__ == '__main__':
    main()

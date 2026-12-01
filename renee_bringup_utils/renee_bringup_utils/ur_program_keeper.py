"""Restart the UR headless control program after the pendant goes Local -> Remote.

Switching the pendant to Local stops or pauses the driver's URScript; back in Remote nothing
restarts it, so every trajectory is rejected or hangs. A paused program still counts as "running" for
the driver, but its speed scaling stays at 0. This node resends the program when it is stopped, or
"running" with speed scaling 0 for PAUSE_TIMEOUT, once the robot is in Remote control, powered
(robot mode RUNNING) and safety mode NORMAL. It never acts after an E-stop / protective stop:
those must be cleared on the pendant first, then it resends on its own.
It does nothing while /ur_program_keeper/pause (latched Bool) is true: the RunUrProgram BT node sets it
while a pendant .urp runs, because resending the driver program would stop that program.
"""
import time

import rclpy
from rclpy.executors import ExternalShutdownException
from rclpy.node import Node
from rclpy.qos import DurabilityPolicy, QoSProfile, ReliabilityPolicy
from std_msgs.msg import Bool, Float64
from std_srvs.srv import Trigger
from ur_dashboard_msgs.msg import RobotMode, SafetyMode
from ur_dashboard_msgs.srv import IsInRemoteControl

ROBOT_RUNNING, SAFETY_NORMAL = 7, 1
RESEND_COOLDOWN = 15.0  # s
PAUSE_TIMEOUT = 5.0  # s at speed scaling 0 with the program "running" = paused


def should_resend(program_running, robot_mode, safety_mode, zero_scaling_for=0.0):
    if robot_mode != ROBOT_RUNNING or safety_mode != SAFETY_NORMAL:
        return False
    return program_running is False or (program_running is True and zero_scaling_for >= PAUSE_TIMEOUT)


class UrProgramKeeper(Node):

    def __init__(self):
        super().__init__('ur_program_keeper')
        self.program_running = self.robot_mode = self.safety_mode = None
        self.busy = False
        self.paused = False      # a BT node runs a pendant program: do not resend the driver program
        self.last_resend = -1e9
        self.zero_since = None   # monotonic time speed scaling dropped to 0, None while > 0
        # the driver publishes these latched and only on change
        latched = QoSProfile(depth=1, durability=DurabilityPolicy.TRANSIENT_LOCAL,
                             reliability=ReliabilityPolicy.RELIABLE)
        ns = '/io_and_status_controller/'
        self.create_subscription(Bool, ns + 'robot_program_running',
                                 lambda m: setattr(self, 'program_running', m.data), latched)
        self.create_subscription(RobotMode, ns + 'robot_mode',
                                 lambda m: setattr(self, 'robot_mode', m.mode), latched)
        self.create_subscription(SafetyMode, ns + 'safety_mode',
                                 lambda m: setattr(self, 'safety_mode', m.mode), latched)
        self.create_subscription(Bool, '/ur_program_keeper/pause',
                                 lambda m: setattr(self, 'paused', m.data), latched)
        self.create_subscription(Float64, '/speed_scaling_state_broadcaster/speed_scaling', self.on_scaling, 1)
        self.remote = self.create_client(IsInRemoteControl, '/dashboard_client/is_in_remote_control')
        self.connect = self.create_client(Trigger, '/dashboard_client/connect')
        self.resend = self.create_client(Trigger, ns + 'resend_robot_program')
        self.create_timer(self.declare_parameter('period', 2.0).value, self.tick)

    def on_scaling(self, msg):
        if msg.data > 0.0:
            self.zero_since = None
        elif self.zero_since is None:
            self.zero_since = time.monotonic()

    def tick(self):
        if self.paused:
            return
        # the program needs a few seconds to report running: don't resend it again meanwhile
        if time.monotonic() - self.last_resend < RESEND_COOLDOWN:
            return
        zero_for = 0.0 if self.zero_since is None else time.monotonic() - self.zero_since
        if self.busy or not should_resend(self.program_running, self.robot_mode, self.safety_mode, zero_for):
            return
        if not (self.remote.service_is_ready() and self.resend.service_is_ready()):
            return
        self.busy = True
        self.remote.call_async(IsInRemoteControl.Request()).add_done_callback(self.on_remote)

    def on_remote(self, future):
        res = future.result()
        if res is not None and not res.success:
            # the robot drops the dashboard socket on a Local/Remote switch and the client never reconnects
            self.get_logger().info('dashboard server not connected -> reconnecting')
            self.connect.call_async(Trigger.Request()).add_done_callback(self.on_connect)
            return
        if res is None or not res.remote_control:
            self.busy = False   # still Local: check again next tick
            return
        self.get_logger().warning(f'robot program {"paused" if self.program_running else "stopped"} '
                                  'while in Remote control -> resending it')
        self.last_resend = time.monotonic()
        self.resend.call_async(Trigger.Request()).add_done_callback(self.on_resend)

    def on_connect(self, future):
        res = future.result()
        if res is None or not res.success:
            self.get_logger().warning(f'dashboard reconnect failed: {res.message if res else "no reply"}')
        self.busy = False       # retry the remote check next tick

    def on_resend(self, future):
        res = future.result()
        if res is None or not res.success:
            self.get_logger().error(f'resend_robot_program failed: {res.message if res else "no reply"}')
        else:
            self.get_logger().info('robot program resent')
        self.busy = False


def main():
    rclpy.init()
    try:
        rclpy.spin(UrProgramKeeper())
    except (KeyboardInterrupt, ExternalShutdownException):
        pass


if __name__ == '__main__':
    main()

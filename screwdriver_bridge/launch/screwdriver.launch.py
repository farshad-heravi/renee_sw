import os

from ament_index_python.packages import get_package_share_directory
from launch import LaunchDescription
from launch_ros.actions import Node


def generate_launch_description():
    params = os.path.join(get_package_share_directory('screwdriver_bridge'),
                          'config', 'screwdriver.yaml')
    return LaunchDescription([
        Node(package='screwdriver_bridge', executable='bridge', name='screwdriver',
             parameters=[params], output='screen'),
    ])

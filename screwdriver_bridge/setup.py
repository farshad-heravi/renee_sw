from glob import glob
from setuptools import setup

package_name = 'screwdriver_bridge'

setup(
    name=package_name,
    version='1.0.0',
    packages=[package_name],
    data_files=[
        ('share/ament_index/resource_index/packages', ['resource/' + package_name]),
        ('share/' + package_name, ['package.xml']),
        ('share/' + package_name + '/launch', glob('launch/*.launch.py')),
        ('share/' + package_name + '/config', glob('config/*.yaml')),
    ],
    install_requires=['setuptools'],
    zip_safe=True,
    maintainer='Marcel Lahoud',
    description='ROS2 service bridge to the WiFi-controlled HOTO screwdriver (UDP).',
    license='Apache-2.0',
    entry_points={
        'console_scripts': [
            'bridge = screwdriver_bridge.bridge_node:main',
        ],
    },
)

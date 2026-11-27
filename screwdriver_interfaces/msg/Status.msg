# Screwdriver state, published at 2 Hz by screwdriver_bridge.
builtin_interfaces/Time stamp
bool link_ok            # false: no message from the screwdriver for > link_timeout
uint8 state             # SetMode constants: 0 IDLE, 1 SCREW_SLOW, 2 SCREW_FAST, 3 UNSCREW_SLOW, 4 UNSCREW_FAST
string state_name
uint8 servo_angle_deg
uint16 battery_mv       # 0 if the board has no battery divider
bool low_battery
bool servo_powered
bool failsafe_tripped   # last run was stopped because the link was lost
bool max_on_tripped     # last run was stopped by the max-on safety limit
bool settings_saved     # angles/timeouts come from the board's flash
bool rebooted_supply_dip  # the board's last restart was caused by a supply dip (check the battery wiring)
bool rebooted_watchdog    # the board's last restart was caused by its watchdog

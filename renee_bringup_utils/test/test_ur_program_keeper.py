from renee_bringup_utils.ur_program_keeper import should_resend


def test_should_resend():
    assert should_resend(False, 7, 1)
    assert not should_resend(True, 7, 1)      # already running
    assert not should_resend(None, 7, 1)      # no status yet
    assert not should_resend(False, 5, 1)     # robot idle / not powered
    assert not should_resend(False, 7, 3)     # protective stop
    assert not should_resend(True, 7, 1, 1.0)  # scaling 0 briefly (resuming / ramp-up)
    assert should_resend(True, 7, 1, 6.0)      # paused: "running" but scaling 0 for long
    assert not should_resend(True, 7, 3, 60.0)  # safeguard stop also zeroes scaling

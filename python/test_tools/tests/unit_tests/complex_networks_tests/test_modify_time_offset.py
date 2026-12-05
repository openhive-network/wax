# private-test-exempt: modify_time_offset is an internal implementation detail of the offset path and is not exported from test_tools.complex_networks; promoting it would widen the public surface for a function used only by this test
from __future__ import annotations

import pytest

import test_tools as tt
from test_tools.__private.complex_networks import modify_time_offset


@pytest.mark.parametrize("offset_in_seconds", [0, 1, 3, 60])
def test_modified_time_offset_starts_clock_at_head_minus_offset(offset_in_seconds: int) -> None:
    # ARRANGE
    head_block_time = tt.Time.now(serialize=False) - tt.Time.hours(1)

    # ACT
    time_control = modify_time_offset(head_block_time, offset_in_seconds)

    # ASSERT
    assert float(time_control.offset.removesuffix("s")) == pytest.approx(-3600 - offset_in_seconds, abs=1)

from __future__ import annotations

from typing import TYPE_CHECKING

import pytest

from build_jobs import choose_build_jobs

if TYPE_CHECKING:
    from pathlib import Path

GIB = 1 << 30


def _memory_max(tmp_path: Path, value: str) -> Path:
    memory_max = tmp_path / "memory.max"
    memory_max.write_text(f"{value}\n")
    return memory_max


@pytest.mark.parametrize(
    ("memory_max", "cpus", "count", "bound"),
    [
        ("max", 16, 16, "cpu bound"),
        (str(3 * GIB), 16, 3, "memory bound"),
        (str(3 * GIB), 2, 2, "cpu bound"),
        (str(512 * 1024 * 1024), 16, 1, "memory bound"),
    ],
)
def test_job_count_is_bounded_by_cpus_and_cgroup_memory(
    tmp_path: Path, memory_max: str, cpus: int, count: int, bound: str
) -> None:
    jobs = choose_build_jobs(environ={}, memory_max=_memory_max(tmp_path, memory_max), cpus=cpus)

    assert jobs.number == count
    assert jobs.reason.startswith(bound)


def test_job_count_is_cpu_bound_without_a_cgroup_memory_file(tmp_path: Path) -> None:
    jobs = choose_build_jobs(environ={}, memory_max=tmp_path / "missing", cpus=8)

    assert jobs.number == 8
    assert jobs.reason.startswith("cpu bound")


def test_override_wins_over_cpus_and_memory(tmp_path: Path) -> None:
    jobs = choose_build_jobs(
        environ={"WAX_BUILD_JOBS": "5"}, memory_max=_memory_max(tmp_path, str(512 * 1024 * 1024)), cpus=16
    )

    assert jobs == (5, "set by WAX_BUILD_JOBS")


@pytest.mark.parametrize("override", ["0", "-2", "four"])
def test_invalid_override_is_rejected(tmp_path: Path, override: str) -> None:
    with pytest.raises(ValueError, match="WAX_BUILD_JOBS must be a positive integer"):
        choose_build_jobs(environ={"WAX_BUILD_JOBS": override}, memory_max=_memory_max(tmp_path, "max"), cpus=4)

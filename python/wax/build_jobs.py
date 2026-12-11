"""Choose how many compile jobs the native (C++) build of wax may run in parallel.

Used by build.py for the Python wheel; rust/build.sh applies the same rule in bash.
"""

from __future__ import annotations

import os
from collections.abc import Mapping
from pathlib import Path
from typing import NamedTuple

_OVERRIDE_VARIABLE = "WAX_BUILD_JOBS"
_CGROUP_MEMORY_MAX = Path("/sys/fs/cgroup/memory.max")

# The fc and hive translation units peak at close to this much memory per cc1plus.
_COMPILE_JOB_MEMORY = 1 << 30


class BuildJobs(NamedTuple):
    number: int
    reason: str


def _available_cpus() -> int:
    try:
        return len(os.sched_getaffinity(0))
    except AttributeError:
        return os.cpu_count() or 1


def _memory_limit(memory_max: Path) -> int | None:
    """Return the cgroup v2 memory limit in bytes, or None when the build runs in no memory-limited cgroup."""
    try:
        value = memory_max.read_text().strip()
    except FileNotFoundError:
        return None
    if value == "max":
        return None
    return int(value)


def choose_build_jobs(
    *,
    environ: Mapping[str, str] = os.environ,
    memory_max: Path = _CGROUP_MEMORY_MAX,
    cpus: int | None = None,
) -> BuildJobs:
    """Return the number of parallel compile jobs and why it was chosen.

    WAX_BUILD_JOBS, when set and not empty, wins and must be a positive integer (ValueError otherwise). Otherwise the
    number is the CPUs available to the process (`cpus` when given), capped by the cgroup memory limit read from
    `memory_max` divided by a per-job budget of 1 GiB, and at least 1.
    """
    override = environ.get(_OVERRIDE_VARIABLE)
    if override:
        count = int(override) if override.isascii() and override.isdigit() else 0
        if count < 1:
            raise ValueError(f"{_OVERRIDE_VARIABLE} must be a positive integer, got {override!r}")
        return BuildJobs(count, f"set by {_OVERRIDE_VARIABLE}")

    cpu_jobs = cpus if cpus is not None else _available_cpus()
    limit = _memory_limit(memory_max)
    if limit is None:
        return BuildJobs(cpu_jobs, f"cpu bound: {cpu_jobs} CPUs, no cgroup memory limit")

    memory_jobs = max(1, limit // _COMPILE_JOB_MEMORY)
    if memory_jobs < cpu_jobs:
        return BuildJobs(
            memory_jobs,
            f"memory bound: {limit / (1 << 30):.1f} GiB cgroup memory limit at 1 GiB per job, {cpu_jobs} CPUs",
        )
    return BuildJobs(cpu_jobs, f"cpu bound: {cpu_jobs} CPUs, {limit / (1 << 30):.1f} GiB cgroup memory limit")


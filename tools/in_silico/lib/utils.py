# SPDX-License-Identifier: AGPL-3.0-or-later
"""Shared utility functions for the in-silico pipeline."""
import time


def banner(msg: str) -> None:
    """Print timestamped banner (flush for background jobs)."""
    print(f"\n[{time.strftime('%H:%M:%S')}] {msg}", flush=True)

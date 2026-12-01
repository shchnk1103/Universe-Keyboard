#!/usr/bin/env python3
"""Command-line adapter for the shared dispatch renderer."""
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from kos_handoff import format_dispatch_block


if __name__ == "__main__":
    try:
        print(format_dispatch_block(*sys.argv[1:]))
    except ValueError as exc:
        print(str(exc), file=sys.stderr)
        sys.exit(2)

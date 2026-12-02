#!/usr/bin/env python3
"""Forwarder: the authoritative copy lives in the repository (scripts/kos/kos-seat-preflight.py)."""
import os, sys
TARGET = os.path.join(os.environ.get("UK_REPO", "/Users/doubleshy0n/Dev/Universe Keyboard"), "scripts", "kos", "kos-seat-preflight.py")
os.execv(sys.executable, [sys.executable, "-I", "-B", TARGET, *sys.argv[1:]])

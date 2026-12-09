#!/usr/bin/env python3
"""Symlink-refusing tree walks and digests for the P6a prebuilt sidecar.

staged_content_sha256 mirrors SchemaArtifactVerifier.stagedContentSHA256:
for each admitted regular file, sorted by relative path (UTF-8 byte order),
  SHA256( path_utf8 || 0x00 || big_endian_u64(byte_count) || bytes || 0x00 )
Hidden entries (dot-prefixed names, the macOS UF_HIDDEN flag) are skipped, as
FileManager's .skipsHiddenFiles does. Any symlink anywhere in the walked tree
is refused (fail closed).
"""

from __future__ import annotations

import hashlib
import os
import stat
import struct
from dataclasses import dataclass
from pathlib import Path

from scheme_prebuilt_pins import SchemePin

UF_HIDDEN = 0x8000
READ_CHUNK = 1_048_576


class PrebuiltError(Exception):
    """Fail-closed error; the CLI exits non-zero without writing a manifest."""


@dataclass(frozen=True)
class FileRecord:
    path: str
    byte_count: int
    sha256: str

    def as_json(self) -> dict[str, object]:
        return {"path": self.path, "byteCount": self.byte_count, "sha256": self.sha256}


def _is_hidden(name: str, st: os.stat_result) -> bool:
    return name.startswith(".") or bool(getattr(st, "st_flags", 0) & UF_HIDDEN)


def walk_regular_files(root: Path, label: str) -> list[tuple[str, Path]]:
    """Return (relative posix path, absolute path) for visible regular files.

    Refuses symlinked roots, symlinked entries and special files.
    """

    try:
        root_stat = os.lstat(root)
    except OSError as exc:
        raise PrebuiltError(f"{label} is unavailable: {root} ({exc.strerror})") from exc
    if stat.S_ISLNK(root_stat.st_mode):
        raise PrebuiltError(f"{label} is a symlink: {root}")
    if not stat.S_ISDIR(root_stat.st_mode):
        raise PrebuiltError(f"{label} is not a directory: {root}")

    found: list[tuple[str, Path]] = []
    pending: list[tuple[str, Path]] = [("", root)]
    while pending:
        rel_dir, abs_dir = pending.pop()
        with os.scandir(abs_dir) as entries:
            for entry in entries:
                rel = f"{rel_dir}/{entry.name}" if rel_dir else entry.name
                st = entry.stat(follow_symlinks=False)
                if stat.S_ISLNK(st.st_mode):
                    raise PrebuiltError(f"{label} contains a symlink: {rel}")
                if _is_hidden(entry.name, st):
                    continue
                if stat.S_ISDIR(st.st_mode):
                    pending.append((rel, Path(entry.path)))
                elif stat.S_ISREG(st.st_mode):
                    found.append((rel, Path(entry.path)))
                else:
                    raise PrebuiltError(f"{label} contains a non-regular file: {rel}")
    found.sort(key=lambda item: item[0].encode("utf-8"))
    return found


def sha256_file(path: Path) -> tuple[str, int]:
    hasher = hashlib.sha256()
    size = 0
    with open(path, "rb") as handle:
        while True:
            chunk = handle.read(READ_CHUNK)
            if not chunk:
                break
            hasher.update(chunk)
            size += len(chunk)
    return hasher.hexdigest(), size


def record_file(relative_path: str, path: Path, label: str) -> FileRecord:
    st = os.lstat(path)
    if stat.S_ISLNK(st.st_mode):
        raise PrebuiltError(f"{label} is a symlink: {relative_path}")
    if not stat.S_ISREG(st.st_mode):
        raise PrebuiltError(f"{label} is not a regular file: {relative_path}")
    digest, size = sha256_file(path)
    return FileRecord(relative_path, size, digest)


def staged_content_sha256(staged_root: Path, pin: SchemePin, lua_available: bool) -> str:
    admitted = [
        (rel, path)
        for rel, path in walk_regular_files(staged_root, "staged root")
        if pin.should_install(rel, lua_available)
    ]
    if not any(rel == pin.schema_file_name for rel, _ in admitted):
        raise PrebuiltError(
            f"staged root lacks the plan schema file {pin.schema_file_name}"
        )
    hasher = hashlib.sha256()
    for rel, path in sorted(admitted, key=lambda item: item[0].encode("utf-8")):
        data = path.read_bytes()
        hasher.update(rel.encode("utf-8"))
        hasher.update(b"\x00")
        hasher.update(struct.pack(">Q", len(data)))
        hasher.update(data)
        hasher.update(b"\x00")
    return hasher.hexdigest()

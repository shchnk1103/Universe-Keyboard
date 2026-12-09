#!/usr/bin/env python3
"""P6a: offline prebuilt-artifact packager and sidecar manifest generator.

Reads an extracted (post-processed) scheme tree for rime_ice or wanxiang, the
original release archive, and the compiled build/ outputs produced offline with
the pinned librime. Verifies the archive and staged-content identities against
the reviewed pins, then packages the compiled artifacts with a deterministic
prebuilt-manifest.json sidecar and prints the manifest SHA-256.

Usage:
  python3 scripts/generate_scheme_prebuilt_manifest.py \
      --scheme {rime_ice,wanxiang} --archive <release.zip> \
      --staged-root <extracted scheme tree> [--build-dir <compiled build dir>] \
      --output-dir <dir> --marisa-version <version> \
      [--librime-commit <sha>] [--vendor-pin <pin>]

Fail closed (exit 3, nothing written) on: archive or staged identity mismatch,
toolchain pin mismatch, missing or symlinked input/artifact, unexpected compiled
outputs. Does not compile; it packages already compiled outputs.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import shutil
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from scheme_prebuilt_pins import (  # noqa: E402
    DARTS_CELL_BYTES,
    LIBRIME_COMMIT,
    MANIFEST_FILE_NAME,
    MANIFEST_FORMAT_VERSION,
    SCHEME_PINS,
    VENDOR_PIN,
    SchemePin,
)
from scheme_prebuilt_tree import (  # noqa: E402
    FileRecord,
    PrebuiltError,
    record_file,
    sha256_file,
    staged_content_sha256,
    walk_regular_files,
)

EXIT_FAILED_CLOSED = 3
REQUIRED_KINDS = ("schema", "table", "prism")
ARTIFACT_SUFFIXES = {
    ".schema.yaml": "schema",
    ".table.bin": "table",
    ".prism.bin": "prism",
    ".reverse.bin": "reverse",
}
REVERSE_LOOKUP_RE = re.compile(r"^[ \t]*reverse_lookup\s*:", re.MULTILINE)


def classify_artifact(name: str) -> tuple[str, str] | None:
    for suffix, kind in ARTIFACT_SUFFIXES.items():
        if name.endswith(suffix) and len(name) > len(suffix):
            return name[: -len(suffix)], kind
    return None


def declares_reverse_lookup(schema_path: Path) -> bool:
    text = schema_path.read_text(encoding="utf-8", errors="replace")
    return REVERSE_LOOKUP_RE.search(text) is not None


def verify_toolchain(librime_commit: str, vendor_pin: str, marisa_version: str) -> None:
    if librime_commit != LIBRIME_COMMIT:
        raise PrebuiltError(
            f"librime commit mismatch: expected {LIBRIME_COMMIT}, got {librime_commit}"
        )
    if vendor_pin != VENDOR_PIN:
        raise PrebuiltError(f"vendor pin mismatch: expected {VENDOR_PIN}, got {vendor_pin}")
    if not marisa_version.strip():
        raise PrebuiltError("marisa version is empty")


def verify_archive(archive: Path, pin: SchemePin) -> str:
    record = record_file(archive.name, archive, "archive")
    if record.sha256 not in pin.archive_sha256s:
        raise PrebuiltError(
            f"archive identity mismatch for {pin.scheme_id}: {record.sha256} is not a pinned "
            f"source variant ({', '.join(pin.archive_sha256s)})"
        )
    return record.sha256


def verify_staged(staged_root: Path, pin: SchemePin) -> tuple[str, str]:
    with_lua = staged_content_sha256(staged_root, pin, lua_available=True)
    without_lua = staged_content_sha256(staged_root, pin, lua_available=False)
    for label, actual, expected in (
        ("stagedContentSHA256WithLua", with_lua, pin.staged_with_lua),
        ("stagedContentSHA256WithoutLua", without_lua, pin.staged_without_lua),
    ):
        if actual != expected:
            raise PrebuiltError(
                f"{label} mismatch for {pin.scheme_id} ({pin.plan_revision}): "
                f"expected {expected}, got {actual}"
            )
    return with_lua, without_lua


def collect_artifacts(
    build_dir: Path, staged_root: Path, pin: SchemePin
) -> list[tuple[str, str, Path]]:
    """Return sorted (schema_id, kind, absolute path) compiled artifacts."""

    known = {schema.schema_id: schema for schema in pin.compiled_schemas}
    present: dict[tuple[str, str], Path] = {}
    unexpected: list[str] = []
    for rel, path in walk_regular_files(build_dir, "build dir"):
        classified = classify_artifact(rel)
        if classified is None:
            # Non-compiled files (e.g. *.userdb) are not prebuilt artifacts.
            continue
        if classified[0] not in known or "/" in rel:
            unexpected.append(rel)
            continue
        present[classified] = path
    if unexpected:
        raise PrebuiltError(
            "build dir has compiled outputs for unknown schemas or nested paths: " + ", ".join(sorted(unexpected))
        )

    missing: list[str] = []
    for schema in pin.compiled_schemas:
        source_schema = staged_root / f"{schema.schema_id}.schema.yaml"
        if not os.path.lexists(source_schema):
            missing.append(f"{schema.schema_id}.schema.yaml (schema input)")
            continue
        record_file(source_schema.name, source_schema, "schema input")
        kinds = list(REQUIRED_KINDS)
        if schema.reverse_required or declares_reverse_lookup(source_schema):
            kinds.append("reverse")
        for kind in kinds:
            if (schema.schema_id, kind) not in present:
                missing.append(_artifact_name(schema.schema_id, kind))
    if missing:
        raise PrebuiltError("missing required artifacts or inputs: " + ", ".join(missing))

    order = {"schema": 0, "table": 1, "prism": 2, "reverse": 3}
    return sorted(
        ((sid, kind, path) for (sid, kind), path in present.items()),
        key=lambda item: (item[0].encode("utf-8"), order[item[1]]),
    )


def _artifact_name(schema_id: str, kind: str) -> str:
    suffix = {value: key for key, value in ARTIFACT_SUFFIXES.items()}[kind]
    return f"build/{schema_id}{suffix}"


def collect_schema_inputs(
    staged_root: Path, pin: SchemePin, schema_ids: list[str]
) -> list[dict[str, object]]:
    visible = dict(walk_regular_files(staged_root, "staged root"))
    discovered_dicts = sorted(
        (
            rel
            for rel in visible
            if any(rel.startswith(prefix) for prefix in pin.dict_prefixes)
            and pin.should_install(rel, lua_available=True)
        ),
        key=lambda rel: rel.encode("utf-8"),
    )
    result: list[dict[str, object]] = []
    for schema_id in schema_ids:
        candidates = [f"{schema_id}.schema.yaml", f"{schema_id}.dict.yaml", *pin.shared_inputs]
        paths: list[str] = []
        for rel in [c for c in candidates if c in visible] + discovered_dicts:
            if rel not in paths:
                paths.append(rel)
        paths.sort(key=lambda rel: rel.encode("utf-8"))
        files = [record_file(rel, visible[rel], "schema input").as_json() for rel in paths]
        result.append({"schemaID": schema_id, "files": files})
    return result


def build_manifest(
    pin: SchemePin,
    archive_sha: str,
    staged: tuple[str, str],
    artifacts: list[tuple[str, str, Path]],
    schema_inputs: list[dict[str, object]],
    marisa_version: str,
) -> dict[str, object]:
    artifact_entries = []
    total = 0
    for schema_id, kind, path in artifacts:
        rel = _artifact_name(schema_id, kind)
        record: FileRecord = record_file(rel, path, "compiled artifact")
        total += record.byte_count
        artifact_entries.append({**record.as_json(), "schemaID": schema_id, "kind": kind})
    artifact_entries.sort(key=lambda entry: str(entry["path"]).encode("utf-8"))
    return {
        "formatVersion": MANIFEST_FORMAT_VERSION,
        "schemeID": pin.scheme_id,
        "planRevision": pin.plan_revision,
        "archiveSHA256": archive_sha,
        "stagedContentSHA256WithLua": staged[0],
        "stagedContentSHA256WithoutLua": staged[1],
        "librimeCommit": LIBRIME_COMMIT,
        "marisaVersion": marisa_version,
        "dartsCellBytes": DARTS_CELL_BYTES,
        "vendorPin": VENDOR_PIN,
        "schemaInputs": schema_inputs,
        "artifacts": artifact_entries,
        "totalPrebuiltByteCount": total,
    }


def canonical_bytes(manifest: dict[str, object]) -> bytes:
    return (json.dumps(manifest, ensure_ascii=False, indent=2, sort_keys=True) + "\n").encode(
        "utf-8"
    )


def package(output_dir: Path, artifacts: list[tuple[str, str, Path]], manifest_bytes: bytes) -> Path:
    if os.path.lexists(output_dir) and output_dir.is_symlink():
        raise PrebuiltError(f"output dir is a symlink: {output_dir}")
    target_build = output_dir / "build"
    target_build.mkdir(parents=True, exist_ok=True)
    if target_build.is_symlink():
        raise PrebuiltError(f"output build dir is a symlink: {target_build}")
    for schema_id, kind, source in artifacts:
        destination = output_dir / _artifact_name(schema_id, kind)
        if destination.is_symlink():
            raise PrebuiltError(f"output artifact is a symlink: {destination}")
        if not (destination.exists() and os.path.samefile(source, destination)):
            shutil.copyfile(source, destination)
    manifest_path = output_dir / MANIFEST_FILE_NAME
    if manifest_path.is_symlink():
        raise PrebuiltError(f"output manifest is a symlink: {manifest_path}")
    manifest_path.write_bytes(manifest_bytes)
    return manifest_path


def generate(
    scheme: str,
    archive: Path,
    staged_root: Path,
    build_dir: Path | None,
    output_dir: Path,
    marisa_version: str,
    librime_commit: str = LIBRIME_COMMIT,
    vendor_pin: str = VENDOR_PIN,
    pins: dict[str, SchemePin] | None = None,
) -> tuple[Path, str, dict[str, object]]:
    table = SCHEME_PINS if pins is None else pins
    if scheme not in table:
        raise PrebuiltError(f"unsupported scheme: {scheme}")
    pin = table[scheme]
    resolved_build = staged_root / "build" if build_dir is None else build_dir

    verify_toolchain(librime_commit, vendor_pin, marisa_version)
    archive_sha = verify_archive(archive, pin)
    staged = verify_staged(staged_root, pin)
    artifacts = collect_artifacts(resolved_build, staged_root, pin)
    schema_ids = sorted({sid for sid, _, _ in artifacts}, key=lambda s: s.encode("utf-8"))
    schema_inputs = collect_schema_inputs(staged_root, pin, schema_ids)
    manifest = build_manifest(pin, archive_sha, staged, artifacts, schema_inputs, marisa_version)
    manifest_bytes = canonical_bytes(manifest)
    manifest_path = package(output_dir, artifacts, manifest_bytes)
    return manifest_path, hashlib.sha256(manifest_bytes).hexdigest(), manifest


def parse_args(argv: list[str] | None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--scheme", required=True, choices=sorted(SCHEME_PINS))
    parser.add_argument("--archive", required=True, type=Path)
    parser.add_argument("--staged-root", required=True, type=Path)
    parser.add_argument("--build-dir", type=Path, default=None)
    parser.add_argument("--output-dir", required=True, type=Path)
    parser.add_argument("--marisa-version", required=True)
    parser.add_argument("--librime-commit", default=LIBRIME_COMMIT)
    parser.add_argument("--vendor-pin", default=VENDOR_PIN)
    return parser.parse_args(argv)


def main(argv: list[str] | None = None) -> int:
    args = parse_args(argv)
    try:
        manifest_path, digest, manifest = generate(
            scheme=args.scheme,
            archive=args.archive,
            staged_root=args.staged_root,
            build_dir=args.build_dir,
            output_dir=args.output_dir,
            marisa_version=args.marisa_version,
            librime_commit=args.librime_commit,
            vendor_pin=args.vendor_pin,
        )
    except PrebuiltError as exc:
        print(f"FAIL closed: {exc}", file=sys.stderr)
        return EXIT_FAILED_CLOSED
    print(f"manifest={manifest_path}")
    print(f"manifestSHA256={digest}")
    print(f"totalPrebuiltByteCount={manifest['totalPrebuiltByteCount']}")
    return 0


if __name__ == "__main__":
    sys.exit(main())

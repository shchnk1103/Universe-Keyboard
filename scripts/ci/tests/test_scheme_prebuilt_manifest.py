"""Tests for the P6a offline prebuilt sidecar generator (rime_ice and wanxiang).

Synthetic scheme trees stand in for the reviewed archives. Their staged-content
digests are computed with an independent reference implementation of
SchemaArtifactVerifier.stagedContentSHA256 and injected into the pin table, so
the success path exercises the real comparison without the upstream archives.
"""

from __future__ import annotations

import dataclasses
import hashlib
import importlib.util
import json
import os
import struct
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

SCRIPTS = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(SCRIPTS))
SCRIPT = SCRIPTS / "generate_scheme_prebuilt_manifest.py"
SPEC = importlib.util.spec_from_file_location("generate_scheme_prebuilt_manifest", SCRIPT)
assert SPEC is not None and SPEC.loader is not None
GEN = importlib.util.module_from_spec(SPEC)
sys.modules[SPEC.name] = GEN
SPEC.loader.exec_module(GEN)
PINS = sys.modules["scheme_prebuilt_pins"]

ICE_SCHEMAS = ("rime_ice", "melt_eng", "radical_pinyin", "t9")
WANXIANG_SCHEMAS = (
    "wanxiang",
    "wanxiang_english",
    "wanxiang_mixedcode",
    "wanxiang_reverse",
    "wanxiang_t9",
    "wanxiang_t9i",
)


def write(path: Path, content: bytes | str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    if isinstance(content, str):
        content = content.encode("utf-8")
    path.write_bytes(content)


def reference_staged_digest(root: Path, pin, lua_available: bool) -> str:
    """Independent transcription of the Swift staged-content digest."""
    files = []
    for dirpath, dirnames, filenames in os.walk(root, followlinks=False):
        dirnames[:] = [d for d in dirnames if not d.startswith(".")]
        for name in filenames:
            if name.startswith("."):
                continue
            full = Path(dirpath) / name
            rel = full.relative_to(root).as_posix()
            allowed = rel in pin.allowed_files or any(
                rel.startswith(p) for p in pin.allowed_prefixes
            )
            if not allowed or name in pin.skipped_files:
                continue
            skips = list(pin.skipped_prefixes)
            if not lua_available:
                skips.append(pin.lua_directory_prefix)
            if any(rel.startswith(p) for p in skips):
                continue
            files.append((rel, full.read_bytes()))
    digest = hashlib.sha256()
    for rel, data in sorted(files, key=lambda item: item[0]):
        digest.update(rel.encode() + b"\x00" + struct.pack(">Q", len(data)) + data + b"\x00")
    return digest.hexdigest()


class Fixture:
    def __init__(self, base: Path, scheme: str) -> None:
        self.scheme = scheme
        self.archive = base / f"{scheme}.zip"
        self.staged = base / f"{scheme}-staged"
        self.output = base / f"{scheme}-out"
        write(self.archive, b"PK\x03\x04 synthetic " + scheme.encode())
        if scheme == "rime_ice":
            self._build_ice()
        else:
            self._build_wanxiang()
        base_pin = PINS.SCHEME_PINS[scheme]
        self.pin = dataclasses.replace(
            base_pin,
            archive_sha256s=(hashlib.sha256(self.archive.read_bytes()).hexdigest(),),
            staged_with_lua=reference_staged_digest(self.staged, base_pin, True),
            staged_without_lua=reference_staged_digest(self.staged, base_pin, False),
        )
        self.pins = {**PINS.SCHEME_PINS, scheme: self.pin}

    def _build_ice(self) -> None:
        s = self.staged
        for schema in ICE_SCHEMAS:
            write(s / f"{schema}.schema.yaml", f"schema:\n  schema_id: {schema}\n")
        for name in ("rime_ice", "radical_pinyin", "melt_eng"):
            write(s / f"{name}.dict.yaml", f"name: {name}\n")
        write(s / "rime_ice_preset.yaml", "preset\n")
        write(s / "symbols_v.yaml", "symbols\n")
        write(s / "symbols_caps_v.yaml", "symbols caps\n")
        write(s / "custom_phrase.txt", "phrase\n")
        write(s / "cn_dicts/8105.dict.yaml", "8105\n")
        write(s / "cn_dicts/base.dict.yaml", "base\n")
        write(s / "en_dicts/en.dict.yaml", "en\n")
        write(s / "lua/date_translator.lua", "-- lua\n")
        write(s / "opencc/emoji.txt", "emoji\n")
        write(s / "default.yaml", "skipped default\n")
        for schema in ICE_SCHEMAS:
            for suffix in (".schema.yaml", ".table.bin", ".prism.bin"):
                write(s / "build" / f"{schema}{suffix}", f"ice {schema}{suffix}".encode())

    def _build_wanxiang(self) -> None:
        s = self.staged
        for schema in WANXIANG_SCHEMAS:
            body = f"schema:\n  schema_id: {schema}\n"
            if schema == "wanxiang_reverse":
                body += "reverse_lookup:\n  dictionary: wanxiang_reverse\n"
            write(s / f"{schema}.schema.yaml", body)
        for name in ("wanxiang", "wanxiang_english", "wanxiang_mixedcode", "wanxiang_reverse"):
            write(s / f"{name}.dict.yaml", f"name: {name}\n")
        for name in ("wanxiang_algebra", "wanxiang_symbols", "wanxiang_preset"):
            write(s / f"{name}.yaml", f"{name}\n")
        write(s / "dicts/chars.dict.yaml", "chars\n")
        write(s / "dicts/words.dict.yaml", "words\n")
        write(s / "lua/wanxiang.lua", "-- lua\n")
        write(s / "README.md", "skipped\n")
        for schema in WANXIANG_SCHEMAS:
            suffixes = [".schema.yaml", ".table.bin", ".prism.bin"]
            if schema == "wanxiang_reverse":
                suffixes.append(".reverse.bin")
            for suffix in suffixes:
                write(s / "build" / f"{schema}{suffix}", f"wx {schema}{suffix}".encode())

    def generate(self, **overrides):
        kwargs = dict(
            scheme=self.scheme,
            archive=self.archive,
            staged_root=self.staged,
            build_dir=None,
            output_dir=self.output,
            marisa_version="0.2.6",
            pins=self.pins,
        )
        kwargs.update(overrides)
        return GEN.generate(**kwargs)


class SchemePrebuiltManifestTests(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        self.base = Path(self._tmp.name)

    def tearDown(self) -> None:
        self._tmp.cleanup()

    def fixture(self, scheme: str) -> Fixture:
        return Fixture(self.base / scheme, scheme)

    def assert_fails_closed(self, fixture: Fixture, needle: str, **overrides) -> None:
        with self.assertRaises(GEN.PrebuiltError) as ctx:
            fixture.generate(**overrides)
        self.assertIn(needle, str(ctx.exception))
        self.assertFalse((fixture.output / PINS.MANIFEST_FILE_NAME).exists())

    def test_pins_match_reviewed_catalog(self) -> None:
        ice, wx = PINS.RIME_ICE, PINS.WANXIANG
        self.assertEqual(ice.plan_revision, "rime-ice-plan-2")
        self.assertEqual(wx.plan_revision, "wanxiang-plan-2")
        self.assertEqual(
            ice.staged_with_lua,
            "781f61ce95526bf117cc3316dde014b1ab8cd941be9ecbf0c975b2e7a9a57701",
        )
        self.assertEqual(
            wx.staged_without_lua,
            "8dc858975c52b293440997e625888605f186a0fbac4fe62321c147a899261102",
        )
        self.assertEqual(len(wx.archive_sha256s), 2)
        self.assertEqual(PINS.LIBRIME_COMMIT, "1300e568967feeeedd72028c7cb5ef9151f7fb37")
        self.assertEqual(PINS.VENDOR_PIN, "rime-vendor-ios-1.16.1-lua.1-octagram.1")
        self.assertEqual(PINS.DARTS_CELL_BYTES, 4)
        self.assertTrue(
            next(s for s in wx.compiled_schemas if s.schema_id == "wanxiang_reverse").reverse_required
        )

    def test_rime_ice_manifest_binds_identities_and_inputs(self) -> None:
        fx = self.fixture("rime_ice")
        manifest_path, digest, manifest = fx.generate()
        self.assertEqual(manifest["schemeID"], "rime_ice")
        self.assertEqual(manifest["planRevision"], "rime-ice-plan-2")
        self.assertEqual(manifest["archiveSHA256"], fx.pin.archive_sha256s[0])
        self.assertEqual(manifest["stagedContentSHA256WithLua"], fx.pin.staged_with_lua)
        self.assertEqual(manifest["stagedContentSHA256WithoutLua"], fx.pin.staged_without_lua)
        self.assertNotEqual(
            manifest["stagedContentSHA256WithLua"], manifest["stagedContentSHA256WithoutLua"]
        )
        self.assertEqual(manifest["librimeCommit"], PINS.LIBRIME_COMMIT)
        self.assertEqual(manifest["marisaVersion"], "0.2.6")
        self.assertEqual(manifest["dartsCellBytes"], 4)
        self.assertEqual(manifest["vendorPin"], PINS.VENDOR_PIN)
        paths = [a["path"] for a in manifest["artifacts"]]
        self.assertEqual(len(paths), 12)
        self.assertEqual(paths, sorted(paths))
        self.assertEqual(
            manifest["totalPrebuiltByteCount"], sum(a["byteCount"] for a in manifest["artifacts"])
        )
        for entry in manifest["artifacts"]:
            packaged = fx.output / entry["path"]
            self.assertEqual(hashlib.sha256(packaged.read_bytes()).hexdigest(), entry["sha256"])
            self.assertEqual(packaged.stat().st_size, entry["byteCount"])
        ice_inputs = next(i for i in manifest["schemaInputs"] if i["schemaID"] == "t9")
        input_paths = [f["path"] for f in ice_inputs["files"]]
        self.assertIn("t9.schema.yaml", input_paths)
        self.assertIn("cn_dicts/8105.dict.yaml", input_paths)
        self.assertIn("cn_dicts/base.dict.yaml", input_paths)
        self.assertIn("en_dicts/en.dict.yaml", input_paths)
        self.assertIn("rime_ice_preset.yaml", input_paths)
        self.assertNotIn("lua/date_translator.lua", input_paths)
        self.assertEqual(digest, hashlib.sha256(manifest_path.read_bytes()).hexdigest())

    def test_wanxiang_reverse_artifact_recorded(self) -> None:
        fx = self.fixture("wanxiang")
        _, _, manifest = fx.generate()
        reverse = [a for a in manifest["artifacts"] if a["kind"] == "reverse"]
        self.assertEqual([a["path"] for a in reverse], ["build/wanxiang_reverse.reverse.bin"])
        self.assertEqual(reverse[0]["schemaID"], "wanxiang_reverse")
        self.assertEqual(len(manifest["artifacts"]), 19)
        inputs = {i["schemaID"]: [f["path"] for f in i["files"]] for i in manifest["schemaInputs"]}
        self.assertIn("dicts/chars.dict.yaml", inputs["wanxiang_reverse"])
        self.assertIn("dicts/words.dict.yaml", inputs["wanxiang_reverse"])
        self.assertIn("wanxiang_reverse.dict.yaml", inputs["wanxiang_reverse"])
        self.assertEqual(manifest["planRevision"], "wanxiang-plan-2")

    def test_wanxiang_missing_reverse_artifact_fails_closed(self) -> None:
        fx = self.fixture("wanxiang")
        (fx.staged / "build" / "wanxiang_reverse.reverse.bin").unlink()
        self.assert_fails_closed(fx, "build/wanxiang_reverse.reverse.bin")

    def test_reverse_required_when_schema_declares_reverse_lookup(self) -> None:
        fx = self.fixture("rime_ice")
        write(fx.staged / "melt_eng.schema.yaml", "schema:\n  schema_id: melt_eng\nreverse_lookup:\n  dictionary: melt_eng\n")
        fx.pin = dataclasses.replace(
            PINS.RIME_ICE,
            archive_sha256s=fx.pin.archive_sha256s,
            staged_with_lua=reference_staged_digest(fx.staged, PINS.RIME_ICE, True),
            staged_without_lua=reference_staged_digest(fx.staged, PINS.RIME_ICE, False),
        )
        fx.pins["rime_ice"] = fx.pin
        self.assert_fails_closed(fx, "build/melt_eng.reverse.bin")

    def test_plan_revision_binding_changes_manifest_digest(self) -> None:
        fx = self.fixture("rime_ice")
        _, digest_a, manifest_a = fx.generate()
        bumped = dataclasses.replace(fx.pin, plan_revision="rime-ice-plan-3")
        _, digest_b, manifest_b = fx.generate(
            pins={**fx.pins, "rime_ice": bumped}, output_dir=self.base / "bumped"
        )
        self.assertEqual(manifest_a["planRevision"], "rime-ice-plan-2")
        self.assertEqual(manifest_b["planRevision"], "rime-ice-plan-3")
        self.assertNotEqual(digest_a, digest_b)

    def test_archive_identity_mismatch_fails_closed(self) -> None:
        fx = self.fixture("wanxiang")
        write(fx.archive, b"tampered archive")
        self.assert_fails_closed(fx, "archive identity mismatch")

    def test_staged_identity_mismatch_fails_closed(self) -> None:
        fx = self.fixture("rime_ice")
        write(fx.staged / "cn_dicts/base.dict.yaml", "drifted base\n")
        self.assert_fails_closed(fx, "stagedContentSHA256WithLua mismatch")

    def test_lua_only_drift_fails_closed(self) -> None:
        fx = self.fixture("wanxiang")
        write(fx.staged / "lua/wanxiang.lua", "-- drifted lua\n")
        self.assert_fails_closed(fx, "stagedContentSHA256WithLua mismatch")

    def test_missing_compiled_artifact_fails_closed(self) -> None:
        fx = self.fixture("rime_ice")
        (fx.staged / "build" / "t9.prism.bin").unlink()
        self.assert_fails_closed(fx, "build/t9.prism.bin")

    def test_unexpected_compiled_output_fails_closed(self) -> None:
        fx = self.fixture("wanxiang")
        write(fx.staged / "build" / "other.table.bin", b"x")
        self.assert_fails_closed(fx, "unknown schemas")

    def test_symlinked_input_fails_closed(self) -> None:
        fx = self.fixture("rime_ice")
        target = fx.staged / "cn_dicts/base.dict.yaml"
        link = fx.staged / "cn_dicts/link.dict.yaml"
        os.symlink(target.name, link)
        self.assert_fails_closed(fx, "symlink")

    def test_symlinked_artifact_fails_closed(self) -> None:
        fx = self.fixture("wanxiang")
        artifact = fx.staged / "build" / "wanxiang.table.bin"
        real = self.base / "elsewhere.bin"
        artifact.rename(real)
        os.symlink(real, artifact)
        self.assert_fails_closed(fx, "symlink")

    def test_toolchain_pin_mismatch_fails_closed(self) -> None:
        fx = self.fixture("rime_ice")
        self.assert_fails_closed(fx, "librime commit mismatch", librime_commit="0" * 40)
        self.assert_fails_closed(fx, "vendor pin mismatch", vendor_pin="rime-vendor-other")
        self.assert_fails_closed(fx, "marisa version is empty", marisa_version=" ")

    def test_manifest_digest_is_deterministic(self) -> None:
        digests = []
        for scheme in ("rime_ice", "wanxiang"):
            fx = self.fixture(scheme)
            _, first, _ = fx.generate()
            _, second, _ = fx.generate(output_dir=self.base / f"{scheme}-again")
            self.assertEqual(first, second)
            digests.append(first)
        self.assertNotEqual(*digests)

    def test_cli_prints_manifest_sha_and_exit_codes(self) -> None:
        fx = self.fixture("wanxiang")
        # The CLI uses the reviewed pins, so a synthetic tree must be refused.
        result = subprocess.run(
            [
                sys.executable,
                str(SCRIPT),
                "--scheme",
                "wanxiang",
                "--archive",
                str(fx.archive),
                "--staged-root",
                str(fx.staged),
                "--output-dir",
                str(fx.output),
                "--marisa-version",
                "0.2.6",
            ],
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(result.returncode, GEN.EXIT_FAILED_CLOSED)
        self.assertIn("FAIL closed", result.stderr)
        self.assertFalse(fx.output.exists())

    def test_cli_success_reports_manifest_digest(self) -> None:
        fx = self.fixture("rime_ice")
        _, digest, _ = fx.generate()
        manifest_bytes = (fx.output / PINS.MANIFEST_FILE_NAME).read_bytes()
        self.assertEqual(hashlib.sha256(manifest_bytes).hexdigest(), digest)
        parsed = json.loads(manifest_bytes)
        self.assertEqual(GEN.canonical_bytes(parsed), manifest_bytes)
        self.assertTrue(manifest_bytes.endswith(b"\n"))


if __name__ == "__main__":
    unittest.main()

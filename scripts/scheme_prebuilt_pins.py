#!/usr/bin/env python3
"""Pinned scheme identities and installation plans for the P6a prebuilt sidecar.

Source of truth (read-only mirror; keep in sync when the catalog changes):
  Universe Keyboard/Services/SchemaManagerTypes.swift  (RimeSchemeCatalog)
  config/rime-octagram-vendor-build.env               (LIBRIME_GIT_COMMIT)

The staged-content digest implemented in scheme_prebuilt_tree.py mirrors
SchemaArtifactVerifier.stagedContentSHA256 in
  Universe Keyboard/Services/SchemaArtifactSecurity.swift
"""

from __future__ import annotations

from dataclasses import dataclass

LIBRIME_COMMIT = "1300e568967feeeedd72028c7cb5ef9151f7fb37"
VENDOR_PIN = "rime-vendor-ios-1.16.1-lua.1-octagram.1"
DARTS_CELL_BYTES = 4
MANIFEST_FORMAT_VERSION = 1
MANIFEST_FILE_NAME = "prebuilt-manifest.json"


@dataclass(frozen=True)
class CompiledSchema:
    """A schema that owns a dictionary and therefore has compiled outputs."""

    schema_id: str
    reverse_required: bool = False


@dataclass(frozen=True)
class SchemePin:
    scheme_id: str
    plan_revision: str
    archive_sha256s: tuple[str, ...]
    staged_with_lua: str
    staged_without_lua: str
    schema_file_name: str
    allowed_files: frozenset[str]
    allowed_prefixes: tuple[str, ...]
    skipped_prefixes: tuple[str, ...]
    skipped_files: frozenset[str]
    lua_directory_prefix: str | None
    compiled_schemas: tuple[CompiledSchema, ...]
    dict_prefixes: tuple[str, ...]
    shared_inputs: tuple[str, ...]

    def prefixes_to_skip(self, lua_available: bool) -> tuple[str, ...]:
        if lua_available or self.lua_directory_prefix is None:
            return self.skipped_prefixes
        return self.skipped_prefixes + (self.lua_directory_prefix,)

    def should_install(self, relative_path: str, lua_available: bool) -> bool:
        allowed = relative_path in self.allowed_files or any(
            relative_path.startswith(prefix) for prefix in self.allowed_prefixes
        )
        if not allowed:
            return False
        if relative_path.rsplit("/", 1)[-1] in self.skipped_files:
            return False
        return not any(
            relative_path.startswith(prefix)
            for prefix in self.prefixes_to_skip(lua_available)
        )


RIME_ICE = SchemePin(
    scheme_id="rime_ice",
    plan_revision="rime-ice-plan-2",
    archive_sha256s=(
        "675d23b070be00e1b800f9a6db033ef98f4493cd5b568ed8aa3b3541769c46ac",
    ),
    staged_with_lua="781f61ce95526bf117cc3316dde014b1ab8cd941be9ecbf0c975b2e7a9a57701",
    staged_without_lua="9ea56858c4d77fd69daeeb6444ec5fc59ce29b7623b7de0a92cfc67801088654",
    schema_file_name="rime_ice.schema.yaml",
    allowed_files=frozenset(
        {
            "rime_ice.schema.yaml",
            "rime_ice.dict.yaml",
            "radical_pinyin.schema.yaml",
            "radical_pinyin.dict.yaml",
            "melt_eng.schema.yaml",
            "melt_eng.dict.yaml",
            "symbols_v.yaml",
            "symbols_caps_v.yaml",
            "custom_phrase.txt",
            "rime_ice_preset.yaml",
            "t9.schema.yaml",
        }
    ),
    allowed_prefixes=("cn_dicts/", "en_dicts/", "lua/", "opencc/"),
    skipped_prefixes=("squirrel", "weasel", "recipe", "others/"),
    skipped_files=frozenset({"default.yaml"}),
    lua_directory_prefix="lua/",
    compiled_schemas=(
        CompiledSchema("rime_ice"),
        CompiledSchema("melt_eng"),
        CompiledSchema("radical_pinyin"),
        CompiledSchema("t9"),
    ),
    dict_prefixes=("cn_dicts/", "en_dicts/"),
    shared_inputs=(
        "rime_ice_preset.yaml",
        "symbols_v.yaml",
        "symbols_caps_v.yaml",
        "custom_phrase.txt",
    ),
)

WANXIANG = SchemePin(
    scheme_id="wanxiang",
    plan_revision="wanxiang-plan-2",
    archive_sha256s=(
        # CNB mirror source variant.
        "9bfcf60e62d85dd168cd2748e5b2d126fcb3355939969eb80455ba71cbf67732",
        # GitHub release source variant (same staged identity).
        "73f8c9da0f09b982629aae3cbc4a8ca33640e1bdaf7557ded49b71f94b7b2c87",
    ),
    staged_with_lua="7a80421ef37305c8a6cda24d816936786362c7bb6f60c4172a2a10e8e1b693b0",
    staged_without_lua="8dc858975c52b293440997e625888605f186a0fbac4fe62321c147a899261102",
    schema_file_name="wanxiang.schema.yaml",
    allowed_files=frozenset(
        {
            "wanxiang.schema.yaml",
            "wanxiang.dict.yaml",
            "wanxiang_algebra.yaml",
            "wanxiang_symbols.yaml",
            "wanxiang_english.schema.yaml",
            "wanxiang_english.dict.yaml",
            "wanxiang_mixedcode.schema.yaml",
            "wanxiang_mixedcode.dict.yaml",
            "wanxiang_reverse.schema.yaml",
            "wanxiang_reverse.dict.yaml",
            "wanxiang_t9.schema.yaml",
            "wanxiang_t9i.schema.yaml",
            "wanxiang_preset.yaml",
        }
    ),
    allowed_prefixes=("dicts/", "lua/"),
    skipped_prefixes=("docs/", ".github/", "custom/"),
    skipped_files=frozenset(
        {
            "weasel.yaml",
            "default.yaml",
            "README.md",
            "CHANGELOG.md",
            "LICENSE",
            "mkdocs.yml",
            "version.txt",
            "custom_phrase.txt",
            ".gitattributes",
            ".gitignore",
            ".yamlfmt",
            "release-please-config.json",
            ".release-please-manifest.json",
        }
    ),
    lua_directory_prefix="lua/",
    compiled_schemas=(
        CompiledSchema("wanxiang"),
        CompiledSchema("wanxiang_english"),
        CompiledSchema("wanxiang_mixedcode"),
        # Expected to configure reverse_lookup (feasibility spec section 2).
        CompiledSchema("wanxiang_reverse", reverse_required=True),
        CompiledSchema("wanxiang_t9"),
        CompiledSchema("wanxiang_t9i"),
    ),
    dict_prefixes=("dicts/",),
    shared_inputs=(
        "wanxiang_algebra.yaml",
        "wanxiang_symbols.yaml",
        "wanxiang_preset.yaml",
    ),
)

SCHEME_PINS: dict[str, SchemePin] = {
    RIME_ICE.scheme_id: RIME_ICE,
    WANXIANG.scheme_id: WANXIANG,
}

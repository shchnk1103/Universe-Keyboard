#!/usr/bin/env python3
"""Enforce Swift architectural invariants previously documented only in AGENTS.md."""

from __future__ import annotations

import argparse
import pathlib
import re
import sys

# Ratcheted allowlist for pre-existing occurrences; new additions are rejected.
RATCHETED_UNCHECKED_SENDABLE = {
    "Keyboard/Services/ClipboardPreviewReader.swift": 1,
    "Universe Keyboard/Services/SchemaManagerDependencies.swift": 1,
    "Universe Keyboard/Views/Components/AppSilverToken.swift": 1,
    "Packages/RimeBridge/Sources/RimeBridge/RimeSchemaSwitchAnchorSink.swift": 1,
    "Packages/KeyboardCore/Sources/KeyboardCore/T9DiagnosticsJournalPump.swift": 1,
    "Packages/KeyboardCore/Sources/KeyboardCore/T9DiagnosticAdmission.swift": 1,
    "Packages/KeyboardCore/Tests/KeyboardCoreTests/T9DiagnosticJournalS1cTests.swift": 2,
    "UniverseKeyboardTests/HapticDiagnosticsTests.swift": 1,
    "KeyboardLayoutIntegrationTests/ClipboardPreviewTests.swift": 6,
}

RATCHETED_NONISOLATED_UNSAFE = {
    "Keyboard/Controllers/KeyboardViewController+QuickMenu.swift": 1,
    "Packages/RimeBridge/Sources/RimeBridge/RimeT9SmokeProbe.swift": 1,
    "Packages/RimeBridge/Sources/RimeBridge/LunaT9ProductionDeploymentSupport.swift": 1,
}

RATCHETED_KEYBOARD_SYNC = {
    "Keyboard/Controllers/KeyboardViewController+DevicePreflight.swift": 1,
    "Packages/KeyboardCore/Sources/KeyboardCore/LoggerWriter.swift": 1,
    "Packages/KeyboardCore/Sources/KeyboardCore/SchemeUninstallHooks.swift": 1,
    "Packages/KeyboardCore/Sources/KeyboardCore/RimeConfigPostProcessor.swift": 1,
    "Packages/KeyboardCore/Sources/KeyboardCore/ResponsiveRimePreflight.swift": 1,
}

# Pre-existing test files using #filePath + contentsOf:; new files are blocked.
RATCHETED_SOURCE_TEXT_TESTS = {
    "Packages/KeyboardCore/Tests/KeyboardCoreTests/DiagnosticsJournalV6WriterTests.swift",
    "Packages/KeyboardCore/Tests/KeyboardCoreTests/LunaT9RewriteContractTests.swift",
    "KeyboardTests/CandidateAccessibilityContractTests.swift",
    "KeyboardTests/CandidateBarIdleDismissContractTests.swift",
    "KeyboardTests/DeleteKeyScrubContractTests.swift",
    "KeyboardTests/KeyAccessibilityContractTests.swift",
    "KeyboardTests/KeyboardFeedbackSyncContractTests.swift",
    "KeyboardTests/QuickMenuSessionReleaseContractTests.swift",
    "KeyboardTests/QuickMenuUIContractTests.swift",
    "KeyboardTests/T9KaomojiChromeContractTests.swift",
    "KeyboardTests/T9PunctuationChromeContractTests.swift",
    "KeyboardTests/URLModeBottomRowContractTests.swift",
    "UniverseKeyboardTests/DiagnosticsSchemaSwitchDisplayTests.swift",
    "UniverseKeyboardTests/NineKeyLunaEnableTests.swift",
    "UniverseKeyboardTests/UniverseKeyboardSettingsRouteTests.swift",
}

TEST_SOURCE_TEXT_PREFIXES = (
    "Packages/KeyboardCore/Tests/",
    "KeyboardTests/",
    "UniverseKeyboardTests/",
    "KeyboardLayoutIntegrationTests/",
)

EXTENSION_DEPLOY_RE = re.compile(
    r"\b(?:RimeDeployer|SchemaManager|deployIfNeeded|performDeploy)\b"
)
UNCHECKED_SENDABLE_RE = re.compile(r"@unchecked\s+Sendable\b")
NONISOLATED_UNSAFE_RE = re.compile(r"\bnonisolated\(unsafe\)")
SYNCHRONIZE_RE = re.compile(r"\.synchronize\(\)")

# BUG-106-IOS18-DYLD-LOGGER-001: `Logger.isEnabled(type:)` is an iOS 26+ SDK
# symbol. With a lower deployment target it stays a non-weak dyld import, so
# the main app and the keyboard extension abort at launch on iOS 18.7.
LOGGER_IS_ENABLED_TYPE_RE = re.compile(r"\bisEnabled\s*\(\s*type\s*:")
IOS_DEPLOYMENT_TARGET_RES = (
    re.compile(r"\bIPHONEOS_DEPLOYMENT_TARGET\s*=\s*([0-9]+(?:\.[0-9]+)*)"),
    re.compile(r"\.iOS\(\s*\"([0-9]+(?:\.[0-9]+)*)\"\s*\)"),
    re.compile(r"\.iOS\(\s*\.v([0-9]+(?:_[0-9]+)*)\s*\)"),
)
LOGGER_IS_ENABLED_MIN_IOS = (26,)
DEPLOYMENT_TARGET_GLOBS = ("*.xcodeproj/project.pbxproj", "Packages/*/Package.swift")


def strip_comments_and_strings(text: str) -> str:
    """Remove single-line comments and string literals to avoid doc/comment false positives."""
    lines = []
    for line in text.splitlines():
        code = re.sub(r"//.*$", "", line)
        code = re.sub(r'"(?:\\.|[^"\\])*"', '""', code)
        lines.append(code)
    return "\n".join(lines)


def _parse_version(raw: str) -> tuple[int, ...]:
    return tuple(int(part) for part in re.split(r"[._]", raw))


def min_ios_deployment_target(root: pathlib.Path) -> tuple[int, ...] | None:
    """Return the lowest declared iOS deployment target, or None if undeclared."""
    versions: list[tuple[int, ...]] = []
    for pattern in DEPLOYMENT_TARGET_GLOBS:
        for path in root.glob(pattern):
            text = path.read_text(encoding="utf-8", errors="replace")
            for regex in IOS_DEPLOYMENT_TARGET_RES:
                versions.extend(_parse_version(m) for m in regex.findall(text))
    return min(versions) if versions else None


def _logger_is_enabled_banned(root: pathlib.Path) -> bool:
    """Ban `isEnabled(type:)` unless every declared iOS deployment target is >= 26."""
    target = min_ios_deployment_target(root)
    return target is None or target < LOGGER_IS_ENABLED_MIN_IOS


def scan_repo(root: pathlib.Path) -> list[str]:
    """Return invariant violation messages for Swift sources under root."""
    violations: list[str] = []
    swift_roots = [
        root / "Packages",
        root / "Keyboard",
        root / "Universe Keyboard",
        root / "KeyboardTests",
        root / "UniverseKeyboardTests",
        root / "KeyboardLayoutIntegrationTests",
    ]
    logger_guard_active = _logger_is_enabled_banned(root)
    for base in swift_roots:
        if not base.exists():
            continue
        for path in sorted(base.rglob("*.swift")):
            rel = path.relative_to(root).as_posix()
            raw = path.read_text(encoding="utf-8", errors="replace")
            code = strip_comments_and_strings(raw)

            unchecked_count = len(UNCHECKED_SENDABLE_RE.findall(code))
            allowed_unchecked = RATCHETED_UNCHECKED_SENDABLE.get(rel, 0)
            if unchecked_count > allowed_unchecked:
                violations.append(
                    f"{rel}: found {unchecked_count} '@unchecked Sendable' "
                    f"(allowed ratchet={allowed_unchecked})"
                )

            unsafe_count = len(NONISOLATED_UNSAFE_RE.findall(code))
            allowed_unsafe = RATCHETED_NONISOLATED_UNSAFE.get(rel, 0)
            if unsafe_count > allowed_unsafe:
                violations.append(
                    f"{rel}: found {unsafe_count} 'nonisolated(unsafe)' "
                    f"(allowed ratchet={allowed_unsafe})"
                )

            if rel.startswith("Keyboard/"):
                if EXTENSION_DEPLOY_RE.search(code):
                    violations.append(
                        f"{rel}: Keyboard Extension must not reference Rime deployment APIs"
                    )

            if rel.startswith("Keyboard/Controllers/") or rel.startswith(
                "Packages/KeyboardCore/Sources/KeyboardCore/"
            ):
                sync_count = len(SYNCHRONIZE_RE.findall(code))
                allowed_sync = RATCHETED_KEYBOARD_SYNC.get(rel, 0)
                if sync_count > allowed_sync:
                    violations.append(
                        f"{rel}: found {sync_count} '.synchronize()' calls in hot-path module "
                        f"(allowed ratchet={allowed_sync})"
                    )

            if rel.startswith(TEST_SOURCE_TEXT_PREFIXES) and rel not in RATCHETED_SOURCE_TEXT_TESTS:
                if "#filePath" in code and "contentsOf:" in code:
                    violations.append(
                        f"{rel}: new Swift tests must test behavior/API, not read source text via #filePath + contentsOf:"
                    )

            if logger_guard_active:
                logger_count = len(LOGGER_IS_ENABLED_TYPE_RE.findall(code))
                if logger_count:
                    violations.append(
                        f"{rel}: found {logger_count} 'isEnabled(type:' call(s); "
                        "os.Logger.isEnabled(type:) requires iOS 26+ and crashes at launch "
                        "when the deployment target is lower (dyld missing symbol)"
                    )
    return violations


def main() -> int:
    parser = argparse.ArgumentParser(description="Check Swift architectural invariants.")
    parser.add_argument("--root", default=".", help="Repository root path")
    args = parser.parse_args()
    root = pathlib.Path(args.root).resolve()
    violations = scan_repo(root)
    if violations:
        for item in violations:
            print(f"FAIL: {item}", file=sys.stderr)
        return 1
    print("PASS: Swift architectural invariants verified")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

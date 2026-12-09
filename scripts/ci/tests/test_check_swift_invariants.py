"""Tests for scripts/ci/check_swift_invariants.py."""

import pathlib
import tempfile
import unittest

from scripts.ci import check_swift_invariants


class CheckSwiftInvariantsTests(unittest.TestCase):
    def _write(self, root: pathlib.Path, rel: str, content: str) -> None:
        target = root / rel
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(content, encoding="utf-8")

    def test_rejects_new_unchecked_sendable(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            self._write(root, "Packages/KeyboardCore/Sources/KeyboardCore/Foo.swift", "final class Foo: @unchecked Sendable {}\n")
            violations = check_swift_invariants.scan_repo(root)
            self.assertEqual(len(violations), 1)
            self.assertIn("@unchecked Sendable", violations[0])

    def test_rejects_extension_rime_deployment(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            self._write(root, "Keyboard/Controllers/Foo.swift", "func f() { RimeDeployer.run() }\n")
            violations = check_swift_invariants.scan_repo(root)
            self.assertEqual(len(violations), 1)
            self.assertIn("Keyboard Extension", violations[0])

    def test_rejects_new_hot_path_synchronize(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            self._write(root, "Keyboard/Controllers/Bar.swift", "func tap() { defaults.synchronize() }\n")
            violations = check_swift_invariants.scan_repo(root)
            self.assertEqual(len(violations), 1)
            self.assertIn(".synchronize()", violations[0])

    def test_rejects_new_source_text_test_using_filepath(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            self._write(
                root,
                "UniverseKeyboardTests/FakeContractTests.swift",
                "let src = try String(contentsOf: URL(fileURLWithPath: #filePath))\n",
            )
            violations = check_swift_invariants.scan_repo(root)
            self.assertEqual(len(violations), 1)
            self.assertIn("#filePath", violations[0])

    def test_ignores_comments_and_accepts_clean_code(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            self._write(
                root,
                "Keyboard/Controllers/Clean.swift",
                "// Never use @unchecked Sendable or RimeDeployer here\nstruct Clean: Sendable {}\n",
            )
            self.assertEqual(check_swift_invariants.scan_repo(root), [])

    # BUG-106-IOS18-DYLD-LOGGER-001: os.Logger.isEnabled(type:) guard.
    PBXPROJ = 'Universe Keyboard.xcodeproj/project.pbxproj'
    LOGGER_CALL = "func trace() {\n    guard logger.isEnabled(type: .debug) else { return }\n}\n"

    def test_rejects_logger_is_enabled_type_below_ios26(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            self._write(root, self.PBXPROJ, "\t\t\t\tIPHONEOS_DEPLOYMENT_TARGET = 17.0;\n")
            self._write(root, "Keyboard/Services/Diag.swift", self.LOGGER_CALL)
            violations = check_swift_invariants.scan_repo(root)
            self.assertEqual(len(violations), 1)
            self.assertIn("isEnabled(type:", violations[0])

    def test_rejects_qualified_logger_is_enabled_type_from_package_floor(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            self._write(root, "Packages/KeyboardCore/Package.swift", '    platforms: [.iOS("17.0")],\n')
            self._write(
                root,
                "Universe Keyboard/Services/Diag.swift",
                "func trace() { if os.Logger.isEnabled(type: .debug) {} }\n",
            )
            violations = check_swift_invariants.scan_repo(root)
            self.assertEqual(len(violations), 1)
            self.assertIn("Universe Keyboard/Services/Diag.swift", violations[0])

    def test_fails_closed_when_deployment_target_undeclared(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            self._write(root, "Keyboard/Services/Diag.swift", self.LOGGER_CALL)
            self.assertEqual(len(check_swift_invariants.scan_repo(root)), 1)

    def test_allows_logger_is_enabled_type_at_ios26(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            self._write(root, self.PBXPROJ, "\t\t\t\tIPHONEOS_DEPLOYMENT_TARGET = 26.0;\n")
            self._write(root, "Packages/KeyboardCore/Package.swift", "    platforms: [.iOS(.v26)],\n")
            self._write(root, "Keyboard/Services/Diag.swift", self.LOGGER_CALL)
            self.assertEqual(check_swift_invariants.scan_repo(root), [])

    def test_lowest_declared_target_decides(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            self._write(root, self.PBXPROJ, "IPHONEOS_DEPLOYMENT_TARGET = 26.0;\nIPHONEOS_DEPLOYMENT_TARGET = 17.0;\n")
            self._write(root, "Keyboard/Services/Diag.swift", self.LOGGER_CALL)
            self.assertEqual(len(check_swift_invariants.scan_repo(root)), 1)

    def test_ignores_logger_is_enabled_type_in_comments(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            self._write(root, self.PBXPROJ, "IPHONEOS_DEPLOYMENT_TARGET = 17.0;\n")
            self._write(
                root,
                "Keyboard/Services/Diag.swift",
                "// Do not call logger.isEnabled(type: .debug) below iOS 26\n"
                "func trace() { logger.debug(\"x\") }\n",
            )
            self.assertEqual(check_swift_invariants.scan_repo(root), [])


if __name__ == "__main__":
    unittest.main()

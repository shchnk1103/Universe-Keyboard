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


if __name__ == "__main__":
    unittest.main()

"""Static checks that keep the manifest, the docs and the command files in step.

    python -m unittest discover -s tests -v
"""

import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
MANIFEST = (ROOT / "extension.yml").read_text(encoding="utf-8")
README = (ROOT / "README.md").read_text(encoding="utf-8")
CHANGELOG = (ROOT / "CHANGELOG.md").read_text(encoding="utf-8")
EXTENSION_ID = re.search(r'^\s+id:\s*"([^"]+)"', MANIFEST, re.M).group(1)
VERSION = re.search(r'^\s+version:\s*"([^"]+)"', MANIFEST, re.M).group(1)
COMMAND_FILES = re.findall(r'^\s+file:\s*"([^"]+)"', MANIFEST, re.M)


def frontmatter(text):
    match = re.match(r"---\n(.*?)\n---\n", text, re.S)
    return match.group(1) if match else ""


class VersionIsStatedOnce(unittest.TestCase):
    """The version lives in four places; a release that misses one ships a lie."""

    def test_readme_badge(self):
        self.assertIn(f"![Version {VERSION}]", README)
        self.assertIn(f"badge/version-{VERSION}-", README)

    def test_readme_install_url(self):
        tags = re.findall(r"archive/refs/tags/v([0-9][^/\s]*)\.zip", README)
        self.assertEqual(tags, [VERSION])

    def test_readme_footer(self):
        self.assertIn(f"*Extension Version: {VERSION} |", README)

    def test_changelog_latest_release(self):
        releases = re.findall(r"^## \[([0-9][^\]]*)\]", CHANGELOG, re.M)
        self.assertEqual(releases[0], VERSION)

    def test_speckit_requirement_matches_readme(self):
        required = re.search(r'speckit_version:\s*"([^"]+)"', MANIFEST).group(1)
        self.assertIn(f"Spec Kit: {required}*", README)


class CommandFiles(unittest.TestCase):
    def test_every_declared_command_exists(self):
        self.assertTrue(COMMAND_FILES)
        for relative in COMMAND_FILES:
            self.assertTrue((ROOT / relative).is_file(), relative)

    def test_prerequisite_script_points_at_spec_kit_core(self):
        """Regression guard for 1.1.0.

        Since Spec Kit 0.12.6 a bare `scripts/...` in an extension command's
        `scripts:` frontmatter resolves to `.specify/extensions/<id>/scripts/`.
        check-prerequisites belongs to Spec Kit core, which is reached with two
        `../` segments on old and new CLIs alike.
        """
        for relative in COMMAND_FILES:
            entries = re.findall(
                r"^\s+(sh|ps|py):\s*(\S+)", frontmatter((ROOT / relative).read_text(encoding="utf-8")), re.M
            )
            self.assertTrue(entries, f"{relative} declares no scripts")
            for variant, path in entries:
                self.assertTrue(
                    path.startswith("../../scripts/"), f"{relative} {variant}: {path}"
                )

    def test_referenced_extension_scripts_are_shipped(self):
        """A command may only name an installed script this repository contains."""
        prefix = f".specify/extensions/{EXTENSION_ID}/"
        seen = set()
        for relative in COMMAND_FILES:
            body = (ROOT / relative).read_text(encoding="utf-8")
            for path in re.findall(re.escape(prefix) + r"(scripts/[\w./-]+)", body):
                seen.add(path)
                self.assertTrue((ROOT / path).is_file(), f"{relative} names {path}")
        self.assertTrue(seen, "no command references an extension script")

    def test_shipped_scripts_are_not_ignored(self):
        ignored = [
            line.strip()
            for line in (ROOT / ".extensionignore").read_text(encoding="utf-8").splitlines()
            if line.strip() and not line.startswith("#")
        ]
        for pattern in ignored:
            self.assertFalse(pattern.strip("/").startswith("scripts"), pattern)


class StatusVocabulary(unittest.TestCase):
    """All three commands must speak the same seven statuses."""

    STATUSES = {
        "OPEN", "RESOLUTION_PLANNED", "MITIGATED", "WORSENED",
        "RESOLVED", "ACCEPTED_RISK", "STALE",
    }

    def test_no_command_invents_a_status(self):
        for relative in COMMAND_FILES:
            body = (ROOT / relative).read_text(encoding="utf-8")
            used = set(re.findall(r"\*\*Status\*\*: ([A-Z_]+)", body))
            self.assertLessEqual(used, self.STATUSES, relative)


if __name__ == "__main__":
    unittest.main()

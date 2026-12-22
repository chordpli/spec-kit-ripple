"""Behaviour tests for scripts/*/ripple-snapshot.

One suite, run against every implementation available on the machine (bash on
POSIX, PowerShell where `pwsh` or `powershell` exists), so the two scripts are
held to the same contract.

    python -m unittest discover -s tests -v

RIPPLE_TEST_BASH and RIPPLE_TEST_POWERSHELL choose the interpreter, e.g.
`/bin/bash` (3.2 on macOS) or `powershell` (Windows PowerShell 5.1).
"""

import json
import os
import shutil
import stat
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
BASH_SCRIPT = ROOT / "scripts" / "bash" / "ripple-snapshot.sh"
PS_SCRIPT = ROOT / "scripts" / "powershell" / "ripple-snapshot.ps1"

FEATURE = "specs/001-photo-upload"

# bash flag -> PowerShell parameter
PS_FLAGS = {
    "--base": "-Base",
    "--since": "-Since",
    "--feature-dir": "-FeatureDir",
    "--exclude": "-Exclude",
    "--json": "-Json",
}


def implementations():
    found = {}
    bash = os.environ.get("RIPPLE_TEST_BASH") or "bash"
    if os.name != "nt" and shutil.which(bash):
        found["bash"] = [bash, str(BASH_SCRIPT)]
    shell = os.environ.get("RIPPLE_TEST_POWERSHELL")
    shell = shutil.which(shell) if shell else shutil.which("pwsh") or shutil.which("powershell")
    if shell:
        found["powershell"] = [shell, "-NoProfile", "-NonInteractive", "-File", str(PS_SCRIPT)]
    return found


IMPLEMENTATIONS = implementations()


def git(repo, *args):
    done = subprocess.run(
        ["git", *args], cwd=repo, capture_output=True, text=True, encoding="utf-8"
    )
    if done.returncode != 0:
        raise AssertionError(f"git {' '.join(args)} failed: {done.stderr}")
    return done.stdout.strip()


def write(repo, relative, content="x\n"):
    path = Path(repo) / relative
    path.parent.mkdir(parents=True, exist_ok=True)
    if isinstance(content, bytes):
        path.write_bytes(content)
    else:
        path.write_text(content, encoding="utf-8")


class SnapshotContract:
    """Mixed into one TestCase per implementation."""

    impl = None

    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.repo = Path(self._tmp.name).resolve() / "repo"
        self.repo.mkdir()
        git(self.repo, "init", "-q", "-b", "main", ".")
        git(self.repo, "config", "user.email", "ripple@example.invalid")
        git(self.repo, "config", "user.name", "Ripple Tests")
        git(self.repo, "config", "commit.gpgsign", "false")
        git(self.repo, "config", "core.autocrlf", "false")
        write(self.repo, "src/keep.txt", "keep\n")
        write(self.repo, "src/edit.txt", "before\n")
        write(self.repo, "src/remove.txt", "remove\n")
        write(self.repo, "src/old-name.txt", "a line that stays the same\n" * 8)
        write(self.repo, f"{FEATURE}/spec.md", "# spec\n")
        git(self.repo, "add", "-A")
        git(self.repo, "commit", "-q", "-m", "base")
        git(self.repo, "checkout", "-q", "-b", "001-photo-upload")

    def tearDown(self):
        self._tmp.cleanup()

    # -- helpers --------------------------------------------------------------

    def run_script(self, *args, cwd=None):
        command = list(IMPLEMENTATIONS[self.impl])
        if self.impl == "powershell":
            command += [PS_FLAGS.get(a, a) for a in args]
        else:
            command += list(args)
        return subprocess.run(
            command, cwd=cwd or self.repo, capture_output=True, text=True, encoding="utf-8"
        )

    def snapshot(self, *args, cwd=None):
        done = self.run_script(*args, cwd=cwd)
        self.assertEqual(done.returncode, 0, done.stderr)
        try:
            return json.loads(done.stdout)
        except json.JSONDecodeError as error:
            self.fail(f"stdout is not JSON ({error}): stdout={done.stdout!r} stderr={done.stderr!r}")

    def implement(self):
        """An uncommitted implementation, the way /speckit.implement leaves it."""
        write(self.repo, "src/edit.txt", "after\n")                      # unstaged edit
        write(self.repo, "src/staged.txt", "staged\n")
        git(self.repo, "add", "src/staged.txt")                          # staged new file
        write(self.repo, "src/untracked.txt", "untracked\n")             # untracked new file
        (self.repo / "src/remove.txt").unlink()                          # deletion
        git(self.repo, "mv", "src/old-name.txt", "src/new-name.txt")     # rename
        write(self.repo, f"{FEATURE}/tasks.md", "- [X] T001\n")          # Spec Kit artifact
        write(self.repo, ".specify/scripts/tool.sh", "#!/bin/sh\n")      # Spec Kit tooling

    @staticmethod
    def by_path(entries):
        return {entry["path"]: entry for entry in entries}

    # -- baseline -------------------------------------------------------------

    def test_change_set_covers_committed_staged_unstaged_and_untracked(self):
        write(self.repo, "src/committed.txt", "committed\n")
        git(self.repo, "add", "src/committed.txt")
        git(self.repo, "commit", "-q", "-m", "feature commit")
        self.implement()

        out = self.snapshot("--feature-dir", FEATURE)
        changes = self.by_path(out["change_set"])

        self.assertEqual(changes["src/committed.txt"]["status"], "A")
        self.assertEqual(changes["src/edit.txt"]["status"], "M")
        self.assertEqual(changes["src/staged.txt"]["status"], "A")
        self.assertEqual(changes["src/untracked.txt"]["status"], "A")
        self.assertEqual(changes["src/remove.txt"]["status"], "D")
        self.assertEqual(changes["src/new-name.txt"]["status"], "R")
        self.assertEqual(changes["src/new-name.txt"]["old_path"], "src/old-name.txt")
        self.assertNotIn("src/keep.txt", changes)

    def test_spec_kit_artifacts_are_not_implementation(self):
        self.implement()
        write(self.repo, f"{FEATURE}/ripple-report.md", "# Ripple Report\n")

        out = self.snapshot("--feature-dir", FEATURE)

        for path in self.by_path(out["change_set"]):
            self.assertFalse(path.startswith(FEATURE), path)
            self.assertFalse(path.startswith(".specify"), path)
        self.assertIn(FEATURE, out["excluded"])
        self.assertIn(".specify", out["excluded"])

    def test_feature_dir_may_be_absolute(self):
        self.implement()
        out = self.snapshot("--feature-dir", str(self.repo / FEATURE))
        self.assertIn(FEATURE, out["excluded"])
        self.assertNotIn(f"{FEATURE}/tasks.md", self.by_path(out["change_set"]))

    @unittest.skipIf(os.name == "nt", "symlinks need privileges on Windows")
    def test_feature_dir_through_a_symlink(self):
        self.implement()
        link = self.repo.parent / "link-to-repo"
        link.symlink_to(self.repo, target_is_directory=True)

        out = self.snapshot("--feature-dir", str(link / FEATURE))

        self.assertIn(FEATURE, out["excluded"])

    def test_feature_dir_outside_the_repository_is_rejected(self):
        with tempfile.TemporaryDirectory() as elsewhere:
            done = self.run_script("--feature-dir", str(Path(elsewhere).resolve()))
        self.assertEqual(done.returncode, 1)
        self.assertEqual(done.stdout.strip(), "")

    def test_relative_feature_dir_may_not_climb_out(self):
        """git rejects such a pathspec; that must not come back as "no changes"."""
        self.implement()
        done = self.run_script("--feature-dir", "../elsewhere")
        self.assertEqual(done.returncode, 1)
        self.assertEqual(done.stdout.strip(), "")

    def test_baseline_is_the_merge_base_with_the_detected_branch(self):
        base = git(self.repo, "rev-parse", "main")
        write(self.repo, "src/committed.txt")
        git(self.repo, "add", "-A")
        git(self.repo, "commit", "-q", "-m", "feature commit")

        out = self.snapshot()

        self.assertEqual(out["base_ref"], "main")
        self.assertEqual(out["base"], base)
        self.assertEqual(out["head"], git(self.repo, "rev-parse", "HEAD"))
        self.assertEqual(out["branch"], "001-photo-upload")
        self.assertIsNone(out["since"])

    def test_base_override(self):
        git(self.repo, "branch", "develop")
        write(self.repo, "src/on-main-only.txt")
        git(self.repo, "checkout", "-q", "main")
        git(self.repo, "add", "-A")
        git(self.repo, "commit", "-q", "-m", "main moved on")
        git(self.repo, "checkout", "-q", "001-photo-upload")

        out = self.snapshot("--base", "develop")

        self.assertEqual(out["base_ref"], "develop")
        self.assertEqual(out["base"], git(self.repo, "rev-parse", "develop"))

    def test_no_baseline_is_an_error_not_an_empty_result(self):
        git(self.repo, "checkout", "-q", "-b", "trunk")
        git(self.repo, "branch", "-D", "main")
        git(self.repo, "branch", "-D", "001-photo-upload")

        done = self.run_script()

        self.assertEqual(done.returncode, 2)
        self.assertEqual(done.stdout.strip(), "")
        self.assertIn("--base", done.stderr)

    def test_unknown_base_ref_is_an_error(self):
        done = self.run_script("--base", "no-such-branch")
        self.assertEqual(done.returncode, 2)

    def test_outside_a_repository(self):
        with tempfile.TemporaryDirectory() as elsewhere:
            done = self.run_script(cwd=elsewhere)
        self.assertEqual(done.returncode, 3)

    def test_runs_from_a_subdirectory(self):
        self.implement()
        out = self.snapshot("--feature-dir", FEATURE, cwd=self.repo / "src")
        changes = self.by_path(out["change_set"])
        self.assertIn("src/edit.txt", changes)
        self.assertNotIn(f"{FEATURE}/tasks.md", changes)
        self.assertNotIn(".specify/scripts/tool.sh", changes)

    # -- snapshot -------------------------------------------------------------

    def test_snapshot_is_a_tree_and_leaves_the_repository_untouched(self):
        self.implement()
        status_before = git(self.repo, "status", "--porcelain=v1", "--untracked-files=all")
        staged_before = git(self.repo, "diff", "--cached", "--name-status")
        refs_before = git(self.repo, "for-each-ref")

        out = self.snapshot("--feature-dir", FEATURE)

        self.assertEqual(git(self.repo, "cat-file", "-t", out["snapshot"]), "tree")
        self.assertEqual(
            git(self.repo, "status", "--porcelain=v1", "--untracked-files=all"), status_before
        )
        self.assertEqual(git(self.repo, "diff", "--cached", "--name-status"), staged_before)
        self.assertEqual(git(self.repo, "for-each-ref"), refs_before)

    def test_snapshot_holds_untracked_content(self):
        self.implement()
        out = self.snapshot()
        self.assertEqual(
            git(self.repo, "show", f"{out['snapshot']}:src/untracked.txt"), "untracked"
        )

    def test_ignored_files_stay_out(self):
        write(self.repo, ".gitignore", "build/\n")
        write(self.repo, "build/output.bin", "ignored\n")
        out = self.snapshot()
        changes = self.by_path(out["change_set"])
        self.assertEqual(changes[".gitignore"]["status"], "A")
        self.assertNotIn("build/output.bin", changes)

    def test_feature_dir_naming_the_repository_root_is_refused(self):
        """Excluding the root would report "nothing changed" for any change."""
        self.implement()
        for value in (".", "./", str(self.repo)):
            with self.subTest(value=value):
                done = self.run_script("--feature-dir", value)
                self.assertEqual(done.returncode, 1, done.stderr)
                self.assertEqual(done.stdout.strip(), "")

    def test_exclude_naming_the_root_or_outside_is_refused(self):
        self.implement()
        for value in (".", "./", "../elsewhere"):
            with self.subTest(value=value):
                done = self.run_script("--exclude", value)
                self.assertEqual(done.returncode, 1, done.stderr)
                self.assertEqual(done.stdout.strip(), "")

    def test_several_excludes(self):
        write(self.repo, "vendor/lib.txt")
        write(self.repo, "third_party/dep.txt")
        write(self.repo, "src/real.txt")
        if self.impl == "powershell":
            out = self.snapshot("-Exclude", "vendor,third_party/")
        else:
            out = self.snapshot("--exclude", "vendor", "--exclude", "third_party/")
        changes = self.by_path(out["change_set"])
        self.assertNotIn("vendor/lib.txt", changes)
        self.assertNotIn("third_party/dep.txt", changes)
        self.assertIn("src/real.txt", changes)
        self.assertEqual(out["excluded"], [".specify", "vendor", "third_party"])

    def test_extra_excludes(self):
        write(self.repo, "vendor/lib.txt")
        write(self.repo, "src/real.txt")
        out = self.snapshot("--exclude", "vendor")
        changes = self.by_path(out["change_set"])
        self.assertNotIn("vendor/lib.txt", changes)
        self.assertIn("src/real.txt", changes)
        self.assertIn("vendor", out["excluded"])

    def git_dir_listing(self):
        """Every file under .git except the object store, with the index bytes."""
        git_dir = self.repo / ".git"
        files = sorted(
            str(path.relative_to(git_dir)).replace(os.sep, "/")
            for path in git_dir.rglob("*")
            if path.is_file() and "objects" not in path.relative_to(git_dir).parts
        )
        return files, (git_dir / "index").read_bytes()

    def test_nothing_is_left_in_the_git_directory(self):
        self.implement()
        before = self.git_dir_listing()
        self.snapshot("--feature-dir", FEATURE)
        self.assertEqual(self.git_dir_listing(), before)

    def test_split_index_repository_gains_no_shared_index(self):
        git(self.repo, "update-index", "--split-index")
        self.implement()
        before = self.git_dir_listing()
        out = self.snapshot("--feature-dir", FEATURE)
        self.assertEqual(self.git_dir_listing(), before)
        self.assertIn("src/untracked.txt", self.by_path(out["change_set"]))

    @unittest.skipIf(os.name == "nt", "POSIX permissions")
    def test_unreadable_file_fails_instead_of_guessing(self):
        if os.geteuid() == 0:
            self.skipTest("root reads everything")
        write(self.repo, "src/secret.txt", "cannot read\n")
        target = self.repo / "src/secret.txt"
        target.chmod(0)
        try:
            done = self.run_script()
        finally:
            target.chmod(stat.S_IRUSR | stat.S_IWUSR)
        self.assertEqual(done.returncode, 4)
        self.assertEqual(done.stdout.strip(), "")

    # -- incremental ----------------------------------------------------------

    def test_nothing_changed_since_the_snapshot(self):
        self.implement()
        first = self.snapshot("--feature-dir", FEATURE)

        second = self.snapshot("--feature-dir", FEATURE, "--since", first["snapshot"])

        self.assertTrue(second["since"]["valid"])
        self.assertEqual(second["since"]["changed"], [])
        self.assertEqual(second["snapshot"], first["snapshot"])

    def test_incremental_set_is_only_what_changed_after_the_scan(self):
        """The regression this script exists for.

        The implementation is uncommitted, so HEAD never moves. Anchoring on a
        commit would report the whole implementation as "changed since the last
        scan"; anchoring on the snapshot reports the two later edits only.
        """
        self.implement()
        first = self.snapshot("--feature-dir", FEATURE)
        head_at_scan = git(self.repo, "rev-parse", "HEAD")

        write(self.repo, "src/edit.txt", "after the fix\n")
        write(self.repo, "src/fix-helper.txt", "new in the fix\n")
        write(self.repo, f"{FEATURE}/ripple-report.md", "# Ripple Report\n")

        second = self.snapshot("--feature-dir", FEATURE, "--since", first["snapshot"])
        changed = self.by_path(second["since"]["changed"])

        self.assertEqual(git(self.repo, "rev-parse", "HEAD"), head_at_scan)
        self.assertEqual(sorted(changed), ["src/edit.txt", "src/fix-helper.txt"])
        self.assertEqual(changed["src/edit.txt"]["status"], "M")
        self.assertEqual(changed["src/fix-helper.txt"]["status"], "A")
        self.assertGreater(len(second["change_set"]), len(changed))

    def test_reverting_a_file_to_its_scanned_state_drops_it(self):
        self.implement()
        first = self.snapshot()
        write(self.repo, "src/edit.txt", "something else\n")
        write(self.repo, "src/edit.txt", "after\n")

        second = self.snapshot("--since", first["snapshot"])

        self.assertEqual(second["since"]["changed"], [])

    def test_since_accepts_a_commit(self):
        """Reports written by 1.1.x carry a commit SHA, not a tree."""
        head = git(self.repo, "rev-parse", "HEAD")
        self.implement()

        out = self.snapshot("--feature-dir", FEATURE, "--since", head)

        self.assertTrue(out["since"]["valid"])
        self.assertIn("src/edit.txt", self.by_path(out["since"]["changed"]))

    def test_unknown_snapshot_is_reported_invalid(self):
        out = self.snapshot("--since", "0123456789abcdef0123456789abcdef01234567")
        self.assertFalse(out["since"]["valid"])
        self.assertEqual(out["since"]["changed"], [])

    # -- awkward content ------------------------------------------------------

    def test_binary_files_are_listed(self):
        write(self.repo, "assets/logo.bin", bytes(range(256)) * 4)
        write(self.repo, "src/text.txt", "text\n")

        out = self.snapshot()

        self.assertEqual(out["binary"], ["assets/logo.bin"])

    def test_paths_survive_json(self):
        names = ["src/with space.txt", "src/한글.txt", "src/it's.txt"]
        if os.name != "nt":
            names.append('src/quo"te.txt')
        for name in names:
            write(self.repo, name)

        out = self.snapshot()

        changes = self.by_path(out["change_set"])
        for name in names:
            self.assertIn(name, changes)

    @unittest.skipIf(os.name == "nt", "NTFS forbids control characters in names")
    def test_control_characters_in_a_path_survive_json(self):
        name = "src/bell\x07and\x01soh.txt"
        write(self.repo, name)
        out = self.snapshot()
        self.assertIn(name, self.by_path(out["change_set"]))

    def test_feature_dir_with_pathspec_metacharacters(self):
        feature = "specs/002-[draft]*"
        if os.name == "nt":
            feature = "specs/002-[draft]"
        write(self.repo, f"{feature}/tasks.md")
        write(self.repo, "src/real.txt")

        out = self.snapshot("--feature-dir", feature)

        changes = self.by_path(out["change_set"])
        self.assertNotIn(f"{feature}/tasks.md", changes)
        self.assertIn("src/real.txt", changes)


def load_tests(loader, standard_tests, pattern):
    suite = unittest.TestSuite()
    for name in sorted(IMPLEMENTATIONS):
        case = type(f"Snapshot_{name}", (SnapshotContract, unittest.TestCase), {"impl": name})
        suite.addTests(loader.loadTestsFromTestCase(case))
    if not IMPLEMENTATIONS:
        raise unittest.SkipTest("neither bash nor PowerShell is available")
    return suite


if __name__ == "__main__":
    unittest.main()

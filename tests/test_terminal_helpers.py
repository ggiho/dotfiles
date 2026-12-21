"""Offline regression tests for the zsh note helpers and Bash file pickers."""

import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1] / "dot_config/zsh"


class Helpers(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.home = Path(tmp.name).resolve()
        self.inbox = self.home / "00 Inbox"
        self.blog = self.home / "50_Blog"
        self.inbox.mkdir()
        self.blog.mkdir()
        self.note = self.inbox / "한글 [1] note.md"
        self.note.write_text("---\ntitle: test\n---\n")
        self.env = dict(
            os.environ,
            HOME=str(self.home),
            NOTES_DIR=str(self.home),
            PATH=f"{self.home}:{os.environ['PATH']}",
            ALIASES=str(ROOT / "aliases.zsh"),
        )
        self.stub("trash", "exit 1")
        self.stub("fzf", "cat")
        self.stub("zoxide", 'printf "%s\\n" "$HOME"')
        self.stub(
            "nvim",
            """if [ "$1" = -u ]; then
  "$REAL_NVIM" -i NONE -n -c 'lua vim.v.oldfiles={vim.env.NOTE,vim.env.SECOND}' "$@"
else
  for arg in "$@"; do
    [ "$arg" = -- ] || printf '%s\\0' "$arg" >> "$HOME/opened"
  done
fi""",
        )
        self.env["NOTE"] = str(self.note)
        self.env["REAL_NVIM"] = shutil.which("nvim")

    def stub(self, name, body):
        script = self.home / name
        script.write_text("#!/bin/bash\n" + body + "\n")
        script.chmod(0o700)

    def shell(self, command):
        return subprocess.run(
            ["zsh", "-dfc", 'source "$ALIASES"; ' + command],
            cwd=self.home,
            env=self.env,
            capture_output=True,
            check=False,
        )

    def test_archive_collision(self):
        target = self.home / "40 Zettelkasten/43 Permanent Notes/dev" / self.note.name
        target.parent.mkdir(parents=True)
        target.write_text("existing")
        self.note.write_text("tags: [dev]\n")
        self.shell('og "$NOTES_INBOX"')
        self.assertEqual(target.read_text(), "existing")
        self.assertEqual(self.note.read_text(), "tags: [dev]\n")

    def test_review_trash_failure(self):
        self.shell("clear() { :; }; read() { a=d; }; zk_review")
        self.assertTrue(self.note.exists())

    def test_publish_collision(self):
        target = self.blog / self.note.name
        target.write_text("existing")
        original = self.note.read_bytes()
        self.assertNotEqual(self.shell('npub "$NOTE"').returncode, 0)
        self.assertEqual(target.read_text(), "existing")
        self.assertEqual(self.note.read_bytes(), original)

    def test_publish(self):
        self.assertEqual(self.shell('npub "$NOTE"').returncode, 0)
        self.assertFalse(self.note.exists())
        self.assertIn("publish: true", (self.blog / self.note.name).read_text())

    def test_trash_failure(self):
        target = self.blog / "entry.md"
        target.write_text("keep")
        self.assertNotEqual(self.shell("ndel entry").returncode, 0)
        self.assertEqual(target.read_text(), "keep")

    def test_trash(self):
        self.stub("trash", 'mv "$1" "$HOME/trashed"')
        (self.blog / "entry.md").write_text("recoverable")
        self.assertEqual(self.shell("ndel entry.md").returncode, 0)
        self.assertEqual((self.home / "trashed").read_text(), "recoverable")

    def picker(self, name, *args):
        subprocess.run(
            ["/bin/bash", ROOT / "scripts" / ("executable_" + name + ".sh"), *args],
            cwd=self.home,
            env=self.env,
            check=True,
            timeout=10,
        )
        return (self.home / "opened").read_bytes().rstrip(b"\0").split(b"\0")

    def test_zoxide_single(self):
        self.stub("fzf", "exit 1")
        paths = self.picker("zoxide_openfiles_nvim", "note")
        self.assertEqual([Path(os.fsdecode(p)).name for p in paths], [self.note.name])

    def test_zoxide_multiple_directories(self):
        other = self.blog / "another note.md"
        other.touch()
        self.stub("zoxide", 'printf "%s\\n" "$HOME/00 Inbox" "$HOME/50_Blog"')
        self.stub("fzf", 'cat > "$HOME/matches"; cat "$HOME/matches"')
        self.picker("zoxide_openfiles_nvim", "note")
        self.assertEqual(
            (self.home / "matches").read_bytes().split(b"\0"),
            [os.fsencode(self.note), os.fsencode(other), b""],
        )

    def test_oldfiles(self):
        other = self.blog / "another note.md"
        other.touch()
        self.env["SECOND"] = str(other)
        self.assertEqual(
            self.picker("fzf_listoldfiles"),
            [os.fsencode(self.note), os.fsencode(other)],
        )


if __name__ == "__main__":
    unittest.main()

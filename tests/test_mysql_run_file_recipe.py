"""Run mysql-run-file with fake mysql/security; never connect to a database."""

import fcntl
import os
import pty
import subprocess
import tempfile
import termios
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1] / "dot_config/justfile"

FAKE_MYSQL = """#!/usr/bin/env python3
import os, sys
if '-N' in sys.argv:
    print(os.environ.get('FAKE_RO', '0'))
    sys.exit(0)
fail = int(os.environ.get('FAKE_FAIL_AT', '0'))
with open(os.environ['CAPTURE'], 'a') as cap:
    for n, line in enumerate(sys.stdin, 1):
        cap.write(line)
        if n == fail:
            sys.stderr.write(f'ERROR 1146 (42S02) at line {n}: Table x doesnt exist\\n')
            sys.exit(1)
        if 'update' in line:
            print('Rows matched: 1  Changed: 1  Warnings: 0')
"""


class RunFileRecipeTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.work = Path(temp.name).resolve()
        (self.work / "bin").mkdir()
        for name, body in (("mysql", FAKE_MYSQL), ("security", "#!/bin/sh\necho pw\n")):
            tool = self.work / "bin" / name
            tool.write_text(body)
            tool.chmod(0o755)
        hosts = self.work / ".config/mysql/hosts"
        hosts.parent.mkdir(parents=True)
        hosts.write_text("Test DB:db.example:3306:tester\n")
        self.capture = self.work / "stdin.sql"
        self.sql = self.work / "a.sql"
        self.sql.write_text("".join(f"update t set c = '{i}' where id = {i};\n" for i in range(1, 6)))
        self.env = dict(
            os.environ,
            HOME=str(self.work),
            PATH=f"{self.work / 'bin'}:{os.environ['PATH']}",
            CAPTURE=str(self.capture),
        )

    def recipe(self, *args, answer=None, target="Test DB", **env):
        """answer: type this at the confirmation prompt (execute reads /dev/tty, so run under a pty)."""
        cmd = ["just", "--justfile", str(ROOT / "justfile"), "mysql-run-file", str(self.sql), target, *args]
        env = dict(self.env, **env)
        if answer is None:
            r = subprocess.run(cmd, env=env, capture_output=True, text=True, check=False)
            return r.returncode, r.stdout, r.stderr
        master, slave = pty.openpty()
        proc = subprocess.Popen(
            cmd, env=env, stdin=slave, stdout=slave, stderr=slave, start_new_session=True,
            preexec_fn=lambda: fcntl.ioctl(0, termios.TIOCSCTTY, 0),  # noqa: PLW1509 (test-only, single thread)
        )
        os.close(slave)
        out, asked = b"", False
        while True:
            try:
                chunk = os.read(master, 4096)
            except OSError:
                break
            if not chunk:
                break
            out += chunk
            if not asked and "입력 :".encode() in out:
                os.write(master, f"{answer}\n".encode())
                asked = True
        proc.wait()
        os.close(master)
        return proc.returncode, out.decode(), out.decode()

    def sent(self):
        return self.capture.read_text().splitlines() if self.capture.exists() else []

    def test_dry_runs_first_batch_and_rolls_back(self):
        rc, out, err = self.recipe("dry", "3")
        self.assertEqual(rc, 0, err)
        sent = self.sent()
        self.assertEqual(len(sent), 4)  # 3 statements + ROLLBACK
        self.assertTrue(sent[0].startswith("SET autocommit=0; update t set c = '1'"))
        self.assertEqual(sent[-1], "ROLLBACK;")
        self.assertNotIn("COMMIT", err)
        self.assertIn("ROLLBACK", err)
        self.assertIn("3 Rows matched: 1  Changed: 1", out)

    def test_target_can_be_host_name_or_label_and_unknown_is_refused(self):
        self.assertEqual(self.recipe("dry", "1", target="db.example")[0], 0)
        self.assertEqual(self.recipe("dry", "1", target="test db")[0], 0)
        rc, _, err = self.recipe("dry", "1", target="nope.example")
        self.assertNotEqual(rc, 0)
        self.assertIn("nope.example", err)

    def test_progress_is_printed_every_1000_statements(self):
        self.sql.write_text("".join(f"update t set c = '{i}' where id = {i};\n" for i in range(2500)))
        rc, out, err = self.recipe("dry", "2500")
        self.assertEqual(rc, 0, err)
        self.assertIn("진행 1000/2500", err)
        self.assertIn("진행 2000/2500", err)
        self.assertIn("2500 Rows matched: 1  Changed: 1", out)

    def test_dry_from_skips_earlier_lines(self):
        self.assertEqual(self.recipe("dry", "2", "4")[0], 0)
        self.assertIn("update t set c = '4'", self.sent()[0])
        self.assertEqual(len(self.sent()), 3)  # lines 4-5 + ROLLBACK

    def test_dry_refuses_ddl_transactions_and_multiple_statements(self):
        for line in ("DROP TABLE t;", "COMMIT;", "UPDATE t SET n=1; COMMIT;", "SET autocommit=1;", "/*! COMMIT */;"):
            with self.subTest(line=line):
                self.sql.write_text(line + "\n")
                self.assertNotEqual(self.recipe("dry")[0], 0)
                self.assertEqual(self.sent(), [])

    def test_dry_preserves_quoted_punctuation(self):
        self.sql.write_text("UPDATE t SET c = 'a;b #한글 -- text' WHERE id=1;\n")
        rc, _, err = self.recipe("dry")
        self.assertEqual(rc, 0, err)
        self.assertIn("a;b #한글 -- text", self.sent()[0])

    def test_reader_is_refused(self):
        rc, _, err = self.recipe("execute", "2", FAKE_RO="1")
        self.assertNotEqual(rc, 0)
        self.assertIn("읽기 전용", err)
        self.assertEqual(self.sent(), [])

    def test_line_without_semicolon_is_refused(self):
        self.sql.write_text("update t set c = 1;\nupdate t\n")
        rc, _, err = self.recipe("dry")
        self.assertNotEqual(rc, 0)
        self.assertIn("2:update t", err)
        self.assertEqual(self.sent(), [])

    def test_execute_commits_per_batch_and_reports_resume_line(self):
        rc, out, _ = self.recipe("execute", "2", answer="RUN")
        self.assertEqual(rc, 0, out)
        sent = self.sent()
        self.assertTrue(sent[0].startswith("SET autocommit=0; "))
        self.assertEqual([s.endswith(" COMMIT;") for s in sent[:5]], [False, True, False, True, False])
        self.assertEqual(sent[-1], "COMMIT;")

        self.capture.unlink()
        rc, out, _ = self.recipe("execute", "2", answer="RUN", FAKE_FAIL_AT="4")
        self.assertNotEqual(rc, 0)
        self.assertIn("파일 4 줄", out)
        self.assertIn("2 줄까지는 커밋됨", out)  # batch 2: lines 1-2 committed, 3-4 rolled back
        self.assertIn("execute 2 3", out)

    def test_wrong_confirmation_does_nothing(self):
        rc, out, _ = self.recipe("execute", "2", answer="nope")
        self.assertNotEqual(rc, 0)
        self.assertIn("확인 문구가 다르다", out)
        self.assertEqual(self.sent(), [])


if __name__ == "__main__":
    unittest.main()

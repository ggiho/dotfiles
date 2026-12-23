"""Interactive recipe checks with disposable files and offline CLI stand-ins."""

import os
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1] / "dot_config/justfile"


class RecipeFlow(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.work = Path(tmp.name).resolve()
        self.log = self.work / "calls"
        self.bin = self.work / "bin"
        self.bin.mkdir()
        self.env = dict(
            os.environ,
            HOME=str(self.work),
            PATH=f"{self.bin}:{os.environ['PATH']}",
            LOG=str(self.log),
            J_PICKER="1",
            AWS_PROFILE="mock",
            DDB_PYTHON=str(self.bin / "builder"),
            DDB_SCRIPT_DIR=str(self.work),
            JUST_PURGE_OPS_DIR=str(self.work / "ops"),
        )
        self.env.pop("MYSQLSH_TEST_PORT", None)
        db = self.work / ".config/mysql"
        db.mkdir(parents=True)
        (db / "hosts").write_text("Test:db.invalid:13308:tester\n")
        (db / "sanitize_users.py").write_text(
            "import shutil,sys; shutil.copy(*sys.argv[1:])"
        )
        for cmd in (
            "ssh",
            "aws",
            "mysql",
            "mysqlsh",
            "pt-show-grants",
            "pt-online-schema-change",
            "security",
            "lsof",
            "ps",
        ):
            self.tool(cmd, "exit 71")
        self.tool("security", "echo fixture")
        self.tool(
            "mysql",
            """case "$*" in
          *mysql.user*) echo user@localhost;;
          *information_schema.schemata*) echo analytics;;
          *information_schema.tables*) echo orders;;
          *) cat >/dev/null;;
        esac""",
        )
        self.tool("pt-show-grants", "echo 'CREATE USER example;'")
        self.tool("pt-online-schema-change", ":")
        self.tool("mysqlsh", ":")
        self.tool(
            "fzf",
            r"""
rows=$(cat)
case "$*" in *"${CANCEL:-never-match}"*) exit 130;; esac
case "$*" in
  *"config>"*) grep '.yaml$' <<<"$rows";;
  *"Output>"*) grep -i "${OUTPUT:-Summary}" <<<"$rows" | head -1;;
  *"dump users>"*) if [[ ${ALL:-} == yes ]]; then grep 'ALL USERS' <<<"$rows"; else grep 'user@localhost' <<<"$rows"; fi;;
  *"Action>"*) if [[ -n "${ACTION:-}" ]]; then grep -i "$ACTION" <<<"$rows" | head -1; else head -1 <<<"$rows"; fi;;
  *"dump schemas>"*) grep analytics <<<"$rows";;
  *"dump tables>"*) grep orders <<<"$rows";;
  *) head -1 <<<"$rows";;
esac""",
        )

    def tool(self, name, body):
        f = self.bin / name
        f.write_text(
            '#!/usr/bin/env bash\necho "' + name + ' $*" >>"$LOG"\n' + body + "\n"
        )
        f.chmod(0o755)

    def run_recipe(self, *args, stdin="", **extra):
        self.log.write_text("")
        return subprocess.run(
            [
                "just",
                "--justfile",
                str(ROOT / "justfile"),
                "--working-directory",
                str(self.work),
                *args,
            ],
            check=False,
            input=stdin,
            env=dict(self.env, **extra),
            capture_output=True,
            text=True,
            timeout=12,
        )

    def calls(self, name):
        return [
            line
            for line in self.log.read_text().splitlines()
            if line.startswith(name + " ")
        ]

    def test_cancel_user_selection_never_exports(self):
        self.run_recipe(
            "mysql-dump-users", "db.invalid", "tester", CANCEL="dump users>"
        )
        self.assertFalse(self.calls("pt-show-grants"))
        self.assertFalse((self.work / "users_raw.sql").exists())

    def test_user_port_and_explicit_scope(self):
        for all_users in ("no", "yes"):
            result = self.run_recipe(
                "mysql-dump-users",
                "db.invalid",
                "tester",
                "raw.sql",
                "clean.sql",
                "13308",
                ALL=all_users,
                stdin="y\n",
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("-P 13308", self.calls("mysql")[0])
            grants = self.calls("pt-show-grants")[0]
            self.assertIn("--port=13308", grants)
            self.assertEqual("--only" in grants, all_users == "no")

    def test_import_file_and_port_before_approval(self):
        sql = self.work / "test '한글'.sql"
        sql.write_text("SELECT 1;")
        for answer in ("n", "y"):
            result = self.run_recipe(
                "mysql-import-users",
                "db.invalid",
                "tester",
                str(sql),
                "13308",
                stdin=answer + "\n",
            )
            self.assertIn(sql.name, result.stdout + result.stderr)
            if answer == "n":
                self.assertFalse(self.calls("mysql"))
            else:
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertIn("--port=13308", self.calls("mysql")[0])
                self.assertFalse(self.calls("fzf"))

    def test_pt_osc_requires_confirmation_with_target(self):
        for answer in ("n", "y"):
            result = self.run_recipe(
                "pt-osc", "ADD COLUMN x INT", "true", stdin=answer + "\n", J_PICKER=""
            )
            self.assertIn("analytics.orders", result.stdout + result.stderr)
            self.assertEqual(bool(self.calls("pt-online-schema-change")), answer == "y")

    def test_dump_scope_before_settings(self):
        result = self.run_recipe("mysqlsh-dump")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("dump-tables analytics orders", self.calls("mysqlsh")[0])
        self.assertIn("Action>", self.calls("fzf")[-1])

    def test_cancel_dump_no_mysqlsh(self):
        self.run_recipe("mysqlsh-dump-ddl", CANCEL="dump tables>")
        self.assertFalse(self.calls("mysqlsh"))

    def mock_ddb(self):
        (self.work / "create").mkdir()
        (self.work / "create/test config.yaml").write_text("table_name: OrdersDEV")
        self.tool(
            "builder",
            r"""
case "$*" in
  *--table-index*) printf 'mock\tOrdersDEV\n';;
  *--targets*) printf 'DEV\tOrdersDEV\n';;
  *--rank-profiles*) printf 'mock\tMock AWS account\n';;
  *--show-table*) echo 'OrdersDEV';;
esac""",
        )
        self.tool(
            "aws",
            r"""
case "$*" in
  *list-tables*) echo OrdersDEV;;
  *describe-table*) echo '{"Table":{"ItemCount":1,"TableSizeBytes":3,"KeySchema":[{"KeyType":"HASH","AttributeName":"pk"}],"AttributeDefinitions":[{"AttributeName":"pk","AttributeType":"S"}]}}';;
  *query*) echo '{"Items":[]}';;
  *) echo '{}';;
esac""",
        )

    def assert_order(self, *labels):
        rest = self.log.read_text()
        for label in labels:
            self.assertIn(label, rest)
            rest = rest.split(label, 1)[1]

    def test_table_config_before_account_and_action(self):
        self.mock_ddb()
        result = self.run_recipe("ddb-create", stdin="DEV\n", ACTION="Execute")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assert_order(
            "config>",
            "--table-index",
            "--targets --env DEV",
            "--rank-profiles",
            "Action>",
            "--profiles DEV=mock --execute",
        )
        self.assertFalse(self.calls("aws"))

    def test_gsi_cancel_is_after_table_before_execute(self):
        self.mock_ddb()
        result = self.run_recipe(
            "ddb-add-gsi", stdin="ByKey\npk\n-\nALL\n", CANCEL="Action>"
        )
        self.assertNotEqual(result.returncode, 0)
        self.assert_order("source table>", "--show-table", "Action>")
        self.assertNotIn("--add-gsi-live", self.log.read_text())

    def test_gsi_dry_run_and_execute_are_distinct(self):
        self.mock_ddb()
        for action in ("Dry run", "Execute"):
            result = self.run_recipe(
                "ddb-add-gsi", stdin="ByKey\npk\n-\nALL\n", ACTION=action
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assert_order(
                "source table>",
                "--show-table",
                "Action>",
                "--add-gsi-live OrdersDEV mock",
            )
            self.assertEqual(
                "--execute" in self.calls("builder")[-1], action == "Execute"
            )

    def test_read_options_follow_target(self):
        self.mock_ddb()
        for recipe in ("ddb-describe", "ddb-list", "ddb-query"):
            result = self.run_recipe(
                recipe,
                stdin="a key\n",
                AWS_PROFILE="",
                OUTPUT="JSON" if recipe != "ddb-list" else "Names",
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assert_order(
                "--table-index",
                "계정>" if recipe == "ddb-list" else "source table>",
                "Output>",
            )
            if recipe == "ddb-query":
                self.assert_order(
                    "aws dynamodb describe-table", "Output>", "aws dynamodb query"
                )
                self.assertIn("a key", self.log.read_text())

    def test_esc_does_not_use_partial_search(self):
        self.mock_ddb()
        self.tool("fzf", "cat >/dev/null; echo Partial; exit 130")
        self.run_recipe("ddb-describe")
        self.assertNotIn("describe-table", self.log.read_text())

    def test_pt_picker_order(self):
        result = self.run_recipe(
            "pt-osc", "", stdin="ADD COLUMN x INT\n", ACTION="Dry run"
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assert_order(
            "pt-osc host>",
            "pt-osc schema>",
            "pt-osc table>",
            "Action>",
            "pt-online-schema-change",
        )
        self.assertIn("--dry-run", self.calls("pt-online-schema-change")[0])

    def test_purge_default_is_one_statement_and_reader_hides_executor(self):
        ops = self.work / "ops"
        (ops / "pii-runner").mkdir(parents=True)
        (ops / "example.sql").write_text("UPDATE t SET c=1 WHERE id=1;")
        helper = self.work / ".config/just/sqlstmt.py"
        helper.parent.mkdir(parents=True)
        helper.write_text("""import sys
if sys.argv[1]=='scan':
    print('blocked.sql\\t실행기\\t1\\t12-01')
    print('example.sql\\t문장\\t2\\t12-01')
elif sys.argv[1]=='list':
    print('1\\tUPDATE\\tt\\t1\\tUPDATE t')
    print('2\\tDELETE\\tt\\t2\\tDELETE t')
else: raise SystemExit(1)
""")
        self.tool(
            "fzf", r"""rows=$(cat); echo "$rows" >> "$LOG"; head -1 <<< "$rows" """
        )
        for env in ("none", "reader"):
            result = subprocess.run(
                [
                    "just",
                    "--justfile",
                    str(ROOT / "purge.just"),
                    "purge",
                    env,
                    "example.sql" if env == "none" else "",
                    "",
                    "list",
                ],
                check=False,
                env=self.env,
                capture_output=True,
                text=True,
                timeout=10,
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("선택한 SQL : 1 ", result.stdout)
            self.assertNotIn("blocked.sql", self.log.read_text())
            self.assertFalse(self.calls("security"))

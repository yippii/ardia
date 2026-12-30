import importlib.util
import pathlib
import tempfile
import unittest
from unittest import mock


SCRIPT = pathlib.Path(__file__).with_name("update-engine.py")
SPEC = importlib.util.spec_from_file_location("update_engine", SCRIPT)
update_engine = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(update_engine)


class UpdatedPinsTests(unittest.TestCase):
    def setUp(self):
        self.temporary_directory = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary_directory.cleanup)
        root = pathlib.Path(self.temporary_directory.name)
        self.tables = {
            "x64": root / "x64.tsv",
            "arm64": root / "arm64.tsv",
        }
        self.current = "a" * 40
        self.latest = "b" * 40
        self.previous = "c" * 40
        self.archive = "d" * 40

    def write_rows(self, cpu, rows):
        self.tables[cpu].write_text(
            "".join("\t".join(row) + "\n" for row in rows),
            encoding="utf-8",
        )

    def row(self, key, archive):
        return [key, f"engine-{archive[:12]}", "0" * 64, archive]

    def test_selects_nearest_candidate_published_for_both_architectures(self):
        self.write_rows(
            "x64",
            [self.row(self.latest, self.archive), self.row(self.previous, self.archive)],
        )
        self.write_rows("arm64", [self.row(self.previous, self.archive)])
        pins = {"engine": {"key": "z" * 40}}

        with mock.patch.dict(update_engine.TABLES, self.tables):
            selected = update_engine.updated_pins(
                pins, self.current, [self.current, self.latest, self.previous]
            )

        self.assertEqual(selected, self.previous)
        self.assertNotIn("key", pins["engine"])
        self.assertEqual(pins["engine"]["upstreamKey"], self.current)
        self.assertEqual(pins["engine"]["archiveKey"], self.archive)
        self.assertEqual(pins["engine"]["releaseTag"], f"engine-{self.archive[:12]}")

    def test_errors_when_no_candidate_has_rows_for_both_architectures(self):
        self.write_rows("x64", [self.row(self.latest, self.archive)])
        self.write_rows("arm64", [self.row(self.previous, self.archive)])

        with mock.patch.dict(update_engine.TABLES, self.tables):
            with self.assertRaisesRegex(update_engine.UpdateError, "previous five keys"):
                update_engine.updated_pins(
                    {"engine": {}}, self.current, [self.current, self.latest, self.previous]
                )

    def test_history_candidates_are_five_previous_distinct_keys_nearest_first(self):
        head = "1" * 40
        commits = [head, "2" * 40, "3" * 40, "4" * 40, "5" * 40, "6" * 40, "7" * 40]
        keys = {
            head: self.current,
            commits[1]: self.current,
            commits[2]: self.latest,
            commits[3]: self.previous,
            commits[4]: "e" * 40,
            commits[5]: "f" * 40,
            commits[6]: "g" * 40,
        }

        def run(args, **kwargs):
            command = args[3:] if args[0] == "git" else args[1:]
            if command == ["rev-parse", "HEAD"]:
                output = head
            elif command[0] == "rev-list":
                output = "\n".join(commits)
            elif command == ["rev-parse", "--is-shallow-repository"]:
                output = "false"
            elif command[-1] in keys:
                output = keys[command[-1]]
            elif "--paths" in command:
                output = "engine\n" + update_engine.ENGINE_KEY_EXCLUSION
            else:
                raise AssertionError(command)
            return mock.Mock(stdout=output + "\n")

        with mock.patch.object(update_engine.subprocess, "run", side_effect=run):
            candidates = update_engine.engine_key_candidates(self.current)

        self.assertEqual(
            candidates,
            [self.current, self.latest, self.previous, "e" * 40, "f" * 40, "g" * 40],
        )


if __name__ == "__main__":
    unittest.main()

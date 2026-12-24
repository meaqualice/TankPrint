#!/usr/bin/env python3
"""No Word/print calls: run word-smoke.sh with explicit fake executables."""
from pathlib import Path
import os
import signal
import subprocess
import tempfile
import time
import unittest

SCRIPT = Path(__file__).resolve().with_name("word-smoke.sh")
FAKE = """#!/usr/bin/python3
import os, sys, time
from pathlib import Path
root = Path(os.environ['MOCK_ROOT'])
state = Path(os.environ['MOCK_STATE'])
case = os.environ['MOCK_CASE']
args = sys.argv[1:]
with state.open('a') as f:
    f.write(repr(args) + '\\n')
if args == ['--real']:
    sys.exit(1 if case == 'real-failure' else 0)
if args[-1:] == ['--temporary-items']:
    print(root)
    sys.exit(0)
target = Path(args[-1])
assert target.parent.parent == root, target
assert target.parent.name == target.stem and target.name.startswith('TP-')
assert target.is_file()
if args[0] == '-':
    if case == 'open-error':
        sys.exit(3)
    if case == 'cancel':
        time.sleep(1.5)
    sys.exit(0)
if args[-2:-1] == ['--close-owned-copy']:
    sys.exit(9 if case == 'close-error' else 0)
if case == 'check-error':
    sys.exit(4)
print('free' if case == 'free' else 'busy')
"""


class WordSmoke(unittest.TestCase):
    @unittest.skipUnless(Path("/usr/bin/osascript").exists(), "pure AppleScript on macOS")
    def test_owned_addresses_do_not_target_other_names(self):
        # Evaluate only the pure address handlers, without any application terminology
        # or Apple events to Word. Real documents are not a test fixture.
        source = (SCRIPT.parent.parent / "Resources/Word.applescript").read_text()
        pure = source.split("-- END PURE SCRATCH ADDRESS", 1)[0]
        self.assertNotIn("tell application", pure)
        stem = "TP-550E8400-E29B-41D4-A716-446655440000"
        with tempfile.TemporaryDirectory() as d:
            script = Path(d) / "identity.applescript"
            script.write_text(pure + "\non run argv\nset x to my expectedJobFile(item 1 of argv, item 2 of argv)\nif x is missing value then return \"rejected\"\nreturn x\nend run\n")
            for name in [stem + ".docx", stem + ".pdf", "TP-personal.docx", stem + ".docx.pdf",
                         "../" + stem + ".pdf", stem.replace("E29B", "Z29B") + ".docx"]:
                result = subprocess.run(["/usr/bin/osascript", str(script), "/tmp/test-only", name],
                                        capture_output=True, check=True, text=True)
                expected = ("/tmp/test-only/" + stem + "/" + name
                            if name in (stem + ".docx", stem + ".pdf") else "rejected")
                self.assertEqual(result.stdout.strip(), expected)

    def run_case(self, case, expected, cancel=False, shared=False):
        with tempfile.TemporaryDirectory(prefix="tankprint-smoke-offline-") as d:
            base = Path(d).resolve()
            home, tmp = base / "home", base / "tmp"
            standard = home / "Library/Containers/com.microsoft.Word/Data/tmp/TemporaryItems"
            shared_temp = tmp / "TemporaryItems"
            for path in (standard, shared_temp, base / "untrusted"):
                path.mkdir(parents=True)
            root = base / "untrusted" if case == "bad-root" else (shared_temp if shared else standard)
            fake = base / "fake-executable"
            fake.write_text(FAKE)
            fake.chmod(0o700)
            fixture = base / "synthetic.docx"
            fixture.write_bytes(b"fixture-only")
            unrelated = root / "unrelated.docx"
            unrelated.write_bytes(b"never read or modified")
            mock_script = base / "mock-automation"
            state = base / "calls"
            env = dict(os.environ, MOCK_ROOT=str(root), MOCK_STATE=str(state), MOCK_CASE=case)
            # Mock paths are passed explicitly to the sourced entry. The production
            # branch selecting /usr/bin/osascript is not executed.
            command = ["/bin/bash", "-c", 'source "$1"; shift; run_word_smoke "$@"',
                       "offline", str(SCRIPT), str(fake), str(fixture), str(home),
                       str(tmp), str(fake), str(mock_script)]
            child = subprocess.Popen(command, env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
            if cancel:
                deadline = time.monotonic() + 8
                while time.monotonic() < deadline and child.poll() is None:
                    if state.exists() and "['-', " in state.read_text():
                        child.send_signal(signal.SIGTERM)
                        break
                    time.sleep(.02)
                else:
                    child.kill()
            output, error = child.communicate(timeout=20)
            self.assertEqual(child.returncode, expected, (case, output, error))
            calls = state.read_text()
            if case == "real-failure":
                self.assertEqual(calls.splitlines(), ["['--real']"])
            elif case == "bad-root":
                self.assertIn("--temporary-items", calls)
                self.assertNotIn("--close-owned-copy", calls)
                self.assertNotIn("['-', ", calls)
            else:
                self.assertIn("['-', ", calls)
                self.assertIn("--close-owned-copy", calls)
            self.assertEqual(unrelated.read_bytes(), b"never read or modified")
            self.assertEqual(list(root.iterdir()), [unrelated])

    def test_busy(self):
        self.run_case("busy", 0)

    def test_busy_shared_standard_tmp(self):
        self.run_case("busy", 0, shared=True)

    def test_free_is_not_a_pass(self):
        self.run_case("free", 1)

    def test_check_and_open_failures_cleanup(self):
        self.run_case("check-error", 4)
        self.run_case("open-error", 3)

    def test_cleanup_error_is_not_a_pass(self):
        self.run_case("close-error", 1)

    def test_external_runner_deadline(self):
        before = time.monotonic()
        child = subprocess.run(
            ["/bin/bash", "-c", 'source "$1"; smoke_bounded 1 /bin/sleep 15',
             "offline", str(SCRIPT)], stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=5
        )
        self.assertNotEqual(child.returncode, 0)
        self.assertLess(time.monotonic() - before, 5)

    def test_cancel_cleanup(self):
        self.run_case("cancel", 143, cancel=True)

    def test_reject_invalid_root(self):
        self.run_case("bad-root", 1)

    def test_first_converter_failure_stops(self):
        self.run_case("real-failure", 1)


if __name__ == "__main__":
    unittest.main()

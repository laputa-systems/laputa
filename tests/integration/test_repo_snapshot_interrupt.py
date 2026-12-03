import os
import pathlib
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import unittest


class FixtureInterruptTest(unittest.TestCase):
    @unittest.skipUnless(sys.platform == "linux", "requires Linux /proc process state")
    def test_cargo_interrupt_stops_descendant_and_preserves_signal(self) -> None:
        source = pathlib.Path(__file__).resolve().parent
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            integration = root / "tests/integration"
            integration.mkdir(parents=True)
            (root / "mirror").mkdir()
            for name in ("repo_snapshot_installed.py", "maintained_guest.py"):
                shutil.copy(source / name, integration / name)
            bin_dir = root / "bin"
            bin_dir.mkdir()
            cargo = bin_dir / "cargo"
            cargo.write_text(
                f"#!{sys.executable}\n"
                "import os, time\n"
                "pid = os.fork()\n"
                "if pid: open(os.environ['FIXTURE_CHILD_PID'], 'w').write(str(pid))\n"
                "while True: time.sleep(1)\n"
            )
            cargo.chmod(0o755)
            for sig in (signal.SIGINT, signal.SIGTERM):
                marker = root / f"child-{sig}"
                env = dict(os.environ, PATH=f"{bin_dir}:{os.environ['PATH']}", FIXTURE_CHILD_PID=str(marker))
                process = subprocess.Popen(
                    [sys.executable, str(integration / "repo_snapshot_installed.py")],
                    env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                )
                try:
                    deadline = time.monotonic() + 10
                    while not marker.exists() and time.monotonic() < deadline:
                        time.sleep(0.02)
                    self.assertTrue(marker.exists(), "fake cargo did not start its child")
                    child_pid = int(marker.read_text())
                    process.send_signal(sig)
                    _, stderr = process.communicate(timeout=10)
                    self.assertEqual(process.returncode, -sig, stderr.decode(errors="replace"))
                    self.assertIn(b"snapshot fixture interrupted; child processes stopped", stderr)
                    deadline = time.monotonic() + 5
                    while time.monotonic() < deadline:
                        stat = pathlib.Path(f"/proc/{child_pid}/stat")
                        if not stat.exists() or stat.read_text().split()[2] == "Z":
                            break
                        time.sleep(0.02)
                    else:
                        self.fail(f"cargo descendant {child_pid} remained alive")
                finally:
                    if process.poll() is None:
                        process.kill()
                        process.wait()


if __name__ == "__main__":
    unittest.main()

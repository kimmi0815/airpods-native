import json
import os
import select
import shutil
import signal
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
STREAM = ROOT / "scripts/stream-imu.sh"


def executable(path, source):
    path.write_text(source)
    path.chmod(0o755)


class StreamScriptTests(unittest.TestCase):
    def test_syntax_and_usage(self):
        for name in ("stream-imu.sh", "recover-imu-audio.sh", "record-imu.sh", "embed-recorder.sh"):
            subprocess.run(["sh", "-n", ROOT / "scripts" / name], check=True)
        for args in ([], ["missing", "0"], ["missing", "400", "100"], ["missing"] * 5):
            self.assertEqual(subprocess.run([STREAM, *args], capture_output=True, check=False).returncode, 64)

    def exercise(self, stop, *, fail_verify=False, delayed=False, missing_stop=False):
        with tempfile.TemporaryDirectory(dir=ROOT) as tmp:
            base = Path(tmp)
            scripts = base / "scripts"
            scripts.mkdir()
            for name in ("stream-imu.sh", "recover-imu-audio.sh", "verify-audio-recovery.py"):
                shutil.copy(ROOT / "scripts" / name, scripts)
            fakebin = base / "bin"
            fakebin.mkdir()
            executable(fakebin / "getconf", '#!/bin/sh\necho "$FIXTURE/"\n')
            executable(fakebin / "sleep", "#!/bin/sh\nexit 0\n")
            executable(fakebin / "system_profiler", '''#!/bin/sh
echo '{"SPBluetoothDataType":[{"device_connected":[{"fake":{"device_address":"fixture","device_productID":"0x2027"}}]}]}'
''')
            executable(scripts / "audio-route", '''#!/bin/sh
echo "$1" >> "$FIXTURE/events"
case "$1" in
    snapshot) echo '{"input":"a","output":"b","systemOutput":"c"}';;
    restore) test -f "$FIXTURE/stopped";;
esac
''')
            (scripts / "inventory.py").write_text('''import json, os
from pathlib import Path
base = Path(os.environ["FIXTURE"])
active = not (base / "stopped").exists() or (base / "restored").exists()
print(json.dumps({"audio":[{"coreaudio_device_input": 1}] if active else [], "firmware":["mock"] if active else []}))
''')
            executable(scripts / "run-probe.sh", '''#!/bin/sh
test "$3" = restore-audio && test -f "$FIXTURE/stopped" || exit 1
echo restore-audio >> "$FIXTURE/events"
[ "$FAIL_VERIFY" = 1 ] || touch "$FIXTURE/restored"
''')
            app = base / "PodProbe.app"
            binary = app / "Contents/MacOS/pod-probe"
            binary.parent.mkdir(parents=True)
            executable(binary, '''#!/usr/bin/env python3
import os, signal, sys, time
from pathlib import Path
base = Path(os.environ["FIXTURE"])
assert sys.argv[1:] == ["raw-imu-stream","--accel-hz=400","--gyro-hz=200","--reconnect"]
assert os.environ["PODS_ADDRESS"] == "fixture"
def stop(*_):
    time.sleep(0.05)
    assert (base / "airpods-native-recorder.lock").exists()
    (base / "stopped").touch()
    print(os.environ["PROBE_STATUS"], file=sys.stderr)
    sys.exit(int(os.environ["PROBE_EXIT"]))
signal.signal(signal.SIGTERM, stop)
signal.signal(signal.SIGINT, stop)
print('{"sensorTicks":9}', flush=True)
for line in sys.stdin:
    if line == "stop\\n": break
stop()
''')
            status = {"stopWrites": 2}
            if delayed:
                status.update(stage="stopped", connectedAfter=False, requestedServices=[11, 12],
                              channelError=0, startAttempts=2, stopAttempts=2,
                              accelSamples=4, gyroSamples=2)
            if missing_stop:
                status["stopWrites"] = 1
            env = dict(os.environ, PATH=f"{fakebin}:{os.environ['PATH']}", FIXTURE=tmp,
                       PROBE_STATUS=json.dumps(status), PROBE_EXIT="2" if delayed else "0",
                       FAIL_VERIFY=str(int(fail_verify)))
            args = [scripts / "stream-imu.sh", app, "400", "200", base / "status"]
            with subprocess.Popen(args, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                  stderr=subprocess.PIPE, env=env) as proc:
                try:
                    self.assertTrue(select.select([proc.stdout], [], [], 10)[0])
                    self.assertEqual(proc.stdout.readline(), b'{"sensorTicks":9}\n')
                    self.assertEqual(subprocess.run(args, env=env, capture_output=True, check=False).returncode, 75)
                    if stop == "line":
                        proc.stdin.write(b"stop\n")
                        proc.stdin.flush()
                    elif stop == "eof":
                        proc.stdin.close()
                    else:
                        proc.send_signal(stop)
                    self.assertEqual(proc.wait(timeout=15), int(fail_verify or missing_stop))
                    self.assertEqual(proc.stdout.read(), b"")
                finally:
                    proc.kill()
            self.assertEqual(json.loads((base / "status/raw.status").read_text()), status)
            events = (base / "events").read_text().splitlines()
            if not fail_verify:
                self.assertEqual(events, ["snapshot", "restore-audio", "restore", "snapshot", "snapshot"])
            self.assertFalse((base / "airpods-native-recorder.lock").exists())

    def test_stop_and_recover(self):
        for stop in ("eof", "line", signal.SIGTERM, signal.SIGINT):
            with self.subTest(stop=stop):
                self.exercise(stop)

    def test_unverified_recovery_is_failure(self):
        self.exercise("eof", fail_verify=True)

    def test_late_reconnection_needs_both_stops_and_verified_recovery(self):
        self.exercise("line", delayed=True)
        self.exercise("line", delayed=True, fail_verify=True)
        self.exercise("line", delayed=True, missing_stop=True)

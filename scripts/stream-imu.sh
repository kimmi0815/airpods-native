#!/bin/sh
# Usage: stream-imu.sh PodProbe.app [ACCEL_HZ [GYRO_HZ [STATUS_DIR]]]
set -eu
if [ "$#" -lt 1 ] || [ "$#" -gt 4 ]; then exit 64; fi
app=$1
accel=${2-400}
gyro=${3-200}
for rate in "$accel" "$gyro"; do
    case "$rate" in 50|200|250|400|800) ;; *) exit 64 ;; esac
done
probe="$app/Contents/MacOS/pod-probe"
[ -x "$probe" ] || { echo 'Expected a PodProbe.app with an executable pod-probe' >&2; exit 64; }
root=$(cd "$(dirname "$0")/.." && pwd)
. "$root/scripts/recover-imu-audio.sh"
umask 077
child=
stopping=0
request_stop() {
    stopping=1
    if [ -n "$child" ]; then kill -TERM "$child" 2>/dev/null || :; fi
}
trap request_stop TERM INT
lock="$(getconf DARWIN_USER_TEMP_DIR)airpods-native-recorder.lock"
if ! /usr/bin/shlock -p $$ -f "$lock"; then
    echo "An AirPods measurement is already running" >&2
    exit 75
fi
work=
cleanup() {
    result=$?
    if [ -n "$work" ]; then rm -rf "$work"; fi
    rm -f "$lock"
    if [ "$result" -ne 0 ]; then exit 1; fi
}
trap cleanup EXIT
work=$(mktemp -d)
dest=${4:-$work/status}
mkdir -p "$dest"
if [ -x "$root/scripts/audio-route" ]; then
    ln -s "$root/scripts/audio-route" "$work/audio-route"
else
    clang -fobjc-arc -framework Foundation -framework CoreAudio "$root/scripts/audio-route.m" -o "$work/audio-route"
fi
"$work/audio-route" snapshot > "$work/routes"
python3 "$root/scripts/inventory.py" > "$dest/before.json"
address=$(system_profiler SPBluetoothDataType -json | python3 -c '
import json,sys
peers=[v["device_address"] for h in json.load(sys.stdin)["SPBluetoothDataType"] for i in h.get("device_connected",[]) for v in i.values() if v.get("device_productID")=="0x2027"]
if len(peers)!=1:sys.exit("Expected one connected AirPods Pro 3")
print(peers[0])')
if [ "$stopping" -eq 1 ]; then
    echo '{"stage":"stoppedBeforeLaunch"}' > "$dest/raw.status"
    [ -n "${4:-}" ] || cat "$dest/raw.status" >&2
    exit 0
fi
# Save the caller's stdin before an asynchronous shell command can substitute /dev/null.
exec 3<&0
PODS_ADDRESS="$address" "$probe" raw-imu-stream "--accel-hz=$accel" "--gyro-hz=$gyro" --reconnect <&3 3<&- 2>"$dest/raw.status" &
child=$!
exec 3<&-
if [ "$stopping" -eq 1 ]; then request_stop; fi
# A trapped signal interrupts wait before the probe has finished its @finally block.
while :; do
    rc=0
    wait "$child" || rc=$?
    if [ "$rc" -le 128 ] || ! kill -0 "$child" 2>/dev/null; then break; fi
done
child=
trap '' INT TERM
if ! recover stream >&2; then
    rc=1
elif [ "$rc" -eq 2 ]; then
    # The probe can finish before the Classic audio profile returns. Only the
    # fully verified wrapper may resolve that specific exit code after both STOPs.
    if python3 - "$dest/raw.status" <<'PY'
import json, sys
with open(sys.argv[1]) as f:
    d = json.load(f)
clean = (d.get("stage") == "stopped" and d.get("connectedAfter") is False
         and d.get("requestedServices") == [11, 12] and d.get("channelError") == 0
         and d.get("startAttempts") == d.get("stopAttempts") == d.get("stopWrites") == 2
         and d.get("accelSamples", 0) > 0 and d.get("gyroSamples", 0) > 0)
sys.exit(0 if clean else 1)
PY
    then rc=0; fi
fi
if [ -z "${4:-}" ]; then cat "$dest/raw.status" "$dest/recovery-status.txt" >&2; fi
if [ "$rc" -ne 0 ]; then exit 1; fi

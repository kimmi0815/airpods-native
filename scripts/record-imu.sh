#!/bin/sh
# Usage: record-imu.sh APP NEW_DIR SECONDS HZ [both|accel|gyro] [gyro-Hz]
#        record-imu.sh APP NEW_DIR SECONDS multimodal|multimodal-ready [IMU-Hz] [gyro-Hz]
#        record-imu.sh APP NEW_DIR SECONDS uplink
set -eu
app=${1:?app path required}
dest=${2:?new output directory required}
seconds=${3:-15}
rate=${4:-200}
sensor=${5:-both}
gyro_rate=${6:-}
mixed_rate=200
[ "$#" -le 6 ] || exit 64
gate=
if [ "$rate" = multimodal-ready ]; then rate=multimodal; gate=--wait-for-motion; fi
if [ "$rate" = multimodal ] && [ "$sensor" != both ]; then
    mixed_rate=$sensor
    sensor=both
fi
case "$mixed_rate" in 50|200|250|400|800) ;; *) exit 64;; esac
if [ -n "$gyro_rate" ]; then
    case "$gyro_rate" in 50|200|250|400|800) ;; *) exit 64;; esac
    [ "$sensor" = both ] && [ "$rate" != uplink ] || exit 64
fi
case "$sensor" in both|accel|gyro) ;; *) exit 64;; esac
if [ "$sensor" != both ] && { [ "$rate" = uplink ] || [ "$rate" = multimodal ]; }; then exit 64; fi
case "$rate" in 50|200|250|400|800|uplink|multimodal) ;; *) exit 64;; esac
root=$(cd "$(dirname "$0")/.." && pwd)
umask 077
lock="$(getconf DARWIN_USER_TEMP_DIR)airpods-native-recorder.lock"
if ! /usr/bin/shlock -p $$ -f "$lock"; then
    echo "An AirPods measurement is already running" >&2
    exit 75
fi
trap 'rm -f "$lock"' EXIT
mkdir "$dest"
work=$(mktemp -d)
# The temporary route snapshot contains device UIDs; do not publish them.
trap 'rm -f "$work/routes" "$work/current-routes" "$work/audio-route"; rmdir "$work"; rm -f "$lock"' EXIT
clang -fobjc-arc -framework Foundation -framework CoreAudio "$root/scripts/audio-route.m" -o "$work/audio-route"
"$work/audio-route" snapshot > "$work/routes"
python3 "$root/scripts/inventory.py" > "$dest/before.json"
address=$(system_profiler SPBluetoothDataType -json | python3 -c '
import json,sys
peers=[v["device_address"] for h in json.load(sys.stdin)["SPBluetoothDataType"] for i in h.get("device_connected",[]) for v in i.values() if v.get("device_productID")=="0x2027"]
if len(peers)!=1:sys.exit("Expected one connected AirPods Pro 3")
print(peers[0])')
. "$root/scripts/recover-imu-audio.sh"
# LaunchServices waits for the bounded capture. Defer interactive stop to recovery.
trap '' INT
rc=0
if [ "$rate" = multimodal ]; then
    set -- multimodal "$seconds" "--${mixed_rate}hz" --reconnect
    if [ -n "$gyro_rate" ]; then set -- "$@" "--gyro-rate=$gyro_rate"; fi
    if [ -n "$gate" ]; then set -- "$@" "$gate"; fi
    "$root/scripts/run-probe.sh" "$app" "$dest/raw" "$@" || rc=1
elif [ "$rate" = uplink ]; then
    "$root/scripts/run-probe.sh" "$app" "$dest/raw" "$rate" "$seconds" --reconnect || rc=1
else
    set -- raw-imu "$seconds" "--${rate}hz" "--sensor=$sensor" --reconnect
    if [ -n "$gyro_rate" ]; then set -- "$@" "--gyro-rate=$gyro_rate"; fi
    "$root/scripts/run-probe.sh" "$app" "$dest/raw" "$@" || rc=1
fi
recover || rc=1
python3 - "$dest/raw.status" "$rate" "$sensor" <<'PY' || rc=1
import json,sys
d=json.load(open(sys.argv[1]))
if sys.argv[2]=="uplink":
    sys.exit(0 if d.get("accessUnits",0)>0 and d.get("stopWrites")==1 else 2)
mixed=sys.argv[2]=="multimodal"
if mixed:
    from pathlib import Path
    folder=Path(sys.argv[1]).parent
    with (folder/"motion.ndjson").open("w") as motion, (folder/"audio.ndjson").open("w") as audio:
        for line in (folder/"raw.out").open():
            rec=json.loads(line)
            if "report" in rec: motion.write(line)
            elif "frame" in rec: audio.write(line)
            else: raise ValueError("Unrecognized multimodal record")
keys={"both":["accelSamples","gyroSamples"],"accel":["accelSamples"],"gyro":["gyroSamples"]}[sys.argv[3]]
success=all(d.get(k,0)>0 for k in keys) and d.get("stopWrites")==len(keys)+mixed
sys.exit(0 if success and (not mixed or d.get("accessUnits",0)>0) else 2)
PY
if [ "$rate" = multimodal ] && [ -f "$dest/audio.ndjson" ] && [ -f "$dest/motion.ndjson" ]; then
    python3 "$root/scripts/arrival_overlap.py" "$dest" > "$dest/arrival-overlap.json" || rc=1
fi
exit "$rc"

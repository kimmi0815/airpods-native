#!/bin/sh
# Record each matching AirPods input and the side-labelled Core Motion stream without changing defaults.
set -eu
app=${1:?PodProbe.app path required}
dest=${2:?new output directory required}
seconds=${3:-12}
root=$(cd "$(dirname "$0")/.." && pwd)
umask 077
lock="$(getconf DARWIN_USER_TEMP_DIR)airpods-native-recorder.lock"
if ! /usr/bin/shlock -p $$ -f "$lock"; then echo 'AirPods measurement already running' >&2; exit 75; fi
trap 'rm -f "$lock"' EXIT
mkdir "$dest"
dest=$(cd "$dest" && pwd)
python3 "$root/scripts/inventory.py" > "$dest/before.json"
target=$(system_profiler SPBluetoothDataType -json | python3 -c '
import json,sys
devices=[name for host in json.load(sys.stdin)["SPBluetoothDataType"] for item in host.get("device_connected",[]) for name,v in item.items() if v.get("device_productID")=="0x2027"]
if len(devices)!=1: sys.exit("Expected one connected AirPods Pro 3")
print(devices[0])')
scratch=$(mktemp -d)
# LaunchServices can redirect into the local temporary area even if the chosen
# destination is on removable storage. Preserve partial tracks on capture errors.
PODS_TARGET_NAME="$target" "$root/scripts/run-probe.sh" "$app" "$dest/session" paired-tracks "$seconds" "$scratch/tracks" || :
if [ -d "$scratch/tracks" ]; then mv "$scratch/tracks" "$dest/tracks"; fi
rmdir "$scratch"
python3 "$root/scripts/inventory.py" > "$dest/after.json"
if [ ! -s "$dest/tracks/capture.json" ]; then cat "$dest/session.status" >&2; exit 2; fi
python3 "$root/scripts/paired-coverage.py" "$dest/tracks" > "$dest/coverage.json"

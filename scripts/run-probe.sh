#!/bin/sh
set -eu
umask 077
# Run the real .app so macOS can associate sensor consent with its Info.plist.
if [ "$#" -lt 3 ]; then
    echo "usage: run-probe.sh /absolute/path/PodProbe.app output-prefix MODE [ARG...]" >&2
    exit 64
fi
app=$1
prefix=$2
shift 2
work=$(mktemp -d)
trap 'rm -f "$work/out" "$work/status"; rmdir "$work"' EXIT
touch "$work/out" "$work/status"
case "$1" in
    paired-tracks)
        open -n -W -a "$app" --env "PODS_TARGET_NAME=${PODS_TARGET_NAME:?missing AirPods name}" --stdout "$work/out" --stderr "$work/status" --args "$@" || :;;
    aacp|classic|raw-imu|uplink|multimodal|restore-audio)
        if [ "$1" = restore-audio ] && [ -n "${PODS_ADDRESS:-}" ]; then
            address=$PODS_ADDRESS
        else
            address=$(system_profiler SPBluetoothDataType -json | python3 -c '
import json, sys
targets = [v["device_address"] for host in json.load(sys.stdin).get("SPBluetoothDataType", [])
           for item in host.get("device_connected", []) for v in item.values()
           if v.get("device_productID") == "0x2027"]
if len(targets) != 1:
    sys.exit("Expected exactly one connected AirPods Pro 3")
print(targets[0])')
        fi
        open -n -W -a "$app" --env "PODS_ADDRESS=$address" --stdout "$work/out" --stderr "$work/status" --args "$@";;
    *) open -n -W -a "$app" --stdout "$work/out" --stderr "$work/status" --args "$@";;
esac
cp "$work/out" "$prefix.out"
cp "$work/status" "$prefix.status"
if [ ! -s "$work/out" ] && [ ! -s "$work/status" ]; then
    echo "No result was produced. Check app launch and macOS Diagnostics." >&2
    exit 1
fi
# LaunchServices doesn't propagate the application's exit code. Inspect structured results.

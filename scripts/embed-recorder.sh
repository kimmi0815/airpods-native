#!/bin/sh
# Install the bounded paired-device recorder and its restoration tools in a lab bundle.
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
app=${1:?lab bundle required}
binary=${2:?compiled pod-probe required}
resources="$app/Contents/Resources/airpods-native/scripts"
mkdir -p "$resources" "$app/Contents/Helpers"
for file in record-imu.sh stream-imu.sh recover-imu-audio.sh record-paired.sh paired-coverage.py arrival_overlap.py run-probe.sh inventory.py verify-audio-recovery.py audio-route.m; do cp "$root/scripts/$file" "$resources/"; done
clang -fobjc-arc -framework Foundation -framework CoreAudio "$resources/audio-route.m" -o "$resources/audio-route"
chmod +x "$resources/stream-imu.sh" "$resources/audio-route"
"$root/scripts/bundle-probe.sh" "$binary" "$app/Contents/Helpers/PodProbe.app"

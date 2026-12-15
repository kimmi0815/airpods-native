#!/bin/sh
set -eu
# Pass an already-built probe as the first argument and a destination .app as the second.
binary=${1:?path to pod-probe}
app=${2:?destination .app}
root=$(cd "$(dirname "$0")/.." && pwd)
mkdir -p "$app/Contents/MacOS"
cp "$root/Resources/Info.plist" "$app/Contents/Info.plist"
cp "$binary" "$app/Contents/MacOS/pod-probe"
codesign --force --sign - --identifier local.podsensors.probe "$app"

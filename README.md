# airpods-native

[日本語ガイド](README.ja.md) · [Swift example](Examples/Reader) · [MIT license](LICENSE)

A Swift package and command-line tool for exploring AirPods motion on macOS. Read accelerometer and gyroscope reports, check delivery gaps, and export six-axis CSV using the device clock. Try the entire offline path with six synthetic reports.

**Experimental, independent project.** The package targets macOS 14+ with Swift tools 5.9+. Direct Bluetooth capture uses undocumented interfaces and has only been exercised with AirPods Pro 3 on macOS 27. Older systems, other models and firmware revisions may behave differently. This project has no affiliation with Apple.

## Try it without a headset

Install Xcode or its Command Line Tools. These commands need no device permissions.

```sh
git clone --branch v0.1.0 https://github.com/kimmi0815/airpods-native.git
cd airpods-native
swift run pod-probe pair-imu Examples/synthetic.ndjson
swift run pod-probe bracket-imu Examples/synthetic.ndjson --max-span-us=3750
```

The first command that runs the probe prints two exact matches at 10000 and 15000 µs. The second also finds a gyro reading at 13750 µs between accelerometer readings at 12500 and 15000 µs. It retains both original readings. CSV goes to stdout and the summary to stderr.

## Use from Swift

In Xcode, add `https://github.com/kimmi0815/airpods-native.git` as a package dependency and select **airpods-native**. In a SwiftPM manifest, use:

```swift
// Package dependencies
.package(url: "https://github.com/kimmi0815/airpods-native.git", exact: "0.1.0")
// Target dependencies
.product(name: "airpods-native", package: "airpods-native")
```

Run the [standalone client](Examples/Reader/Sources/Reader/main.swift) from the repository root to fetch the released package and process the sample:

```sh
swift run --package-path Examples/Reader Reader "$PWD/Examples/synthetic.ndjson"
```

| Module | Start here |
| --- | --- |
| PodSensors | `NativeIMURecording` validates NDJSON against 28-byte reports. `IMUPairer` requires exact device times. `IMUBracketer` handles offsets. `AirPodsCoreMotion` provides system motion. |
| AirPodsNative | `RawIMU` captures motion. `IMURateMonitor` measures delivery. `ConcurrentHeadsetCapture` supports opt-in audio experiments. |
| ClassicProbe | Low-level Objective-C research functions, also exposed through the separate PodSensorResearch product. |

Use a fresh pairer and rate monitor per connection. Raw XYZ values are signed counts. Device timestamps use microseconds, while host receipt times use seconds of uptime. Channels identify sensor types, not left and right ears. A requested rate can differ significantly from actual delivery. Zero exact pairs can occur even when both channels have data.

## Record motion

Use only your own paired headset. The wrapper scripts require Python 3 and the macOS developer tools. Connect exactly one AirPods Pro 3 pair. Build a local app bundle so macOS can show the permission prompts:

```sh
swift build -c release
app="$PWD/.build/PodProbe.app"
scripts/bundle-probe.sh .build/release/pod-probe "$app"
mkdir -p -m 700 Captures
scripts/run-probe.sh "$app" "$PWD/Captures/motion" coremotion 5
```

That last command requests system motion for five seconds. Check `Captures/motion.status` for a positive frame count. For your own app, provide motion and Bluetooth usage descriptions as appropriate. See [Info.plist](Resources/Info.plist).

**The following raw capture reconnects Bluetooth and interrupts audio.** Finish calls and pause playback first. Allow Bluetooth access when prompted. These motion commands do not request microphone recording.

```sh
scripts/record-imu.sh "$app" "$PWD/Captures/run1" 10 400 both 50
cat Captures/run1/recovery-status.txt
.build/release/pod-probe export-imu Captures/run1/raw.out > Captures/run1/imu.csv
```

Use a new directory for each run. This requests 400 Hz acceleration and 50 Hz rotation for ten seconds. Inspect `raw.status` for counts, stop writes and delivery timing. Wait for recovery to finish. A forced exit can leave audio disconnected. If verification fails, reconnect manually and check input and output in System Settings.

For continuous acquisition, run `scripts/stream-imu.sh "$app" 400 50 > Captures/live.ndjson`. Type `stop` and press Return to finish. The Swift capture methods run synchronously on the main thread. If you use them directly with reconnection enabled, your app must manage route restoration. The wrappers do this for you.

## Privacy and scope

- Keep captures, device inventories and diagnostics private. Share synthetic reproductions in issues. No personal recordings are included in this release.
- Audio experiments require separate microphone authorization, a usage description and consent from anyone recorded. Audio and high-rate motion may fail to stream together. The optional offline uplink decoder requires PyAV, NumPy and SciPy.
- No firmware modifications are required. Direct capture is intended for local research. This release does not recognize words or provide silent dictation.

## Development

```sh
swift test
python3 -m unittest discover -s Tests/Scripts -p 'test_stream_imu.py'
```

The public tests use synthetic data and simulated device responses. The Bluetooth session in [AirPointerMotion.m](Sources/ClassicProbe/AirPointerMotion.m) adapts [AirPointer](https://github.com/musubipapi/airpointer/blob/a73cc798e71a2e4c568f5a2ec8a351a58cd8e311/Sources/ClosedCaseMotion/CaseSustainedRenewal.m) by Andy Gao under its [MIT license](ThirdParty/AirPointer-LICENSE). Protocol references include [LibrePods](https://github.com/librepods-org/librepods) and [NTPods](https://github.com/arctumn/ntpods).

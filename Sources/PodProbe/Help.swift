let probeHelp = """
pod-probe • AirPods motion research for macOS

Offline commands (no Bluetooth or microphone access):
  pod-probe export-imu INPUT.ndjson
  pod-probe pair-imu INPUT.ndjson|- [--max-gap-us=N]
  pod-probe bracket-imu INPUT.ndjson|- --max-span-us=N

Try: swift run pod-probe pair-imu Examples/synthetic.ndjson

Device commands (see README for permissions and app bundling):
  pod-probe coremotion SECONDS
  scripts/record-imu.sh APP NEW_DIR SECONDS HZ [both|accel|gyro] [GYRO_HZ]
  scripts/stream-imu.sh APP [ACCEL_HZ [GYRO_HZ [STATUS_DIR]]]

Raw capture reconnects the headset and interrupts audio. Use your own paired
AirPods Pro 3. Keep recordings private. Type stop and press Return to end a stream.
"""

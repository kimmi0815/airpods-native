"""Snapshot AirPods Pro 3 registry and CoreAudio data without addresses or serial numbers."""
import json
import plistlib
import subprocess


def run(*args):
    return subprocess.check_output(args)


def snapshot():
    roots = plistlib.loads(run("ioreg", "-ar", "-c", "IOHIDDevice"))
    endpoints = []
    for device in roots:
        if device.get("VendorID") == 0x05AC and device.get("ProductID") == 0x2027:
            endpoints.append({**{key: device.get(key) for key in (
                "Transport", "PrimaryUsagePage", "PrimaryUsage", "LocationID",
                "Side", "AccessoryService", "HeartRateService", "Privileged", "ProtectedAccess",
                "HIDDeviceAccessEntitlement", "HIDServiceAccessEntitlement",
                "MaxInputReportSize", "ReportInterval")},
                "descriptor": device.get("ReportDescriptor", b"").hex()})

    bt = json.loads(run("system_profiler", "SPBluetoothDataType", "-json"))
    devices = {name: info for host in bt.get("SPBluetoothDataType", [])
               for item in host.get("device_connected", []) for name, info in item.items()
               if info.get("device_productID") == "0x2027"}
    audio = json.loads(run("system_profiler", "SPAudioDataType", "-json"))
    routes = [{k: v for k, v in d.items() if k.startswith("coreaudio_")}
              for host in audio.get("SPAudioDataType", []) for d in host.get("_items", [])
              if d.get("_name") in devices]
    return {"os": run("sw_vers", "-productVersion").decode().strip(),
            "firmware": [v.get("device_firmwareVersion") for v in devices.values()],
            "audio": routes, "hid": endpoints}


if __name__ == "__main__":
    print(json.dumps(snapshot(), indent=2))

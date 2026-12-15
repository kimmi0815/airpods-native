"""Verify the saved default Core Audio UIDs and the AirPods routes and rates visible before capture."""
import argparse
import json
from pathlib import Path


def restored(before, after, saved_routes, current_routes):
    route_keys = {"input", "output", "systemOutput"}
    if set(saved_routes) != route_keys or saved_routes != current_routes or not all(saved_routes.values()):
        return False
    for endpoint in before["audio"]:
        keys = [key for key in endpoint if key.startswith("coreaudio_default_") or
                key in ("coreaudio_device_input", "coreaudio_device_output", "coreaudio_device_srate")]
        if keys and not any(all(candidate.get(key) == endpoint[key] for key in keys) for candidate in after["audio"]):
            return False
    return True


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("before", "after", "saved_routes", "current_routes"):
        parser.add_argument(name, type=Path)
    args = parser.parse_args()
    raise SystemExit(0 if restored(*(json.loads(p.read_text()) for p in vars(args).values())) else 1)

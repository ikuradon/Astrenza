"""Prints the xcodebuild destination of an existing simulator of the model and iOS version CI tests on, for
`make test-app-ci-runtime`. CI takes the first available iPhone on its newest iOS 26 runtime
(.github/scripts/pick-simulator.sh), which is the model given here. Creates nothing: a device made on every run would
pile up, so with none available it fails and prints the command that makes one.

    python3 scripts/ci_simulator.py 'iPhone 17 Pro' 26.5"""
import json
import subprocess
import sys


def runtime_id(version):
    return "com.apple.CoreSimulator.SimRuntime.iOS-" + version.replace(".", "-")


def device_type_id(model):
    return "com.apple.CoreSimulator.SimDeviceType." + model.replace(" ", "-")


def pick(devices, model, version):
    """The udid of the first available device of `model` on iOS `version` in `simctl list -j devices`, or None."""
    for device in devices.get(runtime_id(version), []):
        if device.get("isAvailable") and device.get("deviceTypeIdentifier") == device_type_id(model):
            return device["udid"]
    return None


def main(arguments):
    if len(arguments) != 2:
        print("usage: ci_simulator.py <model> <iOS version>", file=sys.stderr)
        return 2
    model, version = arguments
    listing = subprocess.run(["xcrun", "simctl", "list", "-j", "devices", "available"],
                             capture_output=True, text=True, check=True).stdout
    udid = pick(json.loads(listing)["devices"], model, version)
    if udid is None:
        print(f"No available {model} simulator on iOS {version}. Create one once (it is reused), e.g.:\n"
              f"  xcrun simctl create '{model} (iOS {version})' {device_type_id(model)} {runtime_id(version)}\n"
              f"and install the iOS {version} runtime first if Xcode lacks it (Settings > Components).",
              file=sys.stderr)
        return 1
    print(f"platform=iOS Simulator,id={udid}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

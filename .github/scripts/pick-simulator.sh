#!/usr/bin/env bash
# Prints DESTINATION=<xcodebuild destination> for the first available iPhone simulator on an iOS
# $IOS_RUNTIME_MAJOR.x runtime (newest runtime first). Output is meant for $GITHUB_ENV.
set -euo pipefail

major="${IOS_RUNTIME_MAJOR:-26}"

xcrun simctl list -j devices available | python3 -c '
import json, sys

major = sys.argv[1]
data = json.load(sys.stdin)["devices"]
prefix = "com.apple.CoreSimulator.SimRuntime.iOS-" + major + "-"

def runtime_key(runtime):
    return [int(part) for part in runtime[len("com.apple.CoreSimulator.SimRuntime.iOS-"):].split("-")]

for runtime in sorted((r for r in data if r.startswith(prefix)), key=runtime_key, reverse=True):
    for device in data[runtime]:
        if device.get("isAvailable") and device["name"].startswith("iPhone"):
            print("DESTINATION=platform=iOS Simulator,id=" + device["udid"])
            print("Picked " + device["name"] + " on " + runtime, file=sys.stderr)
            sys.exit(0)

print("No available iPhone simulator with an iOS " + major + ".x runtime", file=sys.stderr)
sys.exit(1)
' "$major" || {
  echo "::error::No iPhone simulator with an iOS ${major}.x runtime is available."
  xcrun simctl list runtimes available
  xcrun simctl list devices available
  exit 1
}

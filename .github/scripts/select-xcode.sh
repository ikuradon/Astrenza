#!/usr/bin/env bash
# Selects the newest installed Xcode whose reported version matches $PREFERRED_XCODE (major version),
# falling back to the newest installed Xcode. Bundles are ranked by the version each one reports, so an
# unversioned Xcode.app can win over Xcode_x.y.app. Always prints the toolchain and simulator runtimes
# so failures are diagnosable.
set -euo pipefail

preferred="${PREFERRED_XCODE:-}"

# Prints "<version> <bundle path>" for every Xcode bundle under /Applications.
list_xcodes() {
  local app version
  for app in /Applications/Xcode*.app; do
    [[ -d "$app/Contents/Developer" && -f "$app/Contents/Info.plist" ]] || continue
    if ! version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist" 2>/dev/null)"; then
      continue
    fi
    # Skip bundles without a plain numeric version (e.g. unreadable or malformed plists).
    [[ "$version" =~ ^[0-9]+(\.[0-9]+)*$ ]] || continue
    echo "$version $app"
  done
  return 0
}

all="$(list_xcodes | sort -V)"
echo "Installed Xcode bundles:"
echo "${all:-<none>}"

candidate=""
if [[ -n "$preferred" && -n "$all" ]]; then
  candidate="$(echo "$all" | awk -v major="$preferred" '{ split($1, v, "."); if (v[1] == major) print }' | tail -n 1 | cut -d' ' -f2- || true)"
fi
if [[ -z "$candidate" ]]; then
  echo "::warning::No Xcode ${preferred} found; falling back to the newest installed Xcode."
  candidate="$(echo "$all" | tail -n 1 | cut -d' ' -f2- || true)"
fi

if [[ -n "$candidate" ]]; then
  echo "Selecting ${candidate}"
  sudo xcode-select -s "${candidate}/Contents/Developer"
else
  echo "::warning::No Xcode bundle found under /Applications; keeping the current selection."
fi

xcode-select -p
xcodebuild -version
xcrun swift --version
echo "Available simulator runtimes:"
xcrun simctl list runtimes available

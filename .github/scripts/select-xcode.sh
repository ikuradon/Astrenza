#!/usr/bin/env bash
# Selects the newest installed Xcode matching $PREFERRED_XCODE (major version), falling back to the
# newest installed Xcode. Always prints the toolchain and simulator runtimes so failures are diagnosable.
set -euo pipefail

preferred="${PREFERRED_XCODE:-}"
candidate=""
if [[ -n "$preferred" ]]; then
  candidate="$(ls -d /Applications/Xcode_"${preferred}"*.app 2>/dev/null | sort -V | tail -n 1 || true)"
fi
if [[ -z "$candidate" ]]; then
  echo "::warning::No Xcode ${preferred} found; falling back to the newest installed Xcode."
  candidate="$(ls -d /Applications/Xcode*.app 2>/dev/null | sort -V | tail -n 1 || true)"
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

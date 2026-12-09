"""A Release build of the app holds nothing of the debug timeline harness (decision 0002, M2b-6b).

The app links `DebugTimelineWorld` (the world loop, the fake relays and the throwaway-key test signer) for its debug
builds and references it only under `#if DEBUG`. This reads the built binary and fails when any of those modules left
a trace: a symbol `nm` lists, or a mangled module name in the binary's bytes (type metadata and reflection strings keep
them even in a stripped binary). Run with `make check-release-symbols`.
"""
import subprocess
import sys

# The debug-only modules, as Swift mangles a module name (its length, then the name).
MODULES = ["NostrTestSupport", "FakeRelay", "RelayWorld", "DebugTimelineWorld"]
MARKERS = [f"{len(name)}{name}".encode() for name in MODULES]


def byte_findings(data):
    """The mangled module names found in the binary's bytes."""
    return sorted({marker.decode() for marker in MARKERS if marker in data})


def symbol_findings(symbols):
    """Symbols (one per line of `nm` output) that name a debug-only module."""
    markers = [marker.decode() for marker in MARKERS]
    return sorted({line.strip() for line in symbols.splitlines() if any(marker in line for marker in markers)})


def main(argv):
    if len(argv) != 2:
        print("usage: check_release_symbols.py <app binary>", file=sys.stderr)
        return 2
    path = argv[1]
    with open(path, "rb") as handle:
        data = handle.read()
    symbols = subprocess.run(["nm", "-a", path], capture_output=True, text=True, check=False).stdout
    found = byte_findings(data) + symbol_findings(symbols)[:20]
    if found:
        print(f"{path}: debug-only modules in a Release build:", file=sys.stderr)
        for item in found:
            print(f"  {item}", file=sys.stderr)
        return 1
    print(f"{path}: no symbol of {', '.join(MODULES)}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))

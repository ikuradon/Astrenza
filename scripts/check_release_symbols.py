"""A Release build of the app holds nothing of the debug timeline harness (decision 0002, M2b-6b).

The harness (`DebugTimelineWorld`: the world loop, the fake relays and the throwaway-key test signer) is linked into
the unit test bundle only, never into the app. This reads a built app bundle and fails when any of those modules left a
trace in it:

- a name in any file's bytes, bare or mangled (force-load symbols, debug-map rows, type metadata and reflection strings
  carry the bare module name, so a bare search covers the mangled forms too);
- a symbol `nm -a` lists or a library `otool -L` lists, in every Mach-O file of the bundle;
- an object file of one of them in the app's link inputs (every `*.LinkFileList` under the app target's build
  directory).

It fails closed: a missing bundle or executable, a main executable that is not Mach-O, a Mach-O file whose `nm` or
`otool` fails or whose symbol table is empty, and a build directory without a non-empty link file list are errors,
never a pass. Run with `make check-release-symbols`.
"""
import os
import plistlib
import subprocess
import sys

# The debug-only modules.
MODULES = ["NostrTestSupport", "FakeRelay", "RelayWorld", "DebugTimelineWorld"]
NAMES = [name.encode() for name in MODULES]

# Mach-O and universal (fat) binary magic numbers, as the first four bytes of a file.
MACHO_MAGICS = {
    bytes.fromhex(magic)
    for magic in ["feedface", "feedfacf", "cefaedfe", "cffaedfe", "cafebabe", "bebafeca", "cafebabf", "bfbafeca"]
}


class CheckError(Exception):
    """The artifact could not be inspected, which fails the check."""


def byte_findings(data):
    """The debug-only module names found in a file's bytes."""
    return sorted({name.decode() for name in NAMES if name in data})


def line_findings(text):
    """Lines of tool output (`nm`, `otool -L`, a link file list) that name a debug-only module."""
    return sorted({line.strip() for line in text.splitlines() if any(name in line for name in MODULES)})


def is_macho(path):
    with open(path, "rb") as handle:
        return handle.read(4) in MACHO_MAGICS


def run_tool(arguments):
    """The tool's standard output; a failure or a missing tool is a `CheckError`."""
    try:
        result = subprocess.run(arguments, capture_output=True, text=True, check=False)
    except OSError as error:
        raise CheckError(f"{arguments[0]}: {error}") from error
    if result.returncode != 0:
        raise CheckError(f"{' '.join(arguments)} exited {result.returncode}: {result.stderr.strip()}")
    return result.stdout


def main_executable(bundle):
    """The bundle's main executable, from its Info.plist."""
    info = os.path.join(bundle, "Info.plist")
    try:
        with open(info, "rb") as handle:
            name = plistlib.load(handle)["CFBundleExecutable"]
    except (OSError, plistlib.InvalidFileException, KeyError, ValueError) as error:
        raise CheckError(f"{info}: no CFBundleExecutable ({error})") from error
    return os.path.join(bundle, name)


def bundle_files(bundle):
    files = []
    for directory, _, names in os.walk(bundle):
        for name in names:
            path = os.path.join(directory, name)
            if os.path.isfile(path) and not os.path.islink(path):
                files.append(path)
    return sorted(files)


def inspect_bundle(bundle):
    """(findings, number of Mach-O files) for an app bundle; raises `CheckError` when it cannot be inspected."""
    if not os.path.isdir(bundle):
        raise CheckError(f"{bundle}: no app bundle")
    executable = main_executable(bundle)
    if not os.path.isfile(executable):
        raise CheckError(f"{executable}: no main executable")
    if not is_macho(executable):
        raise CheckError(f"{executable}: not a Mach-O file")
    findings = []
    machos = 0
    for path in bundle_files(bundle):
        relative = os.path.relpath(path, bundle)
        with open(path, "rb") as handle:
            data = handle.read()
        findings += [f"{relative}: bytes: {name}" for name in byte_findings(data)]
        if data[:4] not in MACHO_MAGICS:
            continue
        machos += 1
        symbols = run_tool(["nm", "-arch", "all", "-a", path])
        if not symbols.strip():
            raise CheckError(f"{path}: empty symbol table")
        findings += [f"{relative}: nm: {line}" for line in line_findings(symbols)]
        libraries = run_tool(["otool", "-arch", "all", "-L", path])
        findings += [f"{relative}: otool -L: {line}" for line in line_findings(libraries)]
    return findings, machos


def inspect_link_inputs(build_directory):
    """(findings, number of link file lists) for the app target's build directory."""
    if not os.path.isdir(build_directory):
        raise CheckError(f"{build_directory}: no build directory")
    lists = [path for path in bundle_files(build_directory) if path.endswith(".LinkFileList")]
    if not lists:
        raise CheckError(f"{build_directory}: no link file list")
    findings = []
    for path in lists:
        with open(path, encoding="utf-8", errors="replace") as handle:
            text = handle.read()
        if not text.strip():
            raise CheckError(f"{path}: empty link file list")
        relative = os.path.relpath(path, build_directory)
        findings += [f"{relative}: {line}" for line in line_findings(text)]
    return findings, len(lists)


def main(argv):
    if len(argv) != 3:
        print("usage: check_release_symbols.py <app bundle> <app target build directory>", file=sys.stderr)
        return 2
    bundle, build_directory = argv[1], argv[2]
    try:
        findings, machos = inspect_bundle(bundle)
        link_findings, lists = inspect_link_inputs(build_directory)
    except CheckError as error:
        print(f"check_release_symbols: {error}", file=sys.stderr)
        return 2
    findings += link_findings
    if findings:
        print(f"{bundle}: debug-only modules in a Release build ({len(findings)} findings):", file=sys.stderr)
        for item in findings[:40]:
            print(f"  {item}", file=sys.stderr)
        return 1
    print(f"{bundle}: no trace of {', '.join(MODULES)} in {machos} Mach-O file(s) or {lists} link file list(s)")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))

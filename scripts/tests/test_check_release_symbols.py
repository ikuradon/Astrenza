"""The Release symbol check finds every trace of a debug-only module and fails closed (run with `make test-scripts`)."""
import contextlib
import io
import os
import plistlib
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))

import check_release_symbols as check  # noqa: E402

MACHO = bytes.fromhex("cffaedfe") + b"\x0c\x00\x00\x01 synthetic image"
CLEAN_NM = "0000000100000000 T _main\n0000000100001000 S _$s8NostrKit5EventVMn\n"
CLEAN_OTOOL = "Astrenza:\n\t/usr/lib/libSystem.B.dylib (compatibility version 1.0.0)\n"


class FakeTools:
    """Stands in for `nm` and `otool`: per-file outputs, statuses and missing tools."""

    def __init__(self, nm=CLEAN_NM, otool=CLEAN_OTOOL, nm_status=0, otool_status=0, missing=None):
        self.outputs = {"nm": (nm, nm_status), "otool": (otool, otool_status)}
        self.missing = missing
        self.calls = []

    def run(self, arguments, **_):
        tool = arguments[0]
        self.calls.append((tool, arguments[-1]))
        if tool == self.missing:
            raise FileNotFoundError(tool)
        output, status = self.outputs[tool]
        if callable(output):
            output = output(arguments[-1])
        return subprocess.CompletedProcess(arguments, status, stdout=output, stderr="" if status == 0 else "bad file")


class Artifact:
    """A synthetic app bundle and the app target's build directory with one link file list."""

    def __init__(self, directory):
        self.bundle = os.path.join(directory, "Astrenza.app")
        self.build = os.path.join(directory, "Astrenza.build")
        os.makedirs(self.bundle)
        os.makedirs(os.path.join(self.build, "Objects-normal", "arm64"))
        with open(os.path.join(self.bundle, "Info.plist"), "wb") as handle:
            plistlib.dump({"CFBundleExecutable": "Astrenza"}, handle)
        self.write("Astrenza", MACHO)
        self.write("Assets.car", b"\x00asset bytes")
        self.link_list = os.path.join(self.build, "Objects-normal", "arm64", "Astrenza.LinkFileList")
        self.write_link_list("/build/Astrenza.o\n/build/NostrKit.o\n/build/HomeTimeline.o\n")

    def write(self, relative, data):
        path = os.path.join(self.bundle, relative)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "wb") as handle:
            handle.write(data)
        return path

    def write_link_list(self, text):
        with open(self.link_list, "w", encoding="utf-8") as handle:
            handle.write(text)

    def check(self, tools=None):
        """(exit status, stderr) of the checker on this artifact."""
        tools = tools or FakeTools()
        error = io.StringIO()
        with mock.patch.object(check.subprocess, "run", tools.run), contextlib.redirect_stderr(error):
            with contextlib.redirect_stdout(io.StringIO()):
                status = check.main(["check", self.bundle, self.build])
        return status, error.getvalue()


class FindingTests(unittest.TestCase):
    def test_each_debug_module_is_found_in_the_bytes_bare_or_mangled(self):
        for name in check.MODULES:
            self.assertEqual(check.byte_findings(b"\x00junk " + name.encode() + b"\x00"), [name], name)
            mangled = b"\x00junk$s" + f"{len(name)}{name}".encode() + b"6Signer\x00"
            self.assertEqual(check.byte_findings(mangled), [name], name)

    def test_other_modules_are_not_findings(self):
        data = b"$s9RelayPool13FakeTransport $s8NostrKit5EventV $s9SyncCore5Relay world"
        self.assertEqual(check.byte_findings(data), [])

    def test_a_bare_force_load_symbol_is_found(self):
        symbols = (
            "0000 S __swift_FORCE_LOAD_$_swiftFoundation_$_NostrTestSupport\n"
            "0000 S __swift_FORCE_LOAD_$_swiftFoundation_$_NostrKit\n"
        )
        self.assertEqual(
            check.line_findings(symbols), ["0000 S __swift_FORCE_LOAD_$_swiftFoundation_$_NostrTestSupport"])

    def test_a_debug_map_row_is_found(self):
        symbols = "0000 - 00 0000    OSO /build/Objects-normal/arm64/FakeRelay.o\n"
        self.assertEqual(len(check.line_findings(symbols)), 1)


class ArtifactTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.artifact = Artifact(directory.name)

    def test_a_clean_artifact_passes_and_every_macho_is_inspected(self):
        self.artifact.write("Frameworks/Helper.framework/Helper", MACHO)
        tools = FakeTools()
        self.assertEqual(self.artifact.check(tools), (0, ""))
        inspected = sorted({os.path.basename(path) for _, path in tools.calls})
        self.assertEqual(inspected, ["Astrenza", "Helper"])

    def test_the_planted_signer_leak_fails(self):
        # The positive control: the test signer compiled into the app leaves its type metadata.
        tools = FakeTools(nm=CLEAN_NM + "0000 S _$s16NostrTestSupport0B6SignerVMn\n")
        status, error = self.artifact.check(tools)
        self.assertEqual(status, 1)
        self.assertIn("NostrTestSupport0B6SignerVMn", error)

    def test_a_bare_force_load_symbol_fails(self):
        tools = FakeTools(nm=CLEAN_NM + "0000 S __swift_FORCE_LOAD_$_swiftXPC_$_RelayWorld\n")
        self.assertEqual(self.artifact.check(tools)[0], 1)

    def test_a_linked_library_name_fails(self):
        tools = FakeTools(otool=CLEAN_OTOOL + "\t@rpath/DebugTimelineWorld.framework/DebugTimelineWorld (1.0.0)\n")
        status, error = self.artifact.check(tools)
        self.assertEqual(status, 1)
        self.assertIn("otool -L", error)

    def test_a_leak_in_a_nested_macho_fails(self):
        helper = self.artifact.write("Frameworks/Helper.framework/Helper", MACHO)
        tools = FakeTools(nm=lambda path: CLEAN_NM + ("0000 T _FakeRelay_start\n" if path == helper else ""))
        status, error = self.artifact.check(tools)
        self.assertEqual(status, 1)
        self.assertIn("Frameworks/Helper.framework/Helper: nm", error)

    def test_a_name_in_any_file_of_the_bundle_fails(self):
        self.artifact.write("Resources/notes.json", b'{"module": "FakeRelay"}')
        self.assertEqual(self.artifact.check()[0], 1)

    def test_an_object_file_in_the_link_inputs_fails(self):
        self.artifact.write_link_list("/build/Astrenza.o\n/build/DebugTimelineWorld.build/DebugTimelineWorld.o\n")
        status, error = self.artifact.check()
        self.assertEqual(status, 1)
        self.assertIn("DebugTimelineWorld.o", error)

    def test_an_absent_bundle_fails_closed(self):
        status = check.main(["check", self.artifact.bundle + "-missing", self.artifact.build])
        self.assertEqual(status, 2)

    def test_an_absent_executable_fails_closed(self):
        os.remove(os.path.join(self.artifact.bundle, "Astrenza"))
        self.assertEqual(self.artifact.check()[0], 2)

    def test_a_bundle_without_an_executable_name_fails_closed(self):
        with open(os.path.join(self.artifact.bundle, "Info.plist"), "wb") as handle:
            plistlib.dump({"CFBundleName": "Astrenza"}, handle)
        self.assertEqual(self.artifact.check()[0], 2)

    def test_an_executable_that_is_not_macho_fails_closed(self):
        self.artifact.write("Astrenza", b"plain text where the app should be\n")
        status, error = self.artifact.check()
        self.assertEqual(status, 2)
        self.assertIn("not a Mach-O file", error)

    def test_a_failing_nm_fails_closed(self):
        self.assertEqual(self.artifact.check(FakeTools(nm_status=1))[0], 2)

    def test_a_failing_otool_fails_closed(self):
        self.assertEqual(self.artifact.check(FakeTools(otool_status=1))[0], 2)

    def test_a_missing_tool_fails_closed(self):
        self.assertEqual(self.artifact.check(FakeTools(missing="nm"))[0], 2)

    def test_an_empty_symbol_table_fails_closed(self):
        status, error = self.artifact.check(FakeTools(nm="\n"))
        self.assertEqual(status, 2)
        self.assertIn("empty symbol table", error)

    def test_missing_link_inputs_fail_closed(self):
        os.remove(self.artifact.link_list)
        self.assertEqual(self.artifact.check()[0], 2)

    def test_an_empty_link_file_list_fails_closed(self):
        self.artifact.write_link_list("")
        self.assertEqual(self.artifact.check()[0], 2)

    def test_a_missing_build_directory_fails_closed(self):
        status = check.main(["check", self.artifact.bundle, self.artifact.build + "-missing"])
        self.assertEqual(status, 2)

    def test_the_usage_needs_both_paths(self):
        with contextlib.redirect_stderr(io.StringIO()):
            self.assertEqual(check.main(["check", self.artifact.bundle]), 2)


class MakeTargetTests(unittest.TestCase):
    ROOT = os.path.join(os.path.dirname(__file__), os.pardir, os.pardir)

    def dry_run(self, destination):
        return subprocess.run(
            ["make", "-n", "-C", self.ROOT, "check-release-symbols", f"DESTINATION={destination}"],
            capture_output=True, text=True, check=True).stdout.splitlines()

    def test_the_target_removes_the_artifact_builds_release_and_checks_bundle_and_link_inputs(self):
        for destination, platform in [
            ("platform=iOS Simulator,name=iPhone 17", "iphonesimulator"),
            ("generic/platform=iOS", "iphoneos"),
        ]:
            app = f"DerivedData/Build/Products/Release-{platform}/Astrenza.app"
            build = f"DerivedData/Build/Intermediates.noindex/Astrenza.build/Release-{platform}/Astrenza.build"
            lines = [line for line in self.dry_run(destination) if not line.startswith("make")]
            self.assertEqual(lines[0], f"rm -rf '{app}' '{build}'", destination)
            self.assertIn("CODE_SIGNING_ALLOWED=NO -configuration Release build", lines[1], destination)
            self.assertEqual(lines[2], f"python3 scripts/check_release_symbols.py '{app}' '{build}'", destination)


if __name__ == "__main__":
    unittest.main()

"""The Release symbol check finds every debug-only module and nothing else (run with `make test-scripts`)."""
import os
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))

import check_release_symbols as check  # noqa: E402


class ReleaseSymbolTests(unittest.TestCase):
    def test_each_debug_module_is_found_in_the_bytes(self):
        for name in check.MODULES:
            data = b"\x00junk$s" + f"{len(name)}{name}".encode() + b"6Signer\x00"
            self.assertEqual(check.byte_findings(data), [f"{len(name)}{name}"], name)

    def test_other_modules_are_not_findings(self):
        data = b"$s9RelayPool13FakeTransport $s8NostrKit5EventV $s15FakeRelayConfig RelayWorldly"
        self.assertEqual(check.byte_findings(data), [])

    def test_symbols_naming_a_debug_module_are_found(self):
        symbols = "0000 T _$s16NostrTestSupport10TestSignerV4signyAA\n0000 T _$s8NostrKit5EventV\n"
        self.assertEqual(len(check.symbol_findings(symbols)), 1)

    def test_main_fails_on_a_binary_with_a_marker(self):
        with tempfile.TemporaryDirectory() as directory:
            clean = os.path.join(directory, "clean")
            leaked = os.path.join(directory, "leaked")
            with open(clean, "wb") as handle:
                handle.write(b"\x00\x01plain bytes")
            with open(leaked, "wb") as handle:
                handle.write(b"\x00\x0110RelayWorld5World")
            self.assertEqual(check.main(["check", clean]), 0)
            self.assertEqual(check.main(["check", leaked]), 1)


if __name__ == "__main__":
    unittest.main()

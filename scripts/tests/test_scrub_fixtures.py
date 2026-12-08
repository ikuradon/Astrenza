"""The R12 scrub check (decision 0002): the repository's test data passes, the committed sample of non-synthetic data
is rejected for each kind of finding (run with `make test-scripts`, which CI runs)."""
import importlib.util
import json
import os
import shutil
import tempfile
import unittest

SCRIPT = os.path.join(os.path.dirname(__file__), os.pardir, "scrub_fixtures.py")
spec = importlib.util.spec_from_file_location("scrub_fixtures", SCRIPT)
scrub = importlib.util.module_from_spec(spec)
spec.loader.exec_module(scrub)

SAMPLE = os.path.join(os.path.dirname(__file__), "fixtures", "scrub", "not-synthetic.json")


class ScrubFixturesTests(unittest.TestCase):
    def test_repository_test_data_is_synthetic(self):
        roots = [os.path.join(scrub.ROOT, root) for root in scrub.DEFAULT_ROOTS]
        self.assertEqual(scrub.scan(roots), [])

    def test_sample_is_rejected_for_every_kind_of_finding(self):
        messages = [message for _, message in scrub.scan([SAMPLE])]
        for expected in ["has a pubkey that is not a test signer key", "has an id that is not the hash of its fields",
                         "is not synthetic or a listed spec vector", "names data that is not synthetic",
                         "relay host relay.not-an-example.invalid"]:
            self.assertTrue(any(expected in message for message in messages), expected)
        self.assertEqual(scrub.main([SAMPLE]), 1)

    def test_sample_values_the_first_check_missed_are_rejected(self):
        with open(SAMPLE, encoding="utf-8") as handle:
            sample = json.load(handle)
        messages = [message for _, message in scrub.scan([SAMPLE])]
        # An event by a specification key, even with a correct id: the exemption covers the bare key only.
        spec_authored = [event for event in sample["events"] if event["pubkey"] in scrub.SPEC_HEX]
        self.assertEqual(len(spec_authored), 1)
        self.assertIn(spec_authored[0]["id"], scrub.own_ids(spec_authored[0]))
        self.assertIn("event %s… has a pubkey that is not a test signer key" % spec_authored[0]["id"][:12], messages)
        hidden = sample["hidden"]
        expected = [
            hidden["after a newline escape"].split("\n")[1][:16] + "… names data that is not synthetic",
            "hex value %s… is not synthetic" % hidden["after a form feed escape"][1:13],
            hidden["uppercase entity"][:16] + "… names data that is not synthetic",
            "relay host relay-upper.not-an-example.invalid",
            "relay host relay-slashes.not-an-example.invalid",
        ]
        for text in expected:
            self.assertTrue(any(message.startswith(text) for message in messages), text)

    def test_every_encoding_is_caught_in_raw_text_too(self):
        # Values come from the excluded sample, and URLs are put together here, so this file holds none itself.
        with open(SAMPLE, encoding="utf-8") as handle:
            hidden = json.load(handle)["hidden"]
        npub = hidden["after a newline escape"].split("\n")[1]
        hex_value = hidden["after a form feed escape"][1:]
        host = "relay.not-an-example.invalid"
        cases = {
            'let a = "x\\n%s"' % npub: "names data",
            'let a = "\\f%s"' % hex_value: "hex value " + hex_value[:12],
            'let a = "%s"' % npub.upper(): "names data",
            'let a = "%s"' % ("WSS" + "://" + host.upper()): "relay host " + host,
            'let a = "%s"' % ("wss:" + "\\/" * 2 + host): "relay host " + host,
        }
        with tempfile.TemporaryDirectory() as directory:
            path = os.path.join(directory, "Sample.swift")
            for source, expected in cases.items():
                with open(path, "w", encoding="utf-8") as handle:
                    handle.write(source + "\n")
                messages = [message for _, message in scrub.scan([path])]
                self.assertTrue(any(expected in message for message in messages), source)

    def test_json_lines_are_parsed_per_line(self):
        alice = scrub.test_public_key("alice")
        event = {"pubkey": alice, "created_at": 1, "kind": 1, "tags": [], "content": "line"}
        event["id"] = sorted(scrub.own_ids(event))[0]
        event["sig"] = "5e" * 64
        foreign = dict(event, pubkey="9a" * 31 + "bc")
        with tempfile.TemporaryDirectory() as directory:
            for name in ["trace.jsonl", "trace.ndjson"]:
                path = os.path.join(directory, name)
                with open(path, "w", encoding="utf-8") as handle:
                    handle.write(json.dumps({"label": "alice"}) + "\n\n" + json.dumps(["EVENT", "s", event]) + "\n")
                self.assertEqual(scrub.scan([path]), [], name)
                with open(path, "a", encoding="utf-8") as handle:
                    handle.write(json.dumps(["EVENT", "s", foreign]) + "\n{not json\n")
                messages = [message for _, message in scrub.scan([path])]
                self.assertIn("does not parse as JSON on line 5", messages)
                self.assertTrue(any("not a test signer key" in message for message in messages), name)

    def test_every_file_is_scanned(self):
        with tempfile.TemporaryDirectory() as directory:
            with open(os.path.join(directory, "relays.yaml"), "w", encoding="utf-8") as handle:
                handle.write("relay: wss:" + "//relay.not-an-example.invalid\n")
            with open(os.path.join(directory, "capture.bin"), "wb") as handle:
                handle.write(bytes([0xFF, 0xFE, 0x00, 0x80]))
            with open(os.path.join(directory, "broken.json"), "w", encoding="utf-8") as handle:
                handle.write("{")
            os.mkdir(os.path.join(directory, "__pycache__"))
            with open(os.path.join(directory, "__pycache__", "x.pyc"), "wb") as handle:
                handle.write(bytes([0xFF]))
            findings = {(os.path.basename(path), message) for path, message in scrub.scan([directory])}
        self.assertEqual(findings, {
            ("relays.yaml", "relay host relay.not-an-example.invalid is not an example domain or a bootstrap relay"),
            ("capture.bin", "is not UTF-8 text, so the scrub check cannot read it"),
            ("broken.json", "does not parse as JSON"),
        })

    def test_only_the_reject_sample_is_excluded(self):
        directory = os.path.dirname(SAMPLE)
        self.assertEqual(list(scrub.files_under([directory])), [])
        with tempfile.NamedTemporaryFile(dir=directory, suffix=".json") as sibling:
            self.assertEqual(list(scrub.files_under([directory])), [sibling.name])

    def test_key_derivation_matches_the_test_signer_and_bip340(self):
        # BIP-340 vector 0: secret key 3.
        self.assertEqual(scrub.x_only_public_key(3),
                         "f9308a019258c31049344f85f89d5229b531c845836f99b08601f113bce036f9")
        # The "alice" key of the nostr-tools fixtures, derived there with the same rule.
        self.assertEqual(scrub.test_public_key("alice"),
                         "df249397bcae040b78705eff6cf9c7c748b3d9d89405dd03b6326dba60098500")

    def test_synthetic_event_passes_and_a_changed_field_fails(self):
        alice = scrub.test_public_key("alice")
        event = {"pubkey": alice, "created_at": 1, "kind": 1, "tags": [["t", "x\n\u0001"]], "content": "hi \"q\""}
        event["id"] = sorted(scrub.own_ids(event))[0]
        event["sig"] = "5e" * 64
        with tempfile.TemporaryDirectory() as directory:
            path = os.path.join(directory, "events.json")
            with open(path, "w", encoding="utf-8") as handle:
                json.dump({"label": "alice", "events": [event], "relay": "wss://relay.example.com"}, handle)
            self.assertEqual(scrub.scan([path]), [])
            event["content"] = "changed"
            with open(path, "w", encoding="utf-8") as handle:
                json.dump({"label": "alice", "events": [event]}, handle)
            self.assertTrue(any("not the hash of its fields" in message for _, message in scrub.scan([path])))

    def test_bootstrap_relays_and_example_domains_are_allowed(self):
        for host in ["yabu.me", "relay.damus.io", "purplepag.es", "directory.yabu.me", "relay.example.com", "example.org",
                     "a.b.example"]:
            self.assertTrue(scrub.host_allowed(host), host)
        for host in ["relay.example.com.evil.net", "nostr.wine", "relay.snort.social", "examplecom"]:
            self.assertFalse(scrub.host_allowed(host), host)

    def test_changed_vector_file_is_not_trusted(self):
        with tempfile.TemporaryDirectory() as directory:
            copy = os.path.join(directory, "vectors.csv")
            shutil.copyfile(os.path.join(scrub.ROOT, scrub.BIP340_CSV), copy)
            with open(copy, "a", encoding="utf-8") as handle:
                handle.write("19,,%s,,,,TRUE,added\n" % ("ab" * 31 + "cd"))
            messages = [message for _, message in scrub.scan([copy])]
            self.assertEqual(len(messages), 1)
            self.assertIn("abababab", messages[0])


if __name__ == "__main__":
    unittest.main()

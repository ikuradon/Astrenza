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
        for host in ["yabu.me", "relay.damus.io", "purplepag.es", "relay.example.com", "example.org", "a.b.example"]:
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

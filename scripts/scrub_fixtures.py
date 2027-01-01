#!/usr/bin/env python3
"""R12 scrub check (decision 0002): committed test data must be synthetic.

Scans every file under the test roots and fails on anything that could be real Nostr data:

- an event (a JSON object with id, pubkey, sig, kind, created_at, tags and content, also when nested in a JSON
  string) whose pubkey is not a test signer key, or whose id is not the hash of its own fields. Specification keys
  are exempt only as bare values: an event they author could be a captured real one;
- a 64-character hex value that is not a test signer key, the id of such a synthetic event, an obviously synthetic
  pattern (one repeated byte pair), or a listed specification vector;
- a NIP-19 entity (npub, note, nprofile, ...) that decodes to such a value or names such a relay, unless the string
  itself is a listed specification example;
- a relay URL whose host is not an example domain or one of the documented bootstrap relays (decision 0002, R10);
- a file that is not UTF-8 text, or a `.json` / `.jsonl` file that does not parse, since it cannot be checked.

The patterns match case-insensitively and run over the raw text and, for JSON, over every decoded string too, so
escapes (`\n`, `\/`, `\u0041`) cannot hide a value. `.jsonl` and `.ndjson` files are parsed line by line.

Test signer keys are derived like `TestSigner`: secret = SHA-256("astrenza-test-key:" + label), public key = the
x-only BIP-340 key. Labels come from `label` fields in JSON fixtures and `TestSigner(label: "...")` in Swift tests.

Usage: scripts/scrub_fixtures.py [paths...]  (default: the repository's test roots). Exits 1 on findings.
"""
import hashlib
import json
import os
import re
import sys

ROOT = os.path.normpath(os.path.join(os.path.dirname(__file__), os.pardir))
DEFAULT_ROOTS = ["Packages/AstrenzaKit/Tests", "AstrenzaTests", "AstrenzaUITests", "scripts/tests"]
# The sample the check must reject; it is scanned only by its own test.
EXCLUDED = "scripts/tests/fixtures/scrub/not-synthetic.json"
SKIPPED_DIRECTORIES = {".build", ".swiftpm", "__pycache__"}
SKIPPED_NAMES = {".DS_Store"}
JSON_LINES_SUFFIXES = (".jsonl", ".ndjson")

SEED_PREFIX = "astrenza-test-key:"

# Public specification vectors (R12: exempt). Hex values compare case-insensitively.
BIP340_CSV = "Packages/AstrenzaKit/Tests/NostrCryptoTests/Fixtures/bip340-test-vectors.csv"
VECTOR_FILES = {
    BIP340_CSV: "34c9d1d9c3a88d524bc80778540dc43f8306ec249a7485293063c376db851c2d",
    "Packages/AstrenzaKit/Tests/NostrCryptoTests/Fixtures/nip44-vectors.json":
        "37e57d6ef5da6462b77ad62277b700d2230a5c942e152bff2cdc98970f20f424",
    # Of the protocol for push servers (NIP-WP).
    "Packages/AstrenzaKit/Tests/PushCoreTests/Fixtures/answers.json":
        "396911396ce214e5e3344e0f55891d9b154da4d224cc1fd8cce9c549c7836b5c",
    "Packages/AstrenzaKit/Tests/PushCoreTests/Fixtures/documents.json":
        "f972a5e781f2d45464ed946625e0b15c999cde5d6771e3bc7755c00de2d8c5f1",
    "Packages/AstrenzaKit/Tests/PushCoreTests/Fixtures/errors.json":
        "c216a1eac0a86331fb9d4e5c4db5ba880c837ead05f6442ca74bcb51bfbb80d4",
    "Packages/AstrenzaKit/Tests/PushCoreTests/Fixtures/keys.json":
        "58a806b7a09340d5acf28fa0a63e3ba68b181e77f3c0da4116dd3c39e47eaf4b",
    "Packages/AstrenzaKit/Tests/PushCoreTests/Fixtures/proofs.json":
        "b91ef6e029e1110b3a975e0268552cc05e14729feec76921731c6e7846626848",
    "Packages/AstrenzaKit/Tests/PushCoreTests/Fixtures/pushes.json":
        "68e8b48fd8ce2b5ddd0e63b952772ae68e82beafd012fa3b4b34987033231c9f",
}
SPEC_HEX = {
    # NIP-19 examples (npub, nsec, nprofile).
    "3bf0c63fcb93463407af97a5e5ee64fa883d107ef9e558472c4eb9aaaefa459d": "NIP-19 example",
    "7e7e9c42a91bfef19fa929e5fda1b72e0ebc1a4c1141673e2794234d86addf4e": "NIP-19 example",
    "67dea2ed018072d675f5415ecfaed7d2597555e202d85b3d65ea4e58d2d92ffa": "NIP-19 example (nsec)",
    # BOLT-11 examples: the payment hash of all of them, and a description's hash.
    "0001020304050607080900010203040506070809000102030405060708090102": "BOLT-11 example",
    "3925b6f67e2c340036ed12093dd44e0368df1b6ea26c53dbe4811f58fd5db8c1": "BOLT-11 example",
    # NIP-30 example author.
    "79c2cae114ea28a981e7559b4fe7854a473521a8d22a66bbab9fa248eb820ff6": "NIP-30 example",
    # SHA-256 of a hand-written serialization of synthetic fields (EventVerificationTests).
    "ad6bff42274023e9415bd405b8f27670c490a4d6f23526e0bf286bc31c83cd3e": "id of synthetic fields",
}
SPEC_BECH32 = {
    "npub180cvv07tjdrrgpa0j7j7tmnyl2yr6yr7l8j4s3evf6u64th6gkwsyjh6w6": "NIP-19 example",
    "npub10elfcs4fr0l0r8af98jlmgdh9c8tcxjvz9qkw038js35mp4dma8qzvjptg": "NIP-19 example",
    "nsec1vl029mgpspedva04g90vltkh6fvh240zqtv9k0t9af8935ke9laqsnlfe5": "NIP-19 example",
    "nprofile1qqsrhuxx8l9ex335q7he0f09aej04zpazpl0ne2cgukyawd24mayt8gpp4mhxue69uhhytnc9e3k7mgpz4mhxue69uhkg6nzv9ejuumpv34kytnrdaksjlyr9p":
        "NIP-19 and NIP-21 example",
    "npub1sn0wdenkukak0d9dfczzeacvhkrgz92ak56egt7vdgzn8pv2wfqqhrjdv9": "NIP-21 example",
    "nevent1qqstna2yrezu5wghjvswqqculvvwxsrcvu7uc0f78gan4xqhvz49d9spr3mhxue69uhkummnw3ez6un9d3shjtn4de6x2argwghx6egpr4mhxue69uhkummnw3ez6ur4vgh8wetvd3hhyer9wghxuet5nxnepm":
        "NIP-21 example",
    "naddr1qqyrzwrxvc6ngvfkqyghwumn8ghj7enfv96x5ctx9e3k7mgzyqalp33lewf5vdq847t6te0wvnags0gs0mu72kz8938tn24wlfze6qcyqqq823cph95ag":
        "NIP-21 example",
    "nprofile1qyxhwumn8ghj7mn0wvhxcmmvqyd8wumn8ghj7un9d3shjtnhv4ehgetjde38gcewvdhk6qpq80cvv07tjdrrgpa0j7j7tmnyl2yr6yr7l8j4s3evf6u64th6gkwswpnfsn":
        "NIP-21 example",
}
# Hosts inside the NIP-19 example nprofile, written out in a test.
SPEC_HOSTS = {"r.x.com", "djbas.sadkb.com"}
BOOTSTRAP_RELAYS = {
    "yabu.me", "relay-jp.nostr.wirednet.jp", "r.kojira.io", "relay.damus.io", "nos.lol", "relay.primal.net",
    "purplepag.es", "directory.yabu.me",
}
EXAMPLE_DOMAINS = ("example.com", "example.net", "example.org", "example")

# No word boundaries: in raw text a value can follow an escape letter (`\nnpub1...`, `\fab12...`). Hex after `\b` or
# `\f` counts as starting there; a bech32 match is only reported when its checksum holds, so a loose start is safe.
HEX64 = re.compile(r"(?:(?<![0-9a-f])|(?<=\\[bf]))[0-9a-f]{64}(?![0-9a-f])", re.IGNORECASE)
RELAY_URL = re.compile(r"wss?:(?:\\?/){2}([a-z0-9.-]+)", re.IGNORECASE)
BECH32_ENTITY = re.compile(r"(?:npub|nsec|note|nprofile|nevent|naddr|nrelay)1[02-9ac-hj-np-z]{6,}", re.IGNORECASE)
SWIFT_LABEL = re.compile(r'TestSigner\(label:\s*"([^"\\]*)"\)')

# secp256k1, for deriving the test signer's public keys.
P = 0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEFFFFFC2F
N = 0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEBAAEDCE6AF48A03BBFD25E8CD0364141
G = (0x79BE667EF9DCBBAC55A06295CE870B07029BFCDB2DCE28D959F2815B16F81798,
     0x483ADA7726A3C4655DA4FBFC0E1108A8FD17B448A68554199C47D08FFB10D4B8)


def point_add(a, b):
    if a is None:
        return b
    if b is None:
        return a
    if a[0] == b[0] and (a[1] + b[1]) % P == 0:
        return None
    if a == b:
        slope = 3 * a[0] * a[0] * pow(2 * a[1], P - 2, P) % P
    else:
        slope = (b[1] - a[1]) * pow(b[0] - a[0], P - 2, P) % P
    x = (slope * slope - a[0] - b[0]) % P
    return x, (slope * (a[0] - x) - a[1]) % P


def x_only_public_key(secret):
    result, addend = None, G
    while secret:
        if secret & 1:
            result = point_add(result, addend)
        addend = point_add(addend, addend)
        secret >>= 1
    return "%064x" % result[0]


def test_public_key(label):
    """The public key of `TestSigner(label:)`."""
    seed = hashlib.sha256((SEED_PREFIX + label).encode()).digest()
    while not 0 < int.from_bytes(seed, "big") < N:
        seed = hashlib.sha256(seed).digest()
    return x_only_public_key(int.from_bytes(seed, "big"))


def nip01_string(value):
    """A string as NIP-01 serializes it: only seven escapes, everything else verbatim."""
    escapes = {"\n": "\\n", '"': '\\"', "\\": "\\\\", "\r": "\\r", "\t": "\\t", "\b": "\\b", "\f": "\\f"}
    return '"' + "".join(escapes.get(character, character) for character in value) + '"'


def own_ids(event):
    """The ids the event's fields hash to: NIP-01 exactly, and JSON.stringify (other control characters escaped)."""
    fields = [event["pubkey"], event["created_at"], event["kind"], event["tags"], event["content"]]
    strict = "[0,%s,%d,%d,[%s],%s]" % (
        nip01_string(fields[0]), fields[1], fields[2],
        ",".join("[" + ",".join(nip01_string(item) for item in tag) + "]" for tag in fields[3]),
        nip01_string(fields[4]))
    loose = json.dumps([0] + fields, ensure_ascii=False, separators=(",", ":"))
    return {hashlib.sha256(text.encode()).hexdigest() for text in (strict, loose)}


BECH32_CHARSET = "qpzry9x8gf2tvdw0s3jn54khce6mua7l"


def bech32_decode(string):
    """(hrp, 8-bit data) of a valid bech32 string, else None."""
    string = string.lower()
    separator = string.rfind("1")
    if separator < 1 or separator + 7 > len(string):
        return None
    hrp, values = string[:separator], [BECH32_CHARSET.find(c) for c in string[separator + 1:]]
    if -1 in values:
        return None
    checksum = 1
    for value in [ord(c) >> 5 for c in hrp] + [0] + [ord(c) & 31 for c in hrp] + values:
        top = checksum >> 25
        checksum = (checksum & 0x1FFFFFF) << 5 ^ value
        for bit, generator in enumerate([0x3B6A57B2, 0x26508E6D, 0x1EA119FA, 0x3D4233DD, 0x2A1462B3]):
            if (top >> bit) & 1:
                checksum ^= generator
    if checksum != 1:
        return None
    accumulator, bits, data = 0, 0, []
    for value in values[:-6]:
        accumulator, bits = (accumulator << 5) | value, bits + 5
        while bits >= 8:
            bits -= 8
            data.append((accumulator >> bits) & 255)
    return hrp, bytes(data)


def entity_values(hrp, data):
    """32-byte hex values and relay hosts named by a decoded NIP-19 entity."""
    if hrp in ("npub", "nsec", "note"):
        return [data.hex()], []
    hexes, hosts, index = [], [], 0
    while index + 2 <= len(data):
        kind, length = data[index], data[index + 1]
        value = data[index + 2:index + 2 + length]
        index += 2 + length
        if kind in (0, 2) and len(value) == 32:
            hexes.append(value.hex())
        elif kind == 1:
            hosts += RELAY_URL.findall(value.decode("utf-8", "replace"))
    return hexes, hosts


def is_synthetic_pattern(value):
    return value == value[:2] * 32 or value == value[:4] * 16


def host_allowed(host):
    host = host.lower().rstrip(".")
    return (host in BOOTSTRAP_RELAYS or host in SPEC_HOSTS
            or any(host == domain or host.endswith("." + domain) for domain in EXAMPLE_DOMAINS))


def walk_json(value, found, strings):
    """Collects events and labels from parsed JSON, also from JSON nested in strings, and every decoded string
    (keys included) into `strings`."""
    if isinstance(value, dict):
        if {"id", "pubkey", "sig", "kind", "created_at", "tags", "content"} <= value.keys():
            found["events"].append(value)
        if isinstance(value.get("label"), str):
            found["labels"].add(value["label"])
        for key, item in value.items():
            strings.append(key)
            walk_json(item, found, strings)
    elif isinstance(value, list):
        for item in value:
            walk_json(item, found, strings)
    elif isinstance(value, str):
        strings.append(value)
        if value.lstrip()[:1] in ("{", "["):
            try:
                walk_json(json.loads(value), found, strings)
            except ValueError:
                pass


def files_under(paths):
    """Every file under `paths` but the excluded sample, build products and OS litter."""
    excluded = os.path.realpath(os.path.join(ROOT, EXCLUDED))
    for path in paths:
        if os.path.isfile(path):
            yield path
            continue
        for directory, subdirectories, names in os.walk(path):
            subdirectories[:] = sorted(name for name in subdirectories if name not in SKIPPED_DIRECTORIES)
            for name in sorted(names):
                full = os.path.join(directory, name)
                if name not in SKIPPED_NAMES and os.path.realpath(full) != excluded:
                    yield full


def json_documents(path, text):
    """The parsed JSON documents of a `.json` or JSON-lines file (none for other files), and the line numbers or
    file that did not parse."""
    if path.endswith(".json"):
        chunks = [(None, text)]
    elif path.endswith(JSON_LINES_SUFFIXES):
        chunks = [(number, line) for number, line in enumerate(text.splitlines(), 1) if line.strip()]
    else:
        return [], []
    documents, failures = [], []
    for number, chunk in chunks:
        try:
            documents.append(json.loads(chunk))
        except ValueError:
            failures.append(number)
    return documents, failures


def read_files(paths, findings):
    """Text of every file, decoded JSON strings per file, and the events and labels found."""
    texts, strings = {}, {}
    found = {"events": [], "labels": set()}
    for path in files_under(paths):
        relative = os.path.relpath(path, ROOT)
        with open(path, "rb") as handle:
            data = handle.read()
        try:
            text = data.decode("utf-8")
        except UnicodeDecodeError:
            findings.append((relative, "is not UTF-8 text, so the scrub check cannot read it"))
            continue
        texts[path], strings[path] = text, []
        documents, failures = json_documents(path, text)
        for document in documents:
            walk_json(document, found, strings[path])
        for number in failures:
            findings.append((relative, "does not parse as JSON" + ("" if number is None else " on line %d" % number)))
        found["labels"].update(SWIFT_LABEL.findall(text))
    return texts, strings, found


def scan(paths):
    """Findings as (path, message), sorted."""
    findings = []
    texts, strings, found = read_files(paths, findings)
    test_keys = {test_public_key(label) for label in found["labels"]}

    allowed = set(SPEC_HEX) | test_keys
    for vectors, sha256 in VECTOR_FILES.items():
        vectors_path = os.path.join(ROOT, vectors)
        if os.path.exists(vectors_path) and file_sha256(vectors_path) == sha256:
            with open(vectors_path, encoding="utf-8") as text:
                allowed |= {value.lower() for value in HEX64.findall(text.read())}

    event_ids = set()
    for event in found["events"]:
        pubkey, event_id = str(event["pubkey"]).lower(), str(event["id"]).lower()
        if pubkey not in test_keys:
            findings.append(("<events>", "event %s… has a pubkey that is not a test signer key" % event_id[:12]))
            continue
        try:
            own = own_ids(event)
        except (TypeError, ValueError):
            own = set()
        if event_id not in own:
            findings.append(("<events>", "event %s… has an id that is not the hash of its fields" % event_id[:12]))
            continue
        event_ids.add(event_id)
    allowed |= event_ids

    for path, text in texts.items():
        relative = os.path.relpath(path, ROOT)
        recorded = VECTOR_FILES.get(os.path.normpath(relative))
        if recorded and recorded != file_sha256(path):
            findings.append((relative, "vectors differ from the recorded file"))
        findings += [(relative, message) for message in value_findings([text] + strings[path], allowed)]
    return sorted(set(findings))


def value_findings(texts, allowed):
    """Messages for the hex values, relay hosts and NIP-19 entities in `texts` that are not synthetic."""
    findings = []

    def matches(pattern):
        return sorted({match for text in texts for match in pattern.findall(text)})

    for value in matches(HEX64):
        value = value.lower()
        if value not in allowed and not is_synthetic_pattern(value):
            findings.append("hex value %s… is not synthetic or a listed spec vector" % value[:12])
    for host in matches(RELAY_URL):
        if not host_allowed(host):
            findings.append("relay host %s is not an example domain or a bootstrap relay" % host.lower())
    for entity in matches(BECH32_ENTITY):
        if entity.lower() in SPEC_BECH32:
            continue
        decoded = bech32_decode(entity)
        if decoded is None:
            continue  # not decodable, so it names nothing
        hexes, hosts = entity_values(*decoded)
        if any(value not in allowed and not is_synthetic_pattern(value) for value in hexes) or not all(
                host_allowed(host) for host in hosts):
            findings.append("%s… names data that is not synthetic" % entity[:16])
    return findings


def file_sha256(path):
    with open(path, "rb") as handle:
        return hashlib.sha256(handle.read()).hexdigest()


def main(arguments):
    paths = arguments or [os.path.join(ROOT, root) for root in DEFAULT_ROOTS]
    findings = scan(paths)
    for path, message in findings:
        print("%s: %s" % (path, message))
    print("scrub: %d finding(s) in %s" % (len(findings), ", ".join(os.path.relpath(p, ROOT) for p in paths)))
    return 1 if findings else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

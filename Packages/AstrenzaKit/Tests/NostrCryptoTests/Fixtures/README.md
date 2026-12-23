# NostrCrypto test fixtures

## `bip340-test-vectors.csv`

The official BIP-340 test vectors, unchanged:
https://github.com/bitcoin/bips/blob/200f9b26fe0a2f235a2af8b30c4be9f12f6bc9cb/bip-0340/test-vectors.csv
(last changed 2023-04-20). BIP-340 is licensed under the 2-clause BSD license (see `bip-0340.mediawiki` in the same
repository). The keys in it are public test values, not anyone's identity.

## `nip44-vectors.json`

The official NIP-44 test vectors, shortened:
https://github.com/paulmillr/nip44/blob/1f8dba1707d065b39329b75012a13a6d1d8124f5/nip44.vectors.json (its SHA-256 was
checked against the one in the text of NIP-44). The rows are unchanged. Left out are all but the first five rows and those
with a note of `valid.get_conversation_key`, all but the first five of `valid.get_message_keys`, and
`invalid.encrypt_msg_lengths`: of its lengths only 0 is still invalid, since NIP-44 has allowed texts of 64 KiB and more
since June 2026.

`extended_length_prefix` is not in that file: it is the table "Extended length prefix test vectors" in the text of NIP-44
(https://github.com/nostr-protocol/nips/blob/733a0471804116e1e3958a895435c2f08ce800fa/44.md), written as JSON.

NIPs are in the public domain. The keys are public test values, not anyone's identity. `scripts/scrub_fixtures.py` holds
the checksums of both files here and refuses a changed one.

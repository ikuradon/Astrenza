# Nostr cross-check fixtures

Synthetic only (decision 0002, R12): throwaway keys derived from a label, synthetic content, `example.com` URLs.

## `nip01-cross-check.json`

Events signed by an independent implementation, used to check NostrKit's NIP-01 serialization and NostrCrypto's id
and signature verification. Each case has the event as `JSON.stringify` wrote it, the label of its key, nostr-tools'
`serializeEvent` output, and `divergesFromNIP01` for the two cases with control characters that `JSON.stringify`
escapes as `\u00XX` while NIP-01 writes them verbatim. Those two verify through the `JSON.stringify` id candidate
(decision 0003, "Event ids").

Made on 2026-12-08 with nostr-tools 2.26.1 (@noble/curves 2.0.1, @noble/hashes 2.0.1) on Node.js 22, in a temporary
directory outside the repository:

```sh
npm install nostr-tools@2.26.1
node gen.mjs > nip01-cross-check.json
```

`gen.mjs` derives each secret key as `SHA-256("astrenza-test-key:" + label)` (the rule of `TestSigner`), builds the
event templates listed in the file (plain, escapes, unicode, separators, long content, tags, kinds 0, 6, 30023 and
65535, `created_at` 0 and 2^32, and the two control character cases), signs each with `finalizeEvent`, checks it with
`verifyEvent`, and writes `{name, label, event: JSON.stringify(event), serialization: serializeEvent(event),
divergesFromNIP01}`. Signatures use nostr-tools' random auxiliary data, so a rerun gives new signatures with the same
ids.

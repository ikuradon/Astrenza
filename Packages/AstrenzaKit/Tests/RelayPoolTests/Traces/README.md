# Relay traces

Hand-written relay conversations in the shape of observed relay messages (CLOSED reasons, NOTICE texts, AUTH
challenges, EOSE and its NIP-67 hints, rate limits, close codes). They are written by hand and never captured from a
real relay (decision 0002, R12): hosts are `example.com` names, and no key, id or signature appears in a file. Events
are signed by test signers when the trace is loaded.

`TraceReplayTests` replays every `*.json` file here against the `RelayPool` shell on the fake transport, with manual
time, in CI. The scrub check (`scripts/scrub_fixtures.py`) covers this directory.

## Format `astrenza-relay-trace/1`

```json
{
  "format": "astrenza-relay-trace/1",
  "name": "file name without .json",
  "summary": "what the conversation shows",
  "relay": "wss://relay.example.com",
  "role": "own | outbox | discovery",
  "signer": false,
  "account": "test signer label of the session's account",
  "information": {"limitation": {"max_limit": 5}},
  "events": {
    "n1": {"label": "test signer label", "created_at": 1700000100, "kind": 1, "tags": [], "content": "synthetic"},
    "forged": {"forge": "n1"}
  },
  "steps": [{"expect_client": "open"}, {"transport": "opened"}]
}
```

- `information` is the relay's NIP-11 document, or `null` for a relay whose document cannot be fetched.
- `signer: true` attaches the test signer of `account` (tests only; M2b has no production signer).
- `forge` copies an event with a signature over another id.

### Placeholders

In frames, filters, tags and patterns: `$account` (the account's public key), `$pubkey:<label>` (a test signer's
public key), `$<event>.id`, `$auth.id` (the id of the last AUTH event the client sent). In a relay frame,
`"$<event>"` is replaced by that event's exact JSON.

### Steps

A step may start with `"at": <ms>`: manual time moves to that instant first, firing every timer due by then. A step
with only `at` just lets time pass. `note` is a comment.

Driving the pool:

- `submit`: `{"id": "...", "mode": "stream | fetch", "filters": [...]}`; `cancel`: a request id.
- `relay`: a relay frame as JSON; `relay_raw`: a frame as text, sent as is (for undecodable frames).
- `transport`: `"opened"`, `"pong"`, or `{"closed": <code or null>}`.
- `foreground`: true or false; `path`: the interfaces in use (`[]` is no network).
- `answer`: `"allow"` or `"deny"` for the newest open AUTH question.

Checking:

- `expect_client`: the next client action, strictly in order: `"open"`, `"ping"`, `{"close": <code>}`, or a sent
  frame as a JSON pattern (`"*"` matches any value; an object matches exactly its keys, or more with `"...": true`).
- `expect_quiet`: the client did nothing more.
- `expect_output`: a pool output line, searched forward from the last one matched (a trailing `*` matches a prefix),
  for example `events home ["n1"]`, `caught_up home eose(finish)`, `finished home refused(AUTH needs a signer)`,
  `diagnostic rate_limited(REQ, 5000ms)`, `auth_question`, `authenticated`, `stream_served home` (with the hints of
  its chunks' EOSEs, if any: `stream_served home (auth)`),
  `stream_interrupted home (rate-limited: slow down)` (`connection` instead of a reason when the socket went away).
  See `TraceOutput` for every line.
- `expect_never`: no pool output line so far matches.

A replay also fails when client actions are left unchecked at the end.

# What an app behind a bridge meets

`documents.json`, `answers.json`, `errors.json`, `keys.json`, `proofs.json` and `pushes.json` are the fixtures for native
apps of the NIP-WP reference implementation (`fixtures/native/` at commit 2a3695555a1aa0d0f5b2c3220205e6808a9d443d,
2026-12-31), unchanged. Their keys are small numbers and hashes of words, nobody's identity. `scripts/scrub_fixtures.py` holds their
checksums and refuses a changed one.

They are under the MIT licence:

Copyright (c) 2026 nostr-push contributors

Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated
documentation files (the "Software"), to deal in the Software without restriction, including without limitation the
rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit
persons to whom the Software is furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all copies or substantial portions of the
Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE
WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR
COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR
OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.

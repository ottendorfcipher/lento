# Security

Lento is a local Mac app: it opens audio files you choose, plays them, and writes
exports and small settings files under `~/Library/Application Support/Lento`. It makes
no network connections.

## Reporting a problem

Please report security issues privately through GitHub's
[private vulnerability reporting](https://github.com/ottendorfcipher/lento/security/advisories/new)
rather than in a public issue. Include the macOS version, the file type involved and
steps to reproduce. You should hear back within a week.

Issues in the bundled Rubber Band Library (`vendor/rubberband`) are also worth
reporting upstream at https://github.com/breakfastquay/rubberband.

## Supported versions

Only the latest commit on `main` is supported.

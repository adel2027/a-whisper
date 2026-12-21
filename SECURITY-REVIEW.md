# A Whisper security review - 0.10.11

Scan: Strix (github.com/usestrix/strix) on GitHub Actions, run 50910353571, plus a manual read of the
source. Report and SARIF are attached to the work item; the SARIF result set was empty, the three items
below are the ones that held up under review.

## Fixed in this commit

1. **Updater signing key and an SSH deploy key were shipped inside `a-whisper-src.zip`.**
   `.keys/` contained the minisign private key for app updates (public half `C6C66E5BFAB98615`),
   its plaintext password, and an OpenSSH private key for `a-whisper-feed-deploy`.
   The `.gitignore` said "updater signing keys: never committed". `.keys/` is now out of the source
   tree and out of the archive, and out of the history of this repo.
   **The updater key is rotated**: the build now embeds the new public key
   (`B9FD99A6451E52F3`) and signs with the matching private key held only in Actions secrets.
   Installs on 0.10.10 still trust the old public key, so they will reject 0.10.11 as an update and
   need one manual install. The old private key must be treated as public forever.

2. **Content Security Policy was disabled.** `app.security.csp` was `null`, so any injected markup ran
   with no restriction. Now a strict policy: own origin only, no remote script, no frames, no objects.

3. **Asset protocol was scoped to the whole filesystem.** `assetProtocol.scope` was `["**"]`, letting the
   webview read any path the user can read. Now `["$APPDATA/**"]`, the only place the app keeps files.

4. **Path traversal in the audio-file lookup.** `get_audio_file_path` joined a caller-supplied id onto the
   recordings directory without checking it. It now returns `Result`, requires a single normal path
   component, and rejects empty, `.`, `..`, and names containing `/`, `\` or `:`.

## Known, not changed here

- API keys are stored in plaintext in `%APPDATA%/com.awhisper.app/settings_store.json`. Windows DPAPI
  wrapping is the fix and is tracked separately.
- Transcripts, `history.db` and recorded WAVs are unencrypted on disk. That is the app's design;
  an opt-in encrypted store is tracked separately.
- The installer and the exe are unsigned. Code signing needs a certificate, not a code change.
- The CLI flags (`--toggle-transcription` and friends) are accepted from any local process running as
  the same user, so another program can start a recording. The audio still lands in the user's own
  recordings folder and nothing is exfiltrated, but the trigger should be restricted to the app's own
  session. Not changed here: it is a design change to how the single-instance channel is trusted.
- `latest.json` on the public feed is not itself signed. The installer it points at is, and the app
  verifies that signature against the embedded public key, so a tampered manifest can only fail the
  update, it cannot install anything.

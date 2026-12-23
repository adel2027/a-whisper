# A Whisper security review - 0.13.3

Scope: the recording bar's ink stroke (`src/overlay/InkStroke.tsx`), the A Record
mark replacing the dot in `RecordingOverlay.tsx`, the stop square replacing the
cancel X, the removal of the glass-mode page scrim and its toggle, and the
Updates block on About.

- **No new download, no network, no new dependency**: the stroke is a 2D canvas
  drawn from the levels the audio manager already emits ~30 times a second; the
  Updates block reuses the updater plugin and `update_checks_enabled` that were
  already in the tree.
- **New local surface, screenshot-only**: `A_WHISPER_LEVEL_DEMO` makes
  `overlay::start_level_demo` show the overlay and emit synthetic `mic-level`
  events, so the bar can be photographed on a machine with no microphone. It is
  read once at startup, does nothing unless the variable is set, touches no file
  and no network, and grants nothing a local process did not already have (it can
  launch the app with any environment).
- **Removed surface**: the page scrim, `applyTransparency` and the About/Advanced
  toggle are gone; the window was already created opaque.
- **CSP, asset scope, capabilities, updater endpoint and key**: unchanged.

# A Whisper security review - 0.11.1

Scope: the glass-mode self-check and the direct Win32 backdrop calls it
introduced (`src-tauri/src/window_glass.rs`, the `--glass-self-check` flag, and
one `windows` crate dependency already in the tree at the same version). Nothing
else changed from 0.11.0 below.

## Checks

- **No new download**: `windows` 0.61 is already compiled in through Tauri; this
  only makes it a direct dependency with four feature flags.
- **No network**: the new code calls `DwmSetWindowAttribute`,
  `DwmGetWindowAttribute`, `GetWindowLongPtrW` and, by name,
  `SetWindowCompositionAttribute` on the app's own window. No sockets, no URLs.
- **No privilege change**: all of it acts on a window this process already owns,
  in the user's own session.
- **No secrets**: the report contains only window attributes, HRESULTs and the
  extended-style bitmask. It is written to the path the caller passes on the
  command line and nowhere else.
- **New local surface, recorded not fixed**: `--glass-self-check <path>` writes
  one JSON file to a path chosen by whoever starts the app. The CLI flags were
  already accepted from any local process running as the same user (see the
  known item in the 0.10.11 section); this adds a file write of a fixed-shape
  report, not a way to read or write anything else.
- **CSP, asset scope, capabilities, updater endpoint and key**: unchanged.

# A Whisper security review - 0.11.0

Scope: the translucent-window change only (the `window_transparency` setting, the
transparent main window, the acrylic backdrop, the page scrim, the About toggle).
Everything else is unchanged from the 0.10.11 review below. Method: a read of the
whole diff plus the scans listed here over the whole source tree. No autonomous
exploit run.

## Checks

- **Secrets**: whole-tree scan for provider key shapes, PATs, PEM private keys and
  long literals assigned to api_key-like names. No hits. `.keys/` is still absent
  from the tree and from the archive.
- **Telemetry and analytics**: scan for posthog / sentry / segment / mixpanel /
  amplitude / gtag / google-analytics / "telemetry". No hits; the only matches were
  Hungarian UI strings about microphone permission.
- **Outbound hosts**: every URL in the frontend and Rust source was inventoried.
  They are the LLM providers post-processing talks to with a key the user supplies,
  `blob.handy.computer` for model downloads the user starts, the updater feed on
  our own repository, documentation links the user opens, and XML namespace/schema
  URLs. The model catalog is a bundled file, not a fetch.
- **CSP**: unchanged and still strict - own origin only, no remote script, no
  frames, no objects, `connect-src 'self' ipc:`.
- **Asset protocol**: scope still `$APPDATA/**`.
- **Updater**: endpoint still `adel2027/a-whisper-updates` only, embedded public key
  unchanged, so updates stay signed and feed-only.
- **Capabilities**: unchanged. No shell, no arbitrary filesystem; `fs` is scoped to
  `$APPDATA`.
- **Remote code**: the new code adds no webview navigation, no eval, no remote
  script or style. The acrylic effect is a Win32 window attribute, not code.
- **New dependencies**: none. The effect uses Tauri's own window-effects support
  (`window-vibrancy` 0.6.0, already compiled in).
- **The new setting** is one bool in the same settings store as everything else. It
  adds no file, no network call and no IPC surface beyond one command that sets a
  window attribute and the stored flag.
- **Dependency advisories** (`npm audit --omit=dev`): 1 high (zod), 1 moderate
  (i18next), both denial of service on oversized attacker-controlled input.
  Unchanged from 0.10.11, and the app only validates its own settings and local
  files. Not upgraded here, to keep this build's diff to the feature.

## Windows runtime check

`scripts/ci-windows.ps1` installs the built installer on a real Windows runner and
checks the new mode there: the setting round-trips through the app's own store,
and the page measurably changes when it is toggled (mean window brightness 31.9
with glass, 18.4 without). The installer, launch and window-control clicks pass.

What that runner cannot show is the desktop through the window: a plain WPF
window at 63% opacity over a bright wallpaper measures RGB 12,12,12 there, while
the same wallpaper outside it reads RGB 255,224,131, so nothing translucent
composites over the desktop in that session. The wallpaper comparison is
therefore recorded rather than asserted, and the final look has to be judged on a
real desktop.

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

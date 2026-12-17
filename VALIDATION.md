# Validation

## Unified Mac and mobile preview

The preview passed all 171 tests on Python 3.13, the Mac build and the available mobile host checks. Use an isolated development checkout and synthetic data for these checks. Historical results below apply to earlier revisions.

| Check | Evidence and limits |
| --- | --- |
| `python3 -m unittest discover -s tests -v` | Exercises recovery, review and approval, original destination checks, attachment evidence, export contents, retention, phone imports, updater validation and installer rollback. The suite uses temporary libraries, generated audio and simulated services. Use Python 3.11 or newer. |
| `./script/build_and_run.sh --build-only` and `python3 -B scripts/verify-unified.py` | Built the unified app and verified nested signatures, embedded source parity, a local text import, the 13-tool MCP listing and the last transcript segment. Verified the installed destination with the read-only preflight command `python3 -B scripts/install-unified.py`. No live installation was performed. |
| `./script/build_launcher.sh --test-navigation` | Tested Back via button and shortcut, window close and reopen, navigation to Home and Sync Center, retained recording setup and all six Settings panels. |
| `python3 -B scripts/verify-unified.py --speech` | With a cached base model and macOS speech synthesis available, MLX and the CPU Whisper path both transcribed the end of a generated 8.4-second clip. Checked local acoustic analysis, prepared MP3 duration, transcript content and both attachment digests. Repeat with `MEETING_NOTES_TRANSCRIPTION_ENGINE=whisper` to select CPU Whisper. Notes in this fixture are supplied locally. |
| `python3 -B scripts/test-vault.py` | Created an encrypted sparse disk image using a temporary cache. Checked the original backup, lock, refusal of plaintext fallback and unlock with file readback. No user library migration was performed. |
| `./ios/validate.sh` | Checked the project, target membership, local archive and retry behavior, Swift to Python exchange, offline queue, Watch receipts, shortcut routes and stale Live Activity controls. The simulator step was skipped because the iOS and watchOS SDKs were unavailable. |

These checks establish local behavior only. Before release, test a consented online and in-person recording, microphone switching, permission continuity after upgrade and a complete publication in a designated test library. Check the dated child, final transcript passage, parent link, attachments, preserved edits and playback. Signed and notarized updates still need real upgrade and rollback trials. Validate lock-screen controls, interruptions, Watch transfers and iCloud delivery on physical devices.

## Current public-source preparation

- Per-user destination settings replace account-specific Page IDs and machine-specific MCP paths.
- The transcript directory ZIP excludes local MCP servers, app references, native capture code, build products, and meeting data.
- The Mac source package excludes native binaries, build/cache directories, bytecode, and meeting data.
- Tests cover per-user configuration isolation, invalid destinations, and refusing destination changes during an active publication, alongside the existing recording/processing/receipt tests.

On September 30, 2026, `python3 -m unittest discover -s tests -v` passed all 47 tests. `./script/build_and_run.sh --build-only` and native code-sign verification passed. Both skills passed the skill validator, and both release ZIPs were generated. No recording was started. These checks do not establish directory publication, current-version installation, live recording, or iPhone behavior.

## Prior 0.2.0 evidence

Before public-source preparation, 42 automated tests and the native build/code-sign check passed. A synthetic spoken sample was transcribed locally. A test-account Spaces Page, full transcript, native notes, and uploaded recording/transcript attachments were read back; upload receipts confirmed access, sizes, and SHA-256 digests. Private Page links and account-specific validation records are excluded from public source.

The installed 0.2.0 native Stop handler was exercised using copied synthetic audio in its `--test-stop` branch, which never invokes capture APIs. It finalized audio, launched a detached worker, transcribed, wrote notes, and published without a second chat request. A cold retry completed in about 75 seconds and reused its existing Page and attachments. This verifies the synthetic finalization-to-publication path, not live audio shutdown.

The detector returned a live `needs_accessibility` status. Real call detection still needs a meeting test after permissions are enabled. Recording playback and rendered Page layout were not verified. New-version installation and public ChatGPT/iPhone operation remain unverified.

No microphone or system-audio recording was started during validation.

## Permission persistence changes (October 3, 2026)

All 51 tests passed, including unchanged-build identity preservation, retaining the selected certificate, preserving the previous app after signing failure, and rebuilding invalid signatures. The native build and strict code-sign verification passed. A repeated build of both the source and installed recorder reused the existing binary without changing its contents, inode, or modification time. The installed recorder was updated and its signature verified.

The installed recorder's prompt-free Accessibility query reported **not authorized**. Background detection was re-enabled and reported **needs_accessibility**, with no active recording. Background watcher startup now keeps its setup window hidden and never requests Accessibility permission; the user can open settings explicitly. Native UI inspection was unavailable because Computer Use failed, so window visibility was not independently observed.

No valid code-signing certificate was available. This Mac remains on ad hoc signing. Actual permission retention across detector restarts awaits a user grant and read-back verification. Permission retention across code updates requires stable certificate signing; the new signing option supports it, but a certificate-signed build has not been validated here. No live capture or live meeting detection was tested.

## Attachment hashing compatibility (October 13, 2026)

Attachment preparation failed when the worker ran under macOS's Python 3.9 because `hashlib.file_digest` requires Python 3.11. File hashes now use streaming SHA-256 with bounded reads, keeping attachment digests and retry receipts compatible with previous publications.

A regression test reproduced the original failure before the fix, then passed on Python 3.9 with the newer helper absent. Empty, short, and million-byte known SHA-256 vectors are covered. All 52 tests passed on Python 3.12; the publication-related tests also passed on Python 3.9. The installed worker's digest was checked independently on Python 3.9.

The required `./script/build_and_run.sh --build-only` invocation refused to run while recorder processes were open. The native builder was run directly and reused the unchanged verified bundle; the installed recorder's strict code-sign verification also passed. This Python-only fix did not rebuild or re-sign the installed app, change permissions, or start capture.

An existing stopped online meeting was retried through the installed automatic worker and completed Spaces publication. Independent read-back confirmed its notes, all 556 timestamped transcript segments with their full text, the complete transcript attachment, three recording parts, and its link in the Meetings parent. Attachment access, digests, and sizes matched the saved receipts. Original microphone/system audio, normalized audio, transcript, and notes remained byte-for-byte unchanged. Audio playback was not tested.

## Manual recording and floating indicator (October 13, 2026)

The recorder now has a manual Record button with online/in-person selection and an optional title. Both manual CLI paths were tested through the real local Store with only the external app launch replaced; no capture was started. Invalid modes do not launch a recorder.

All 61 tests passed on Python 3.12. Native microphone-level fixtures cover silence, empty buffers, speech energy, planar/interleaved stereo, integer PCM formats, nonfinite samples, missing-buffer expiry, and resetting after Stop. The required build-only script passed and the installed bundle passed strict code-sign verification. An unchanged installed build reused the copied, verified source bundle.

Native UI inspection confirmed the manual controls and mode-specific audio description. The capture-free floating preview displayed its elapsed time and synthetic waveform, accepted a drag, and closed using its Stop control. The indicator is 284 by 64 points and uses a nonactivating floating panel. Its production waveform reads only microphone buffers, and its Stop action calls the existing immediate capture-stop handler. Live microphone waveform response, fullscreen placement, and live audio shutdown for this update remain unverified. No recording was started during development or validation.

The native update changed this local ad hoc build's signature. The installed watcher reported that its old Accessibility grant was no longer valid; after user approval and Touch ID, the installed app's grant was refreshed and the watcher reported watching with Accessibility authorized. Authorization survived another watcher restart. Stable certificate signing remains unavailable on this Mac.

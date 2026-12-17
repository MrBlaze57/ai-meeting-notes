# Updating the unified Mac app

These instructions apply to the self-contained **AI Meeting Notes.app** in Applications or your personal Applications folder. The [plugin release checklist](release-mac.md) covers a separate source archive and recorder. The in-app updater never installs a source ZIP, replaces a plugin cache, grants privacy permissions or runs a package script.

## Settings and rollback

- **Settings → Updates → Check for updates** checks the installed app’s identity and the latest stable GitHub release for this Mac. Choose **Install & restart** to verify, install and relaunch the app.
- **Automatically install signed updates when idle** is optional. The launcher checks at most once per day while open. Turn off meeting detection and finish any active recording or processing before installing. Close sound checks and any remaining recorder progress windows. An active watcher, recording, transcription, preparation or publication defers installation.
- **Restore previous signed version…** turns off automatic installation and restores the verified prior release. It leaves the meeting library, recovery cache and Spaces pages in place. Changing app versions cannot restore data already removed by a separate retention setting.
- A local ad hoc build cannot receive automatic updates. Install a signed, notarized release manually to establish the trusted developer identity. A macOS account that cannot write to the Applications folder must update manually. The app never requests administrator privileges.

## What installation verifies

The only metadata endpoint is [GitHub’s latest release](https://api.github.com/repos/MrBlaze57/ai-meeting-notes/releases/latest). Checks send no meeting data. The latest release must be public and stable, tagged with a numeric three-part version such as `v1.2.3`. The updater accepts a matching unified ZIP for the current architecture and verifies its exact byte count and [GitHub SHA-256 digest](https://docs.github.com/en/rest/releases/releases). A checksum alone cannot authorize installation.

The updater extracts regular files into a private directory on the Applications volume. It rejects traversal, links, duplicate names, special files, encrypted entries and oversized archives. Both the launcher and embedded recorder must match the installed Developer ID team and expected bundle identifiers. Checks include strict code signatures, secure timestamps, hardened runtime, architecture, supported macOS version, recorder microphone entitlement, a stapled notarization ticket and Gatekeeper approval. The signed app also seals its Python runtime under `Contents/Resources/MeetingRuntime`. [Apple’s notarization guide](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution) describes the distribution requirements.

The updater verifies a round-trip ZIP backup before restarting. It waits for the old launcher to exit, checks again for meeting activity, and exchanges the directories atomically. The prior release lives in `~/Library/Application Support/AI Meeting Notes/Updates/previous.zip`, outside Launch Services’ app inventory. The launcher writes its PID to the cache’s `launcher-ready` file after startup. If no matching live launcher confirms readiness, the updater restores the prior verified version when the candidate has exited and the app is idle. It never kills a live process or swaps an app under an active meeting. If the candidate remains open, close any active work and use manual rollback. The updater records the outcome in the private Updates folder’s `status.json` and skips a failed or manually reverted release on subsequent automatic checks.

## Build a release

Use a clean checkout of the reviewed commit. Keep the launcher, recorder and both plugin manifests on the same numeric version. Build separately on each supported architecture with an Apple Developer ID Application identity. Follow the [Mac release checklist](release-mac.md) for signing prerequisites and use the build-only path. Confirm the signed bundle matches the reviewed native sources and contains no personalized settings or meeting content.

To package a build whose notarization ticket is already stapled, run the following command.

~~~sh
python3 scripts/release-unified.py --team-id "$APPLE_TEAM_ID"
~~~

Only the release owner should use the next command, after authorizing submission to Apple and configuring the named notarytool keychain profile. This uploads only the staged, signed unified app for notarization and staples the accepted ticket to the staged copy.

~~~sh
python3 scripts/release-unified.py --team-id "$APPLE_TEAM_ID" --notarize --profile "$NOTARY_PROFILE"
~~~

The packager creates `dist/ai-meeting-notes-X.Y.Z-arm64-unified.zip` or the corresponding `x86_64` file, plus a SHA-256 sidecar. It checks the packaged archive using the updater’s own extraction and signature checks. It never installs the app or publishes a release. Attach the ZIP with its exact filename to the corresponding stable GitHub release.

## Offline validation

~~~sh
python3 -m unittest discover -s tests -p 'test_unified_update.py' -v
~~~

The tests use synthetic file trees, simulated signatures and network responses, plus a Darwin directory exchange on two temporary text folders. No installed app is read, launched or replaced. A real release still needs a signed, notarized two-version upgrade and rollback test in a disposable Mac account.

# Mac release checklist

For the unified application and in-app updates, follow [Updating the unified Mac app](update-unified.md). The procedure below covers only the standalone recorder bundled with plugin source.

The release helper packages a clean, committed plugin and an already signed recorder. It leaves normal source-only ZIP builds alone. It does not install a release or upload it to GitHub. Build in a separate clean checkout on a release Mac, away from any installed recorder. Never copy a personal plugin cache, meeting data or signing key into a release.

## Prepare the candidate

1. Review the exact commit, permissions and privacy notices. Bump the version in both plugin manifests and the native Info.plist generator together. Confirm the destination configuration contains no personal page ID. Commit all release sources and run the unit suite and build-only checks.
2. Build on the target architecture using the exact full Developer ID Application identity from the release keychain. Provide its full display name beginning with `Developer ID Application: ` so the release-specific signing options are applied. A certificate hash or Apple Development identity does not select that path.

   ```sh
   MEETING_NOTES_SIGNING_IDENTITY='Developer ID Application: Your Organization (ABCDE12345)' \
     ./script/build_and_run.sh --build-only
   ```

3. Confirm `plugins/ai-meeting-notes/bin/MeetingRecorder.app` was built from the same reviewed sources. A shared version number alone cannot prove which sources built the executable. The Developer ID build enables Hardened Runtime, a secure timestamp and the microphone entitlement. Keep the bundle identifier and signer stable across updates. A signed app still needs user-granted microphone, system audio, and meeting detection permissions. Review [Apple's notarization prerequisites](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution).

## Check the local archive

Run `scripts/release-mac.sh --team-id "$APPLE_TEAM_ID"` for a local signed test ZIP. It refuses ad hoc signatures, the wrong team or identifier, a missing secure timestamp, absent runtime protection, missing audio input, debug access, mismatched versions, or a dirty plugin checkout. It exports committed source and the license, copies in the app, expands the resulting ZIP for signature checks, and writes a SHA-256 checksum alongside the final archive in `dist/`. It will not overwrite a prior artifact. A signed-only package has no notarization guarantee.

## Optional Apple submission

Only the release owner should run this after approving the upload and configuring a dedicated notarytool keychain profile in Xcode.

```sh
scripts/release-mac.sh --team-id "$APPLE_TEAM_ID" --notarize --profile "$NOTARY_PROFILE"
```

Both options are required. This uploads only a staged app ZIP to Apple. On acceptance, the script staples a ticket to the staged app, packages it with the plugin, then verifies the extracted signature, ticket and Gatekeeper assessment. Review the submission log for warnings and resolve them before distribution. See [Apple's custom workflow](https://developer.apple.com/documentation/security/customizing-the-notarization-workflow).

The signature and ticket cover the native app. The Python server, scripts and other plugin files are outside that trust boundary. The adjacent checksum detects corruption but cannot authenticate a release by itself. Sign the full release manifest with an independently pinned distribution key before adding unattended delivery. The plugin still needs its documented Python, transcription and Codex dependencies.

## Delivering the standalone plugin

- Test clean installs, existing installs, permission continuity, offline recovery, rollback and an explicitly authorized recording on a separate Mac before publication. Never start capture in a build or automated test.
- Keep this archive on the manual release path. The unified app accepts only its own sealed, signed and notarized application package.
- Defer updates while capture, transcription or publication is active. Stage on the destination volume, preserve cache and receipts, then atomically swap after the user approves. Verify the restarted detector and library and roll back if launch fails. A release check alone should never modify an installed app.

# Set up AI Meeting Notes on Mac

The Mac app combines the dashboard, recorder, processing worker and Meetings library. **Meetings in Spaces** is the published library. Your Mac keeps a recovery cache for playback, retrying failed steps and working offline.

## Build and check one app

Use macOS 15 or newer. Install the Swift command line tools, Python 3.11 or newer for the test suite, FFmpeg with ffprobe, and Whisper or MLX Whisper. Sign in to the Codex CLI and connect Pages for drafting and publication. See the [local engine guide](../README.md#optional-apple-silicon-acceleration) for the Apple Silicon model location.

~~~sh
./script/build_and_run.sh --build-only
python3 -B scripts/verify-unified.py
python3 -B scripts/install-unified.py
~~~

These commands build the workspace app, test an isolated transcript import and check installation readiness. They leave the installed app in place. If the installation reports a **local ad hoc** signature, changing recorder code can invalidate existing macOS privacy grants. For continuity across releases, build the app and its helper with the same Developer ID. See [signed updates](update-unified.md).

### When you choose to install

Finish any active meetings and processing first. Turn off meeting detection, close the helper's windows and quit the app. If an older plugin continues running, restart Codex after installation to load its new entry point. Keep only one Applications location.

- Use `python3 -B scripts/install-unified.py --install` for a certificate-signed build. The default location is `/Applications/AI Meeting Notes.app`. Use `--user` consistently if the existing app is in `~/Applications` instead.
- For a personal development build, add `--allow-adhoc` only if you accept that macOS may need fresh authorization. This build does not qualify for signed automatic updates.
- The installer checks for an active helper, duplicate location, identity change and modified plugin configuration. It archives a prior installation under `~/Library/Application Support/AI Meeting Notes/Install backups/`. If the matching local Codex plugin is installed, the installer pins its launch script to the application. Backups are ZIP files and do not add Dock icons.
- Open **AI Meeting Notes** in Applications. **Settings → Recording access → Show recorder in Finder** should reveal the helper under `Contents/Helpers` inside this application. The recording controls and independent Stop button belong to the same installation.

## First meeting

1. Press **⌘,** and open **Getting started**. Check free space and the detected local transcription engine. You can choose whether to start on Home. The optional **⌥⇧⌘R** shortcut brings up recording controls while the app runs.
2. Open **Recording access → Check access** and choose the microphone. For online meetings, the app also needs permission for system audio. Optional meeting detection uses Accessibility to recognize call controls. Use [the sound test](capture.md) when you are ready to access the inputs. Opening the test alone never starts it.
3. In **Meeting notes**, paste your existing Meetings parent link and select **Verify & connect**. The app checks Pages for write access. If you need a new parent, ask Codex to create your Meetings page first. Keep the previous parent available if any older publication needs recovery.
4. Choose General, Client meeting, Operations, One-on-one, Brainstorm or Custom. Custom writing guidance accepts up to 2,000 characters. Enter personal vocabulary as one short name or term per line, up to 100 terms and 800 total characters including separators. Keep passwords and secrets out of these fields.
5. For a review step, enable **Review notes before publishing**. You can also set this for an individual meeting before recording. The transcript still goes to Codex for drafting. The draft, recording and transcript wait for your approval before going into Spaces.
6. Use **⌘N** for recording controls. Check the title, mode and preferences. Confirm everyone agrees before you start. With **Online**, audio from other apps on the Mac is included. The floating indicator, menu and main controls can stop recording independently of chat.

## After Stop

Press **⌘2** for **Sync Center**. Check the meeting date and the status.

| Status | What to do |
| --- | --- |
| Transcribing, Writing notes or Publishing | Wait for processing. The local audio is already saved. |
| Ready for review | Check the draft and cited passages. Request revisions or approve the exact version and destination. |
| Check Spaces | Review the existing link and use **Check in Spaces**. This reads the original page and attachment metadata without uploading again. |
| Different Meetings page | Reconnect the original parent before retrying. Existing receipts follow their original page. |
| Partial capture | Listen to recovered audio. Choose **Recover** only if the audio is usable. An online meeting needs both tracks. |
| Verified in Spaces | Open the dated page to see the published content and any later edits. A successful metadata check alone cannot confirm playback. |

[Meeting tools](meeting-tools.md) covers follow-up drafts, chapter playback, speakers, series, exports and citing sources from Spaces. To connect mobile devices, see [iPhone and Watch](../ios/README.md). Use a dedicated private exchange folder. A person with access to the folder could read shared material or submit audio.

## Privacy and recovery

**Privacy & storage** provides three independent settings.

- **Encrypted cache** uses a password-protected disk image. Finish processing, turn off detection, clear any unsaved recording setup, close Meetings and wait for sync. Choose a passphrase of at least 12 characters and keep a secure copy. The app checks copied files and leaves the original unencrypted cache under the backup name displayed after migration. Confirm you can unlock the new cache and read your meetings, then protect the backup separately. Losing the password can make the encrypted copy inaccessible. Use **Lock cache** to unmount it. Unlock before using the recorder or plugin again.
- **Local audio retention** defaults to keeping local audio. With a period selected, use **Check in Spaces** after that period has passed. A successful check must be less than a day old when the app runs its idle cleanup. A failed check, pending review, changed destination, partial capture or stale revisions prevent cleanup. Eligible audio is removed from the local cache, including local playback files and prepared MP3s. Notes, transcripts, receipts, backups, external originals, phone files and Spaces copies remain.
- **Speaker estimates** stay local. Save reusable voice profiles only with permission. **Forget all remembered voices** removes the profiles while retaining names already applied to transcripts.

For a full storage boundary and optional account connections, see [Privacy](../PRIVACY.md).

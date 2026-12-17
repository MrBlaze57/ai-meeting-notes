# Recording on Mac

Open **Record a meeting…** in the microphone menu, or use **Prepare recording** from an upcoming event to fill in its title. Choose a microphone and mode. **Online** includes your microphone and sound from all Mac apps. **In person** uses only your microphone. Confirm everyone agrees to recording before choosing **Record** or accepting a detection prompt.

Setup shows microphone authorization, the Mac screen capture permission check for online mode, and available space when reported by macOS. These checks cannot guarantee live audio. If the selected microphone is disconnected, choose another input or the system default. The recorder remembers this choice for future recordings.

Choose **Check recording access…** in the microphone menu before a call. This reads the running app’s permission status without requesting access or starting a recording. If macOS blocks Mac audio despite an enabled switch after an update, use **Show App in Finder** to locate the running copy and **Open Privacy Settings** to find Screen & System Audio Recording. Remove only the stale MeetingRecorder entry, add the app you located, then quit and reopen the recorder. Check again before recording. In-person mode only needs the microphone.

## During a meeting

Use the floating controls or the active recording’s menu bar icon. Keyboard shortcuts apply when the recording app has focus.

| Action | Shortcut | What happens |
|---|---|---|
| Pause or resume | ⌘⇧P | Incoming audio is discarded while paused. Inputs stay connected and macOS may still show its privacy indicators. The elapsed timer and captions pause. |
| Bookmark | ⌘⇧B | Marks the current playback time. Open the playback speed menu in Meetings to jump back. Bookmarks stay on this Mac. |
| Stop and save | ⌘⇧S | Ends capture, including during a pause, and starts the existing transcription, notes and Spaces workflow. |

Pauses are omitted from the saved audio and bookmark timeline. The recording time limit still includes pauses. **Stop** remains available on the floating panel while other apps have focus.

### Live captions

Choose **Show recording controls** from the recording menu and click **Live captions**. This optional preview uses on-device Apple Speech recognition and requires permission and a supported system language. It previews Mac audio for online meetings or microphone audio for in-person meetings. Captions can lag or drop samples under load. They are temporary and do not replace the final local Whisper transcript. If unavailable, recording can continue. After Stop, the usual workflow sends the transcript to Codex and uploads meeting materials to Spaces.

### Warnings and recovery

- The floating meter shows microphone activity and, in online mode, Mac audio separately. The menu bar identifies any input quiet for 20 seconds. Silence alone does not prove a failure.
- When free space is reported, recording cannot start below 256 MiB. The recorder rechecks every 15 seconds, warns below 256 MiB, and stops below 64 MiB to protect captured audio. Free space and choose **Retry save** if sufficient audio was retained.
- With automatic detection enabled, the recorder can suggest stopping after two positive online call observations followed by at least three misses over 30 seconds. A minimized or inaccessible window can cause a false prompt. Close the controls to continue or choose **Stop recording** to save. Call disappearance alone never stops or starts capture.

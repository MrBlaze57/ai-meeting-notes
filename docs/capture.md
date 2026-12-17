# Recording on Mac

Open **Recording controls** in AI Meeting Notes, choose **Record a meeting…** from the microphone menu, or choose **Prepare recording** on a calendar event. Confirm everyone agrees to recording. Choose **Online** for your microphone and sound from all Mac apps or **In person** for the microphone alone. No video or screen images are saved.

## Check sound before joining

1. Open **Settings → Recording access** to check permissions and select a microphone. The menu command **Check recording access…** also shows the recorder’s current permission state and available storage. Opening these controls never starts a test.
2. Choose **Open sound test…** in Settings or **Test recording sound…** in the microphone menu. Select a mode and microphone, then click **Start 10-second test**. macOS may ask for microphone access and, in online mode, Screen & System Audio Recording. You can stop the test at any time or close its window.
3. Speak a few words. For an online test, also play sound in another app. Look for **Sound detected** on both inputs. **Connected, quiet** means buffers arrived without an audible signal. **No audio data** means the input didn’t deliver samples. Check the connection, selected input and permissions before trying again.

The check uses the recording audio paths with temporary level meters. It saves no audio, creates no meeting, and never starts transcription or publication. Its microphone selection is remembered for future recordings. A successful test only confirms the inputs worked during the check.

If macOS blocks Mac audio despite an enabled switch after an update, use **Show App in Finder** to locate the running recorder and **Open Privacy Settings** to find Screen & System Audio Recording. Check that the permission belongs to the correct copy. A signed update from the same developer can preserve the app’s identity. macOS controls access decisions and may still require approval.

## Start and save

Choose a note template and, if desired, **Review notes before publishing to Spaces**. Custom writing guidance must first be configured in Settings. The same options appear when meeting detection offers to record a call. Click **Record** or **Start recording** to begin. Detection alone never starts audio.

Use the draggable panel or the recording menu while other apps have focus. Keyboard shortcuts apply when the recorder has focus.

| Action | Shortcut | What happens |
|---|---|---|
| Pause or resume | ⌘⇧P | Incoming audio is discarded while paused. Audio inputs stay connected and macOS may still show its privacy indicators. The elapsed timer and captions pause. |
| Bookmark | ⌘⇧B | Marks the current playback time. Find bookmarks in the playback speed menu in Meetings. Bookmarks stay on this Mac. |
| Stop and save | ⌘⇧S | Stops audio, closes and checks the files, then starts processing. No additional command to Codex is needed. |

Pauses are omitted from saved audio and bookmark times. The recording time limit still includes pauses. **Stop** remains available on the panel during a pause.

After Stop, Whisper prepares the transcript locally. Codex receives the transcript to draft notes. By default the app publishes notes, transcript and audio to Meetings in Spaces. With review enabled, choose **Review notes** to open Sync Center. Publication waits for approval of the current draft and destination. You can request a revision before approving.

### Live captions

Choose **Show recording controls** in the recording menu and click **Live captions**. This optional preview uses on-device Apple Speech recognition and needs permission and a supported system language. It previews Mac audio for online meetings or microphone audio for in-person meetings. Captions can lag or drop samples under load. They’re temporary. The final transcript is prepared after Stop.

## If an input stops working

- The floating panel shows microphone activity and, online, a separate Mac audio meter. The menu bar identifies any input quiet for 20 seconds. A quiet meeting can produce this warning.
- If the selected microphone disconnects, the device configuration changes or the microphone stops supplying samples for five seconds, the app shows **Mic lost** and opens the recording controls. Select a connected microphone and choose **Use input**. The recorder remembers that choice. Online Mac audio continues independently while you switch. You can also switch proactively from **Show recording controls**.
- Sound spoken while a microphone is unavailable cannot be recovered. When new samples arrive, the recorder aligns the tracks and marks the gap in the recording receipt. If the microphone is still missing when you stop, inspect the partial recording before retrying.
- With automatic detection enabled, the recorder can suggest stopping after two positive call observations followed by at least three misses over 30 seconds. A minimized or inaccessible window can cause a false prompt. Close the controls to continue or stop to save. Disappearing call controls alone never stop or start capture.

## Interrupted recordings

The recorder closes and checks a separate CAF for each audio source after the first three seconds and roughly every ten seconds thereafter, as well as at pauses and input changes. The files in `microphone.segments` and `system.segments` carry their saved start times. Stop joins them into the existing `microphone.caf` and `system.caf` files off the main thread. The recorder checks the final frame counts and commits `recorder.json` before removing completed segments. A long meeting temporarily needs space for both segments and assembled tracks.

When free storage is reported, recording cannot start below 256 MiB. During capture the recorder rechecks every 15 seconds, allowing for final assembly. It warns below 256 MiB of remaining headroom and stops below 64 MiB to protect existing audio. Free storage before trying **Retry save**.

After an interruption, reopen the app and check **Meetings → Sync Center**. Recovery reads available segments without opening audio inputs. A damaged final segment may be unavailable. Keep the recovery folder intact and listen to the recovered audio before selecting **Recover**. Interrupted recordings require explicit review and retry. An online meeting missing either required track cannot be published as complete. A saved local recording or transcript alone does not confirm Spaces publication.

# AI Meeting Notes for iPhone

This is an iOS 17+ SwiftUI companion. It uses the microphone for in-person meetings and keeps an independent working library on the iPhone. Spaces remains the canonical published library. This source target is separate from the ChatGPT transcript plugin.

## Build

Open `MeetingNotes.xcodeproj` in full Xcode with the iOS SDK. Choose the shared **MeetingNotes** scheme and an iPhone simulator. For a physical device, select your signing team, choose a unique bundle identifier if needed, then select your paired iPhone. TestFlight distribution requires a separate archive and App Store Connect submission.

Run `./ios/validate.sh` from the repository root on macOS. This checks project membership, microphone usage text, Swift parsing, file imports and persistence with synthetic inputs. If an iOS Simulator SDK is present it also performs an unsigned build. It never launches the app or records audio. Sandboxes that block macOS file coordination may prevent the import fixture from running.

## Record and review

- Choose **Record in person**, get consent, optionally enter a title and tap **Start recording**. That final tap requests microphone permission. Watch the level meter and elapsed time. **Stop and save** ends capture and opens the local meeting.
- Keep the app in the foreground. Locking the device, switching apps or an audio interruption stops the recording. This build does not capture other apps' calls. Interrupted meetings can retain partial audio. Check playback before relying on a recovered item. A recording terminated before file finalization may be unplayable.
- To import a Voice Memo, share it to **Save to Files** first, then use the import button and **Recording or Voice Memo**. Audio imports accept M4A, MP3, WAV, AAC, CAF, AIFF and FLAC. Playback depends on the codec supported on the device.
- Import UTF-8 TXT or Markdown up to 10 MiB as notes or a transcript, either as a new meeting or from an existing meeting's empty tab. Search across local titles and documents. Use **Edit meeting** to correct the date of imported files, change the title or edit local notes.
- **Action items** lists Markdown lines beginning with `- [ ] ` or `- [x] `. Tap a task to change the checkbox in local notes. Owner and due information from Mac Markdown stays in the task text. No task updates are sent to remote services.
- **Delete local copy** removes that meeting and audio from app storage after confirmation. It does not change original imports or published pages. App storage may be included in normal device backups. Export important recordings before deleting the app.

## Mac and Spaces handoff

1. From a meeting, choose **Share audio** and AirDrop the file to your Mac, or save it to a folder you can access on the Mac. Only the chosen audio file travels. Meeting title, date and local notes stay on the phone.
2. On the updated Mac, choose **Meeting tools → Sync Center → Import…**. Choose the M4A or other supported file, review the new meeting and start processing separately. You can also ask Codex to import that file with its actual title and meeting date and publish it to Meetings. Verify the resulting page, transcript and attachments before removing the iPhone copy.
3. In the iPhone app, tap the link icon and paste your Meetings parent page URL. **Meetings in Spaces** opens the saved link in ChatGPT or a browser with your own account. For an offline copy, save available attachments to Files and import them. You can import the Mac's notes Markdown and transcript into an audio meeting's empty tabs.
4. **Ask in ChatGPT** on a transcript copies an optional question or a notes prompt. You decide whether to open ChatGPT and attach the transcript. Only the prompt goes to the clipboard.

The app does not automatically upload files, transcribe on device, call an AI backend, or synchronize with Spaces. The link and share sheet provide explicit handoffs. No ChatGPT or Codex credentials are bundled.

## Validation still needed on iPhone

Check Dynamic Type and VoiceOver, microphone refusal and retry, Stop, a phone-call interruption, device lock, playback and seeking, Files imports, task persistence, sharing to a Mac, and opening the intended private Spaces page in a signed-in session. Use synthetic fixtures for build checks. Any real recording requires separate authorization and participant consent.

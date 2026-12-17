# AI Meeting Notes for iPhone and Apple Watch

The native companion includes an iOS 17+ app, a Live Activity extension and a watchOS 10+ app. You can record in-person conversations, listen to saved audio, and send selected meetings to your Mac for transcription and publication. **Meetings in Codex Spaces** remains the published library. The separate ChatGPT transcript plugin works with supplied text.

## Build

1. Use full Xcode with iOS and watchOS platform support. Open `MeetingNotes.xcodeproj` and select the shared **MeetingNotes** scheme. The phone target builds and embeds **RecordingActivity** and **MeetingWatch**.
2. For a physical device, set a development team for all three targets. Set the project’s **MEETING_PHONE_ID** to an identifier registered to your team for Debug and Release. The companion and widget derive their identifiers from it. Select your paired iPhone to build and run. Install the companion from the Watch app if automatic installation is off.
3. Run `./ios/validate.sh` on macOS. It checks the project, embedded products and source membership, parses the Swift targets, and runs isolated synthetic fixtures. Recent macOS SDKs also support a widget type check and executable App Intents tests. When both simulator SDKs are available it performs an unsigned build and checks the embedded executables. macOS file coordination must be available for the folder tests. A skipped simulator build leaves platform compilation unverified.

Building and testing do not launch the app, record audio, use a real syncing provider or publish meetings. TestFlight and App Store distribution require separate signed archives and submissions.

## Record on iPhone

Choose **Record in person**, get everyone’s consent, and optionally enter a title. Review the Mac transfer options before you tap **Start recording**. This is the only action that begins microphone capture on the phone. The app uses [background audio](https://developer.apple.com/documentation/avfaudio/avaudiosession/category-swift.struct/record) so you can lock the phone or switch apps while recording. Calls and other audio interruptions can still stop capture. This app records the microphone only. It does not capture audio directly from other apps’ calls.

- **Stop and save** ends capture on the phone immediately. The receipt and audio are saved locally before any transfer. A missing permission, an interruption or a failed save never starts another recording.
- **Bookmark** stores an elapsed time on this iPhone. Under **Listen**, tap a bookmark to jump to the moment and play.
- Live Activities show elapsed time and **Bookmark** and **Stop** controls on the Lock Screen and expanded Dynamic Island where supported. They omit meeting titles and content. The device must be [authenticated for interactive controls](https://developer.apple.com/documentation/widgetkit/adding-interactivity-to-widgets-and-live-activities). If Live Activities are disabled or dismissed, open the app to stop.
- Siri and Shortcuts offer **Prepare recording** and **Stop recording**. Try “Prepare a recording in AI Meeting Notes” or “Stop recording in AI Meeting Notes.” Preparing opens the consent screen. The Stop shortcut acts on the current iPhone recording.
- Speech is stored in mono 16 kHz PCM CAF files, approximately 115 MB per hour. An incomplete meeting is labeled **Recording interrupted**. Check any available audio before sharing it manually. A terminated app, depleted storage or a damaged file can still leave gaps or unplayable audio.

## Connect a Mac

1. Create a dedicated **private** folder accessible on both devices, such as a folder in your own iCloud Drive. On iPhone choose **Mac transfer → Choose private folder** and select it in Files. On one Mac, choose that same directory in **Settings → iPhone** and save your choices. Use a separate folder for each Mac. Never use a group folder. Anyone with access could read or modify meeting data or add requests.
2. On the Mac, choose **Automatically process and publish**, **Return notes and transcripts to iPhone** or **Share verified titles, dates and links** as needed. These are separate choices. Processing can send meeting content to Codex and publish it to Spaces. **Review before publishing** holds publication for your decision on the Mac. Processing and note generation can still run before review.
3. On iPhone, **Send new recordings after Stop** is off initially. Enable it for future iPhone captures or choose **Send to Mac after Stop** for one meeting. Each recording has its own review choice. Automatic transfers include only audio, title, date and transfer metadata. **Include new Watch arrivals** is a second opt-in for forwarding complete recordings from the watch.
4. To send an existing saved meeting, choose **Send to Mac** from its details. **Include my notes** is off by default. If included, personal notes become a separate Mac draft. Edits made later on iPhone remain on iPhone.
5. Reopen the phone app when online or pull down to refresh. The local queue survives restarts. The app retries on launch, on return to the foreground, and about once a minute while open. iOS may suspend work once recording ends. The Mac must be running with the same folder available for processing. **Waiting for Mac** means a request was placed in Files. **Review on Mac** requires action in Sync Center. **Published in Spaces** reflects the Mac’s returned publication receipt. Pull to refresh to read later status checks.
6. **Open in Spaces** opens the canonical meeting page using your account. If the Mac returned documents, empty tabs display those copies. Existing notes and transcripts remain intact. Use **Options → Show copy from Mac** to inspect the returned version separately. Changes made directly in Spaces are best read on the page.

**Published meetings** displays up to 1,000 recent titles, dates and links when history export is enabled on the Mac. The list reflects the Mac’s verified publication records. Use **Connections → Spaces link** to add the full Meetings parent page, including pages absent from this Mac. The companion stores no Codex or ChatGPT credentials.

**Disconnect folder** stops future transfers through that connection. Reconnecting requires a deliberate resend for prior queued meetings. Check the Mac first to avoid a duplicate. Disconnecting, turning off an export, or deleting a phone copy leaves existing files in Files, on other devices and in Spaces. Delete old exchange files separately after verifying publication and keeping any needed originals. Device backups can include local meeting data.

## Record on Apple Watch

Open **Meetings** on your watch. Ask for consent, check **Send to iPhone**, and tap **Start recording**. The watch uses its own microphone and saves an M4A locally. Tap **Stop and save** on the watch. The phone shortcut controls only the phone.

**Send to iPhone** is initially enabled. Switch it off before starting to keep the recording on the watch. [WatchConnectivity](https://developer.apple.com/documentation/watchconnectivity/wcsession/transferfile(_:metadata:)) queues the file for the paired iPhone, including while the phone is temporarily out of reach. **Awaiting iPhone** means the watch is waiting for a matching import receipt. **On iPhone** confirms a file import. Open the phone app to check playback before deleting your watch copy. Select a saved watch item to retry a transfer manually. Interrupted recordings are held for manual inspection and never forwarded automatically to the Mac.

## Import, review and share

- Save a Voice Memo to Files, then import **Recording or Voice Memo**. Formats include M4A, MP3, WAV, AAC, CAF, AIFF and FLAC. Playback depends on available codecs. Use **Edit meeting** to correct the title or date before sending.
- Import UTF-8 TXT or Markdown up to 10 MiB as notes or a transcript. Search titles, documents and returned meeting text. **Action items** reads Markdown checkboxes. Toggling a task changes the local working copy.
- **Share audio** supports AirDrop and Files if you prefer manual transfer. On the Mac use **Sync Center → Import**. **Ask in ChatGPT** copies a prompt, then you choose whether to attach the transcript in ChatGPT.
- **Delete local copy** removes that meeting’s documents, recording and local queue entry from the iPhone. Confirm another copy is available first.

## Exchange format

The v1 protocol uses lowercase UUIDs and a SHA-256 digest. A complete request appears under `incoming/<uuid>/` with `audio.<extension>` and `request.json`. The manifest contains `version`, `id`, `title`, `date` (ISO 8601), `audio`, `bytes`, `sha256`, `notes` and `review`. Limits are 2 GiB of audio, 200 single-line title characters and 128 KiB of included UTF-8 notes.

The Mac returns `results/<uuid>.json` with `version`, `id`, `sha256` and `status`. Possible states are `imported`, `processing`, `review`, `published` and `error`. A published result requires a canonical HTTPS ChatGPT Spaces page URL. Notes, transcript and message are optional. The result limit is 24 MiB. Optional `results/history.json` contains version 1 and a `meetings` array with `title`, `date` and `url`. The history limit is 2 MiB. Checksums detect transfer corruption. Only a trusted folder can protect against a person replacing both data and checksum.

## Device validation still required

With separate recording authorization and consent, verify microphone denial and retry, long capture through screen lock, Siri and Dynamic Island controls, phone-call interruption, accessibility, watch transfer while disconnected, and playback on real devices. Check a private provider round trip with both devices offline and online, then confirm the intended signed-in Spaces page, notes, transcript and playable attachments. Synthetic test results alone cannot establish those outcomes.

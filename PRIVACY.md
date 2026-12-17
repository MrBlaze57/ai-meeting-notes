# Privacy

Effective September 30, 2026. Publisher: John Hernandez.

AI Meeting Notes has two editions. The public transcript plugin contains instructions executed by ChatGPT or Codex. It has no publisher-operated server, analytics, advertising, or independent collection of your transcripts. Pasted text and uploaded files are processed by the OpenAI host under your account's applicable terms, privacy policy, and data controls.

The Mac app opens audio inputs only when you start a recording or a sound test. Online capture includes the microphone and audio from all Mac apps. In-person capture uses the microphone. The sound test uses live levels and saves no meeting. The app saves no screen images or video. Optional meeting detection reads accessible call controls and window titles on your Mac without saving UI snapshots or browser history. The optional global shortcut opens recording controls without monitoring typed text.

Recordings, transcripts, settings, processing logs, and publication receipts are stored in a private local cache. The default is `~/Library/Application Support/AI Meeting Notes/cache`; `MEETING_NOTES_HOME` can select another location. Whisper transcription runs locally. Its dependencies or model downloads may contact their own providers.

For automatic notes and Spaces publication, the Mac companion sends the transcript through your signed-in Codex CLI and uploads notes, full transcripts, and recordings through your connected Pages account. The publisher does not receive them. Spaces is your canonical meeting library. The transcript plugin saves there only when requested and when the host exposes the needed Pages capabilities. It does not alter sharing.

By default the Mac keeps its recovery cache. Optional audio retention removes eligible local media only after the chosen interval and a fresh, successful Spaces check. Removing local audio ends local playback. Notes, transcripts, receipts, source files outside the cache and published Pages remain. Manage sharing, deletion and attachments in your OpenAI account. The public repository and release ZIPs exclude user recordings, transcripts, destination IDs and credentials.

Optional encryption moves the working cache into a password-protected macOS disk image. The original **unencrypted backup** stays in place under a different name for recovery. Verify the new cache and secure that backup separately. The app does not store or recover your passphrase. Lock the cache to unmount it. Open files and active work can prevent locking. Encryption does not cover other backups, exports, clipboard data, interface preferences, files exchanged with other devices, external tools' data or copies in Spaces.

## Meeting assistant preview

Mac search, favorites, speaker labels, drafts, tasks and bookmarks use local files. Choosing **Copy & open Spaces** puts your draft on the system clipboard. Pausing discards incoming samples while audio inputs remain connected. Optional Apple Speech captions require on-device recognition. The app does not save caption text as the meeting transcript.

**Ask AI** sends your question and relevant local meeting excerpts, titles and dates to Codex for local searches. The Spaces scope lets Codex read meeting Pages through the connected account. Check quotations and source links before relying on an answer. **Import** copies a selected file to the recovery cache. Manual imports wait for you to choose processing. The review option sends transcripts and drafting instructions to Codex to generate notes and holds Spaces publication for approval.

Custom writing guidance and revision requests accompany the notes request. Vocabulary is passed to the local transcription command and may appear in local process arguments. Avoid secrets. Optional speaker suggestions use local acoustic features. Verify each suggested match. Saving a reusable voice profile requires a separate choice. Get permission before using this feature. Forgetting a profile leaves previous labels in place. Draft emails stay local unless you copy or send them yourself. Exports create separate files in the location you choose.

Calendar access is optional. **Connect Calendar** reads events for the coming week from calendars on this Mac, including titles, participants and event URLs. The app can prefill a recording title. **Add to Reminders** requests access and saves a separate copy of an action in your default list after confirmation. Calendar and Reminders may sync through your configured accounts. Release checks contact GitHub for public version metadata, manually or by opt-in daily check. They send no meeting contents.

The native iPhone and Watch previews use their microphones only after you start a recording. The phone can continue recording while locked. Its Live Activity shows elapsed time and controls without the meeting title. Watch recordings are sent to the paired iPhone by default. You can disable this before starting. The phone stores recordings, imports, notes, transcripts, task state and meeting links locally. Device backups may include these files.

Phone-to-Mac transfer is optional. It sends audio, a title, date and transfer information through a private folder you choose, typically in iCloud Drive. You can include a private draft with manual transfers. Anyone with access to that folder could read shared data or submit audio. Automatic processing on the Mac can send imported material to Codex and publish to Spaces. Returning transcripts and notes and sharing a history of published titles, dates and links are separate settings. Disconnecting or deleting a local meeting does not delete exchanged files, backups, other device copies or Spaces content. See the [device guide](ios/README.md) before connecting.

For support, use [GitHub issues](https://github.com/MrBlaze57/ai-meeting-notes/issues). Do not include private transcripts, recordings, credentials, or personal information in a public issue. This notice describes this project's handling; OpenAI and dependency providers govern their own services.

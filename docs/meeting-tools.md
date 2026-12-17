# Meetings on Mac

Open **Home** for an overview or **Meetings** for the reader. The dashboard, library, calendar, tasks, Ask AI and Sync Center share one window. The menu at the top switches views even with the sidebar hidden. The back button beside a meeting returns to the previous view. **Back to Recorder** and **⌘[** return to recording controls when opened from the main app.

| Shortcut | Action |
| --- | --- |
| ⌘1 | Open the dashboard from the main app |
| ⌘2 | Open Sync Center from the main app |
| ⇧⌘M | Open Meetings |
| ⌘N | Return to recording controls from the main app |
| ⌘K | Return to Home |
| ⌥⌘S | Show or hide the sidebar |
| ⌘F | Open the local meeting search |
| ⌘R | Refresh the current data |
| ⇧⌘E | Export the selected meeting |

## Home and display

Use **Customize Home** to set a greeting name and choose which widgets appear. Click a count to see open tasks, overdue tasks or meetings awaiting review or verification. **Record…** opens setup for confirmation. **Import…** copies a local file into the processing cache. Both actions are available with every widget hidden.

Use **Display settings** for color scheme, accent, reading size, compact layout and animations. The app respects Reduce Motion. In the main app, use **Settings → Getting started** to choose whether to open on the dashboard. Update preferences are also in Settings. The standalone recorder can check GitHub release versions on demand or once a day when opening Meetings, if enabled.

## Upcoming meetings

**Connect Calendar** requests access when clicked. Once connected, the app shows timed events from calendars synced to this Mac, including Exchange or Google calendars if configured. **Disconnect** stops displaying events. To revoke macOS access, use System Settings. The app lists invitees when available, which cannot confirm attendance.

- **Prepare** or **Prepare brief** groups prior local meetings by title or a shared series name. Use **Prior meeting** to link an event with a differently named series for this brief. Check the history before relying on the match.
- **Join** appears for supported HTTPS event links from Teams, Google Meet and Zoom. Links in freeform event text are ignored.
- **Prepare recording…** opens setup with a suggested title. Confirm consent, title, microphone and mode before selecting Record. See [recording controls](capture.md).

## Read and listen

**Meetings** searches titles, dates, notes, transcripts, local drafts, saved speaker names, folders and tags on this Mac. Star meetings or organize them using the meeting menu. Unavailable local recordings and later edits to a published Page may still be available in Spaces. The **Meetings in Spaces** link opens the canonical library.

Select a time beside a note or an Insights entry to play from the cited passage. Untimed sources jump to the matching transcript segment. In **Transcript**, click a timestamp to seek and use **Follow** to keep the current passage in view. Playback speed, 15-second skips and recording bookmarks are in the playback menu.

### Insights

- **Chapters** links discussion topics to their earliest cited passages. Key moments include summaries, decisions, actions, questions and uncertainties grounded in current notes.
- **Follow-up** builds an email draft from the meeting date, summary, commitments and decisions. **Edit** saves an independent copy on this Mac. If the underlying notes change, compare the saved and current versions. Clear the saved text to return to the generated draft. **Copy** copies the text to the clipboard. Nothing is sent.
- **Series** shows recurring commitments, progress, decisions, questions and suggested agenda items from matching local notes. Repeated actions are grouped by task wording and owner, with the latest matching status taking precedence. Past questions can remain until you confirm their outcome. **Edit series** assigns a local name to this meeting. Give related meetings the same name to group them, or choose **Use meeting title** to reset.
- **Speakers** offers opt-in voice grouping for processed, timed audio. Review the samples before applying names. Similar voices and overlapping speech can lead to incorrect groups. The app saves a reusable voice profile only when you choose **Remember this voice**. Obtain permission first. **Forget saved voice** removes the profile from future suggestions while retaining saved meeting labels. The person button on a transcript segment overrides the group label for that segment and revision. Estimated **Microphone** and **Mac audio** source labels remain available for two-track recordings.

### Drafts and exports

**Create local draft** or **Edit local draft** keeps private notes separate from generated notes and your Page in Spaces. For published meetings, **Copy & open Spaces** copies the draft and opens the Page for manual merging. Review edits already made in Spaces before pasting.

Select **Export meeting** to save PDF, Word (.docx) or Markdown (.md). Choose notes, the full transcript, or a personal draft. Include saved speaker names explicitly if desired. Exports contain text from this Mac. Audio stays separate. Save outside the meeting cache to keep worker files and publication receipts intact.

## Follow up and ask

**Action Items** shows commitments supported by the current notes. Click the meeting to inspect the source. Completion and priority stay on this Mac and are keyed to the notes revision. Regenerating notes may replace the list. Owners and deadlines remain unknown when omitted. A reminder is an independent copy in the default Reminders list, with an optional 9 AM alert on a future due date.

**Ask AI** offers three scopes.

- **Selected meeting** sends your question and selected transcript excerpts to Codex.
- **All local transcripts** searches the processing cache across meetings. Local results rank passages by keyword overlap, nearby matches, recency and evidence in notes. Up to 300 excerpts fit within a 55,000-character budget.
- **Meetings in Spaces** asks Codex to search the configured Meetings page and linked meeting pages through the Pages connection. Follow citations to inspect the source Pages. This can find remote-only notes and edits made directly in Spaces.

A selection notice indicates partial coverage. Check the cited passages before relying on an answer. Searches can miss information outside the reviewed excerpts or Pages.

## Review, verification and recovery

**Sync Center** shows the last known publication status, including meetings that need review or recovery. Filter by title, date or status. A local transcript alone does not establish publication.

Use **Settings → Meeting notes → Review notes before publishing** to require approval for future meetings. With automatic publishing enabled, Stop starts transcription, notes and publication without a separate message to Codex. A meeting marked for review on either device still waits for approval.

1. **Import…** accepts supported audio or text, including recordings shared from [iPhone](../ios/README.md). Check the title and date. **Process…** asks for confirmation before sending a transcript to Codex and publishing according to the meeting’s review setting.
2. When a meeting requires review, select **Review notes**. Inspect the generated version and its citations. **Revise…** sends instructions to Codex and produces another version for review. **Publish…** shows the target Meetings page and requests approval for that specific version, transcript and available audio. Local drafts remain separate. If the notes or destination change, refresh and review again.
3. A current receipt records completed publication for a particular notes and transcript revision. **Check in Spaces…** asks Codex to read the parent and child Pages and verify attachment access again. Check the resulting status and open the Page for later edits.
4. **Recover…** appears for eligible partial captures. Listen to retained audio before processing. An online capture missing either required track cannot be passed off as complete. Use the folder button to inspect saved files.
5. Existing revisions and receipts remain available during retries. Temporary connection failures before a remote write may receive two automatic retries after 10 and 30 seconds. For sign-in errors, uncertain writes or missing receipts, inspect the reported issue before retrying.

The Mac tools require the matching Python helper and the signed-in Codex CLI for AI and Spaces operations. Keep the native app, server and scripts together when updating.

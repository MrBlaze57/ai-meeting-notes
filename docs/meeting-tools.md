# Meeting tools on Mac

Open **Meetings** and select **Meeting tools** or press **⌘K**. This window reads the processing cache for the current Mac. Spaces remains the published library. Remote-only meetings and edits made directly in Spaces are outside local search.

## Before a meeting

**Upcoming → Connect Calendar** requests access only when clicked. The next seven days include timed events from accounts already synced to macOS Calendar. The app matches prior meetings by title, ignoring case. Reused names may match unrelated meetings. Review the prior meeting, up to three decisions, up to three open questions and outstanding tasks. Participant names come from calendar invitations and do not establish attendance.

**Join** appears for supported HTTPS meeting links in the event URL. **Prepare recording** prefills the title and opens setup. Confirm the title, input and mode before choosing Record. Links in freeform event text are ignored. See [recording controls](capture.md).

## Review and organize

Search titles, dates, notes, drafts and transcript text. Use the star for favorites, the meeting menu for a folder and tags, and Display settings for compact mode and appearance. Click a timestamp to seek, enable Follow to track playback and use the speed menu for bookmarks. Untimed text imports have no audio position.

On two-track recordings the app estimates whether a passage came from Mac audio or the microphone. Overlapping speech, quiet passages and missing tracks can leave segments unlabeled. The person button sets a local name for a single segment of the current transcript revision. Local drafts are independent of published notes. For a published meeting, **Copy & open Spaces** lets you review and merge a draft by hand.

## Follow up

- **Home** shows open actions, overdue actions and meetings without verified publication. The GitHub check only looks up a release version. Opt in to check at most daily when opening Meeting tools. Installation stays manual.
- **Action Items** reads actions from current structured notes. Completion and priority are local and keyed to the notes revision. New notes may replace that list. Missing owners and deadlines remain unknown. Click the meeting title to review the evidence. A reminder is a separate copy in the default Reminders list. A future due date supports an optional 9 AM alert.
- **Ask AI** uses the selected meeting by default. Choose all local transcripts explicitly for broader questions. The app ranks transcript segments by keyword overlap, nearby matches, recency and note evidence. It sends up to 300 excerpts within a 55,000-character budget through Codex. A selection notice means some material was omitted. Citation links map to actual local segments. Check that the cited words support the answer. Questions about facts outside the sampled excerpts can be missed.

## Storage and recovery

**Sync Center** shows the last saved state. Verified status requires a completion receipt and matching notes and transcript revisions. It does not recheck remote availability. Refresh after importing or processing to see the latest files in the library.

1. **Import** copies a supported audio file or text transcript, including a recording shared from [iPhone](../ios/README.md). Check the proposed title and date. Import alone does not start transcription or publication.
2. **Process & publish** asks for confirmation before sending meeting content through Codex and the connected Pages app. An unavailable connection prior to a remote write can trigger two automatic retries after 10 and 30 seconds. For sign-in errors, uncertain writes and missing receipts, check the reported issue before retrying.
3. On startup, the local server checks for interrupted recordings with a usable last receipt and nonempty files for every required track. It preserves the original receipt and exposes eligible recordings as partial. **Recover** requires explicit confirmation before processing them. Playback and file integrity still need review. An online capture missing either required track cannot be passed off as complete. Use the folder button to inspect retained files.
4. Existing local revisions and publication receipts remain available during retries. A locally saved transcript alone does not mean the meeting was published.

The Mac tools use the companion's Python helper and signed-in Codex CLI. Updating only the native executable will leave the helper missing. Build and distribute the matching plugin sources, executable and scripts together.

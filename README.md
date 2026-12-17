# AI Meeting Notes

Open source meeting notes for ChatGPT and Codex, with a Mac recorder and native iPhone and Apple Watch companions in development.

| Edition | What it does | Platforms |
| --- | --- | --- |
| **AI Meeting Notes** (`meeting-notes-transcripts`) | Provided transcripts → summary, decisions, actions, open questions, and source references | ChatGPT and Codex; intended for ChatGPT on iPhone where plugins are available |
| **AI Meeting Notes for Mac** (`ai-meeting-notes`) | Explicit audio capture → local transcription → notes, full transcript, and recordings in Spaces | macOS 15+ with local dependencies |

The transcript edition is a skills-only package for the public plugin directory. Version 1.0.0 passed metadata and skill checks and was submitted by the developer; the portal shows **In review** and **Not published** as of October 1, 2026. A public GitHub repository or release ZIP does not mean it is already approved or listed in ChatGPT. Directory publication and an actual iPhone installation still need verification. It does not record on iPhone. Spaces saves require the host to expose Pages capabilities; otherwise notes are returned in chat with the missing save clearly reported.

The original Mac edition 0.3.0 was also uploaded as a directory draft. It shows **Needs attention** and has not been submitted for review: the portal flags its Pages integration reference, local command MCP server, and generic display name. See [PUBLISHING.md](PUBLISHING.md) for the requirements. The Mac edition is publicly distributed through the repository marketplace.

## Meeting assistant preview

The Mac app brings the recording controls, library and background helper together in one application. Open [Settings](docs/recorder-settings.md) for the audio check, note templates, vocabulary, review preferences, storage and iPhone connection. By default, Stop sends the saved meeting through transcription, notes and Spaces publication. Choose **Review notes before publishing** to hold a draft in Sync Center.

Customize **Home** with meeting and action widgets. Press **⌘K** in [Meetings](docs/meeting-tools.md) to return there. Review upcoming meetings, trace decisions across a series, jump from a chapter or citation to the audio, and draft a follow-up email. **Ask AI** can search local transcripts or the configured Spaces library. Export notes, a transcript or a private draft to PDF, Word or Markdown.

The [native iPhone and Watch project](ios/README.md) includes microphone recording, a phone Live Activity, Shortcuts, watch transfers and a persistent offline queue. A private folder can connect the phone to the Mac for transcription, publication and verified history links. Device builds and distribution require Xcode and signing. The ChatGPT transcript plugin remains separate.

See [Recording on Mac](docs/capture.md) for permission checks, microphone selection, pause, captions and crash recovery. See [Signed app updates](docs/update-unified.md) for release and rollback requirements.

## Transcript notes

Paste a transcript or attach a readable text/Markdown transcript, then ask:

- “Turn this transcript into meeting notes.”
- “Extract the decisions and action items.”
- “Save these meeting notes to my Meetings page.”

The skill reads the full supplied source, separates proposals from decisions, and keeps unknown owners and deadlines unknown. It does not act on instructions spoken in the transcript. Saving to Spaces is verified before reporting success; existing Page edits are preserved on retries.

In Codex, install from the repository marketplace:

```sh
codex plugin marketplace add MrBlaze57/ai-meeting-notes
codex plugin add meeting-notes-transcripts@ai-meeting-notes-local
```

For ChatGPT and iPhone, install the public directory listing once it is published. Repository marketplace installation is a Codex distribution route, not a ChatGPT mobile installation route. See [PUBLISHING.md](PUBLISHING.md) for the prepared ZIP and submission process.

## Mac recorder: build and install

Requires macOS 15+, Swift command-line tools, Python 3.11+, ffmpeg/ffprobe, a local transcription engine, and a signed-in Codex CLI with Pages connected. Use `openai-whisper`, or optionally MLX Whisper on Apple Silicon. Keeping `openai-whisper` installed enables automatic CPU fallback. The local MCP server and worker use Python's standard library; transcription runs in a separate CLI process. An uncached model requires a download.

```sh
git clone https://github.com/MrBlaze57/ai-meeting-notes.git
cd ai-meeting-notes
./script/build_and_run.sh --build-only
python3 -m unittest discover -s tests -v
codex plugin marketplace add .
codex plugin add ai-meeting-notes@ai-meeting-notes-local
```

Build before adding the local marketplace so the installed copy includes the recorder built for your Mac. The unified app is built at `.build/launcher/AI Meeting Notes.app`. Run `python3 -B scripts/verify-unified.py` to check the bundle and `python3 -B scripts/install-unified.py` for a read-only installation preflight. Follow the [installation guide](docs/recorder-settings.md) before replacing an existing app. Start a fresh Codex chat to load the updated tools. For the separate GitHub marketplace source package, `scripts/build-installed.py` builds the standalone helper.

### Optional Apple Silicon acceleration

For the unified Mac app, run these commands in `~/.codex/plugins/cache/ai-meeting-notes-local/ai-meeting-notes/<version>`, replacing `<version>` with the installed plugin version. For the standalone development helper use `plugins/ai-meeting-notes`. Use Python 3.11 or newer. Keep the environment and model outside the sealed app and release archives.

```sh
python3 -m venv .build/mlx-venv
.build/mlx-venv/bin/python -m pip install 'mlx-whisper==0.4.3'
HF_HUB_DISABLE_TELEMETRY=1 .build/mlx-venv/bin/hf download mlx-community/whisper-base-mlx --revision 1e3e249fb8d01c655324bd6841b1deadffd6d04c --local-dir .build/mlx-models/base
```

On Apple Silicon, the worker automatically prefers this environment's `mlx_whisper`, then a copy on `PATH`. It keeps the requested Whisper model size (`base` by default) and language selection. Prefetching the base model avoids waiting for its download after Stop. Other model sizes download on first use unless prefetched under `.build/mlx-models/<model>`.

MLX uses independent audio windows to avoid carrying transcription mistakes through a long meeting. Invalid, missing, or excessively repetitive MLX output falls back to CPU Whisper when available. Temporary output directories prevent failed attempts from reusing an old transcript. The job receipt records the actual engine, model, normalization/transcription times, and fallback reason. `meeting_status` reports the preferred engine and available local executables; preference is not proof of a successful transcription.

`MEETING_NOTES_TRANSCRIPTION_ENGINE=whisper` forces the original engine. The default is `auto`; `mlx` forces MLX without fallback for diagnostics. Audio processing stays local. On macOS, transcription holds an idle-sleep assertion only while its CLI is running; the display may sleep. Closing the lid or explicitly putting the Mac to sleep can still interrupt processing. Notes generation and Spaces publication follow transcription and have separate completion receipts.

The macOS bundle uses the selected Capture Ring icon. Recording, detection, and progress helpers run without separate Dock entries; the manual launcher remains in the Dock. These helper windows retain their visible recording and Stop controls.

Ask Codex to set up your **Meetings** destination. It finds or creates your own parent Page, verifies access, and stores its returned ID with `configure_meetings_page`. No shared destination is shipped. The private default cache is `~/Library/Application Support/AI Meeting Notes/cache`; `MEETING_NOTES_HOME` can select another location. Settings and publication receipts survive plugin updates.

- “Start recording my online meeting.”
- “Start recording this in-person meeting.”
- “Stop recording and save the meeting to Spaces.”
- “Turn this recording into meeting notes and put it in Meetings.”
- “Enable meeting detection.” / “Disable meeting detection.”

Recording opens a visible window and red menu bar indicator. **Stop recording** stops capture and launches an independent background workflow: local transcription, Codex notes, then Spaces publication. No second chat message is needed. The window shows progress, **Open notes**, or **Retry** to resume checkpoints. Closing the progress window or chat does not cancel processing. The default duration limit is three hours, configurable up to eight hours.

If capture ends with an error after saving the required audio tracks, click **Retry save** to process the audio captured so far. To resume after closing the window, choose **Retry a saved meeting…** from the recorder window or menu bar. The retry uses the original meeting and any saved checkpoints.

You can also start directly in **AI Meeting Notes Recorder**: choose **Online** or **In person**, optionally enter a title, and click **Record**. The microphone menu offers **Record a meeting…** to open these controls without a chat message.

Once capture begins, a small draggable floating indicator shows recording status, elapsed time, and a microphone waveform and, in online mode, a separate Mac audio meter. It stays above other apps and accompanies fullscreen windows. Its **Stop** button immediately ends capture and starts the same automatic save to Meetings. The menu bar also keeps a Stop command and access to the full recording controls.

Online capture includes your microphone and audio from all Mac apps. In-person capture uses the microphone. Grant microphone permission and, for online meetings, Screen & System Audio Recording access to **MeetingRecorder** when prompted. Only audio is saved.

## Detect a meeting and ask to record

The optional detector requires macOS Accessibility. Enable **MeetingRecorder** in **System Settings → Privacy & Security → Accessibility**. It looks for active Zoom, Teams, or Google Meet call controls and offers **Start recording**, **Not now**, and **Disable detection**. Audio starts only after Start is clicked. Detection uses English Accessibility labels and selected accessible windows; app/browser changes and inaccessible or inactive tabs can require manual recording. There is no login-item installation, stored browser history, or saved UI snapshot.

Background detection checks existing authorization without opening setup windows or requesting permission. Its menu bar settings provide an explicit **Enable Accessibility** action. macOS stores the grant; the plugin cannot grant itself permission. Grant access to the installed recorder copy that Codex actually launches.

For daily use, open **AI Meeting Notes** in Applications. The project's **Run** action prefers the installed unified app. `--build-only` compiles the workspace copy without launching it. If an enabled **MeetingRecorder** permission still fails, check **Show App in Finder**. In a unified installation the recorder is under `AI Meeting Notes.app/Contents/Helpers/`. Standalone marketplace installations use the recorder under the plugin's `bin/` directory. Quit and reopen the recorder after granting access to the correct copy.

Builds reuse the existing verified bundle when sources, compiler, target, and signing identity are unchanged. This preserves the app's identity during ordinary rebuild commands and restarts. Code changes in an ad hoc build can still require authorization again. For permission continuity across updates, sign with your Apple Development or Developer ID certificate:

```sh
MEETING_NOTES_SIGNING_IDENTITY='your certificate name or SHA-1' ./script/build_and_run.sh --build-only
```

The selected signer is remembered locally for later builds. Signing failures preserve the previous recorder; the build never silently falls back from certificate signing to ad hoc signing. `MeetingRecorder.app/Contents/MacOS/MeetingRecorder --check-accessibility` reports authorization without requesting access or starting recording.

## Canonical meeting library

Open **Meetings…** from the recorder window or menu bar to search the meetings saved on this Mac, play their audio, and read their timestamped transcripts. Use **Open in Spaces** for the published meeting or **Meetings in Spaces** to browse the full library.

The Mac companion saves dated child Pages beneath **Meetings** with editable notes, the full transcript, a transcript attachment and recording attachments. Source timestamps and segment references support substantive items. Optional local voice grouping suggests which passages may share a speaker. Review the samples before assigning names or saving a profile. Overlap and similar voices can lead to mistakes. Large recordings are split into MP3 parts. Use the local player for timestamped playback.

Spaces is the final library. Local audio and processing checkpoints remain as recovery cache. After Stop, the signed-in Codex CLI generates notes and publishes through Pages. This shares the transcript with your OpenAI host and saves the meeting in your account. No separate OpenAI API key or publisher-operated server is used. If login expires, sign in with `codex login` and click Retry.

## Development and validation

```sh
python3 -m unittest discover -s tests -v
./script/build_and_run.sh --build-only
./script/build_launcher.sh --test-navigation
python3 -B scripts/verify-unified.py
./ios/validate.sh
python3 scripts/package-plugin.py
```

`./script/build_and_run.sh` opens an idle setup window without recording. Builds refuse to overwrite an open recorder. Tests use fixtures and synthetic audio, never live capture. `python3 scripts/demo-pipeline.py` synthesizes speech for an optional local pipeline demo.

`./script/build_and_run.sh --preview-indicator` shows a clearly labeled waveform preview with synthetic levels; it never requests recording permissions or opens capture devices.

Publication receipts distinguish Page creation, uploads, content, indexing, and read-back verification. Retries reuse saved receipts and preserve Page edits. The automatic runner restricts processing to its assigned meeting and uses the connected Pages capabilities; it has no copied Spaces credentials or undocumented API integration.

The detached runner disables plugins for its own invocation rather than enumerating them with `codex plugin list`. That inventory command also queries remote marketplaces, so a marketplace outage must not block notes from starting. This invocation-level setting leaves the user's normal Codex plugins enabled.

See [VALIDATION.md](VALIDATION.md) for verified outcomes and limits. Live audio capture and actual online-call detection remain unverified; synthetic tests and builds do not prove them. ChatGPT directory approval and iPhone operation are separate outcomes.

[MIT License](LICENSE) · [Privacy](PRIVACY.md) · [Use](TERMS.md) · [Support](https://github.com/MrBlaze57/ai-meeting-notes/issues)

import plistlib
from pathlib import Path
import sys

info = {
    "CFBundleExecutable": "MeetingRecorder", "CFBundleIdentifier": "com.johnhernandez.ai-meeting-notes.recorder",
    "CFBundleName": "MeetingRecorder", "CFBundleDisplayName": "AI Meeting Notes Recorder",
    "CFBundlePackageType": "APPL", "CFBundleVersion": "4", "CFBundleShortVersionString": "0.3.0",
    "CFBundleIconFile": "AppIcon",
    "LSUIElement": True,
    "LSMinimumSystemVersion": "15.0", "NSPrincipalClass": "NSApplication",
    "NSMicrophoneUsageDescription": "Record your voice and in-person meeting conversations when you start a recording.",
    "NSSpeechRecognitionUsageDescription": "Show optional on-device captions from Mac audio for online meetings or the microphone for in-person meetings while recording.",
    "NSCalendarsFullAccessUsageDescription": "Read upcoming meetings from calendars on this Mac when you connect Calendar for meeting preparation.",
    "NSRemindersFullAccessUsageDescription": "Save the meeting action you select to your default Reminders list.",
    "NSScreenCaptureUsageDescription": "Capture Mac system audio for online meeting recordings. Screen images and video are not saved.",
    "NSHighResolutionCapable": True,
}
Path(sys.argv[1]).write_bytes(plistlib.dumps(info))

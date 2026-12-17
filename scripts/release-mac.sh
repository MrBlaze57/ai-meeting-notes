#!/bin/bash
# Package an existing Developer ID build. Never sign, install, or publish it.
set -euo pipefail
export LC_ALL=C
fail() { printf '%s\n' "$*" >&2; exit 1; }
usage() {
  echo "Usage: scripts/release-mac.sh --team-id ABCDE12345 [--notarize --profile KEYCHAIN_PROFILE]"
}

team=""
profile=""
notarize=0
while (( $# )); do
  case "$1" in
    --team-id) [[ $# -ge 2 ]] || fail "Missing team ID"; team="$2"; shift 2 ;;
    --notarize) notarize=1; shift ;;
    --profile) [[ $# -ge 2 ]] || fail "Missing profile"; profile="$2"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) usage >&2; exit 2 ;;
  esac
done
[[ "$team" =~ ^[A-Z0-9]{10}$ ]] || fail "An explicit ten-character Apple team ID is required."
if (( notarize )); then
  [[ -n "$profile" && "$profile" != -* ]] || fail "Notarization requires --profile KEYCHAIN_PROFILE."
else
  [[ -z "$profile" ]] || fail "A keychain profile is valid only with --notarize."
fi

cd "$(dirname "$0")/.."
plugin=plugins/ai-meeting-notes
bundle=bin/MeetingRecorder.app
identity=com.johnhernandez.ai-meeting-notes.recorder
[[ "$(uname -s)" == Darwin ]] || fail "Release packaging requires macOS."
[[ -d "$plugin/$bundle" && ! -L "$plugin/$bundle" ]] || fail "Build the signed Mac recorder first."
[[ -z "$(git status --porcelain --untracked-files=all -- "$plugin" LICENSE)" ]] ||
  fail "Use a clean checkout of the reviewed release commit."
commit="$(git rev-parse --verify HEAD)"
stage="$(mktemp -d "${TMPDIR:-/tmp}/meeting-release.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
# Export committed source only. Keep personal preferences, receipts and models out.
git archive "$commit" -- LICENSE "$plugin"/{.app.json,.codex-plugin,.mcp.json,assets,config.json,mcp.json,native,plugin.json,scripts,server,skills} | tar -xf - -C "$stage"
payload="$stage/$plugin"
cp "$stage/LICENSE" "$payload/LICENSE"
mkdir -p "$payload/bin"
ditto --norsrc --noextattr --noacl "$plugin/$bundle" "$payload/$bundle"
[[ -z "$(find "$payload" -type l -print)" ]] || fail "Unexpected symbolic link in release."

verify_recorder() {
  local app="$1"
  local details
  details="$(/usr/bin/codesign -dv --verbose=4 "$app" 2>&1)" || fail "Missing signature."
  if grep -Fq 'Signature=adhoc' <<<"$details"; then fail "Ad hoc builds cannot be released."; fi
  grep -q '^Authority=Developer ID Application:' <<<"$details" || fail "Developer ID Application signature required."
  grep -q '^Timestamp=' <<<"$details" || fail "Missing secure timestamp."
  grep -Eq '^CodeDirectory .*flags=.*runtime' <<<"$details" || fail "Hardened runtime required."
  /usr/bin/codesign --verify --strict --deep \
    -R="anchor apple generic and identifier \"$identity\" and certificate leaf[subject.OU] = \"$team\" and certificate leaf[field.1.2.840.113635.100.6.1.13] exists" "$app"
  /usr/bin/codesign -d --entitlements - "$app" > "$stage/entitlements.plist"
  python3 - "$stage/entitlements.plist" <<'PY'
import plistlib, sys
with open(sys.argv[1], "rb") as stream:
    entitlements = plistlib.load(stream)
if entitlements.get("com.apple.security.device.audio-input") is not True:
    raise SystemExit("Missing audio input entitlement.")
if entitlements.get("com.apple.security.get-task-allow"):
    raise SystemExit("Debug entitlement present.")
PY
}
verify_recorder "$payload/$bundle"
version="$(python3 - "$payload" "$identity" <<'PY'
import json, pathlib, plistlib, re, sys
root = pathlib.Path(sys.argv[1])
info = plistlib.loads((root / "bin/MeetingRecorder.app/Contents/Info.plist").read_bytes())
version = info["CFBundleShortVersionString"]
if info["CFBundleIdentifier"] != sys.argv[2] or not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", version):
    raise SystemExit("Check the recorder identifier and release version.")
for manifest in ("plugin.json", ".codex-plugin/plugin.json"):
    if json.loads((root / manifest).read_text())["version"] != version:
        raise SystemExit("Manifest and app versions differ.")
print(version)
PY
)"
arch="$(/usr/bin/lipo -archs "$payload/$bundle/Contents/MacOS/MeetingRecorder" | tr ' ' '-')"
kind=signed
if (( notarize )); then kind=notarized; fi
name="ai-meeting-notes-$version-$arch-$kind-${commit:0:8}.zip"
mkdir -p dist
[[ ! -e "dist/$name" && ! -e "dist/$name.sha256" ]] || fail "Release already exists."

if (( notarize )); then
  # Explicitly requested upload of the staged app alone.
  ditto -c -k --keepParent "$payload/$bundle" "$stage/for-apple.zip"
  xcrun notarytool submit "$stage/for-apple.zip" --keychain-profile "$profile" --wait --output-format json > "$stage/result.json"
  python3 - "$stage/result.json" <<'PY'
import json, sys
with open(sys.argv[1]) as stream:
    result = json.load(stream)
print("Notary submission", result.get("id"), result.get("status"))
if result.get("status") != "Accepted":
    raise SystemExit("Apple did not accept this submission.")
PY
  xcrun stapler staple "$payload/$bundle"
fi

ditto -c -k "$payload" "$stage/$name"
ditto -x -k "$stage/$name" "$stage/unpacked"
verify_recorder "$stage/unpacked/$bundle"
[[ -x "$stage/unpacked/scripts/launch-mcp" && -x "$stage/unpacked/scripts/build-recorder" ]] ||
  fail "Missing executable plugin entry points."
if (( notarize )); then
  xcrun stapler validate "$stage/unpacked/$bundle"
  /usr/sbin/spctl --assess --type execute --verbose "$stage/unpacked/$bundle"
fi
mv "$stage/$name" "dist/$name"
(cd dist && shasum -a 256 "$name" > "$name.sha256" && shasum -a 256 -c "$name.sha256")
echo "Created dist/$name from $commit. No publication or installation performed."

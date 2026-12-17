#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
case "${1:-build}" in
  build) plugins/ai-meeting-notes/scripts/build-recorder ;;
  --prepared|--test-navigation) ;;
  *) echo "Usage: $0 [--test-navigation]" >&2; exit 2 ;;
esac
exec python3 script/build_launcher.py "$@"

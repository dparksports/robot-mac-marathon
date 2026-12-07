#!/bin/bash
# Double-clickable wrapper: macOS opens .command files in Terminal.
# Runs detect.sh (setup + intrusion/sound/gap analysis) and keeps the
# window open so the summary can be read.
cd "$(dirname "$0")"
./detect.sh "$@"
echo ""
echo "Done. Press Enter to close this window."
read

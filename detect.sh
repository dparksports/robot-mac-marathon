#!/bin/bash
# One-command post-recording analysis.
#
# Sets up everything the detection tools need (FFmpeg, Python venv with
# numpy+pillow), then runs:
#   - detect_intrusion.py  → movement/presence/sound events → intrusion_report.html
#   - detect_gaps.py       → coverage gaps + timestamp-watermark checks → coverage_report.html
#
# Usage:
#   ./detect.sh                    analyze everything found (both modes, both reports)
#   ./detect.sh latest             analyze only the newest security session (or timelapse)
#   ./detect.sh --gaps-only        coverage/watermark report only
#   ./detect.sh --no-gaps          intrusion report only
#   ./detect.sh --threshold 20 …   any other flags pass through to detect_intrusion.py
#
# Recordings are looked up in this script's folder (where the recorders run).

set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")"

GAPS_ONLY=0
NO_GAPS=0
MODE="all"

# Leading special args, in any order; first non-special arg stops the scan
while [ $# -gt 0 ]; do
  case "$1" in
    --gaps-only) GAPS_ONLY=1; shift ;;
    --no-gaps)   NO_GAPS=1; shift ;;
    latest|all)  MODE="$1"; shift ;;
    *) break ;;
  esac
done

PY=".venv/bin/python"

# ── 1. FFmpeg ─────────────────────────────────────────────────────────────
if [ ! -x ./ffmpeg ] && ! command -v ffmpeg >/dev/null 2>&1; then
  if [ -f ./ffmpeg-mac.zip ]; then
    echo "--- FFmpeg not found — installing from the bundled zip ---"
    ./install_ffmpeg.sh || exit 1
  else
    echo "❌ ffmpeg not found and ffmpeg-mac.zip is missing."
    echo "   Install ffmpeg (e.g. 'brew install ffmpeg') and re-run."
    exit 1
  fi
fi

# ── 2. Python venv (first run only) ──────────────────────────────────────
if [ ! -x "$PY" ]; then
  echo "--- Creating Python venv with numpy + pillow (first run only) ---"
  python3 -m venv .venv || { echo "❌ venv creation failed."; exit 1; }
  "$PY" -m pip install --quiet --upgrade pip
  "$PY" -m pip install --quiet numpy pillow || { echo "❌ pip install failed."; exit 1; }
fi

# ── 3. Target selection ──────────────────────────────────────────────────
shopt -s nullglob
INTR=()
GAPS=()

if [ "$MODE" = "latest" ]; then
  newest_session=""
  for d in security_*/; do newest_session="${d%/}"; done
  newest_tl=""
  for f in timelapse_*.mov; do newest_tl="$f"; done
  if [ -n "$newest_session" ]; then
    INTR=(--sessions "$newest_session")
    GAPS=(--sessions "$newest_session")
  elif [ -n "$newest_tl" ]; then
    INTR=(--timelapse "$newest_tl")
    GAPS=(--timelapse "$newest_tl")
  else
    echo "❌ No recordings found in this folder."
    exit 1
  fi
  INTR+=("$@")
else
  for d in security_*/; do
    INTR+=(--sessions "${d%/}")
    GAPS+=(--sessions "${d%/}")
  done
  for f in timelapse_*.mov; do
    INTR+=(--timelapse "$f")
    GAPS+=(--timelapse "$f")
  done
  if [ ${#INTR[@]} -eq 0 ] && [ "$GAPS_ONLY" -eq 0 ]; then
    echo "❌ No security_*/ sessions or timelapse_*.mov recordings found."
    echo "   Run from the recordings folder, or pass --sessions / --timelapse flags."
    exit 1
  fi
  if [ "$MODE" = "all" ] && [ "$GAPS_ONLY" -eq 0 ]; then
    INTR+=("$@")   # extra flags apply to the intrusion tool
  fi
fi

# ── 4. Run the tools ─────────────────────────────────────────────────────
if [ "$GAPS_ONLY" -eq 1 ]; then
  exec "$PY" detect_gaps.py "${GAPS[@]}"
fi

"$PY" detect_intrusion.py "${INTR[@]}" || true

if [ "$NO_GAPS" -eq 0 ]; then
  echo ""
  echo "======================================================================="
  "$PY" detect_gaps.py "${GAPS[@]}"
fi

#!/usr/bin/env python3
"""
Recording Coverage & Watermark Integrity Checker
=================================================
Two layers of "was anything missed?" analysis, run after recording sessions:

1. Coverage gaps (metadata-level): every file self-describes its coverage —
   the filename encodes the start time and ffprobe gives the true duration.
   Each recording becomes a time interval; merged together they form a
   coverage map. Anything uncovered above --gap-threshold is a gap: sleep
   periods, dead recorder loops, or deleted footage. Mode-aware:
   - timelapse_*.mov files are the continuous channel → their intervals
     ARE the expected coverage
   - security_*/ sessions are sound-triggered → camera-off periods are by
     design, so coverage is measured on the hourly audio_*.m4a chunks
     instead. Chunks from ALL sessions are merged into one map, because a
     session is one recorder run: the time *between* runs is a real gap.

2. Watermark presence (pixel-level): samples frames from each timelapse
   recording and checks the v1.2.0 burned-in timestamp region (top-right,
   geometry replicated from the recorder) for white stamp pixels. Verdicts:
   stamp ok / STAMP GAPS / no watermark (pre-v1.2.0 recording) / unreadable.

Generates coverage_report.html with a visual timeline.

Usage:
    .venv/bin/python detect_gaps.py                       # auto-discover all
    .venv/bin/python detect_gaps.py --timelapse timelapse_2026-12-05_10-36-56.mov
    .venv/bin/python detect_gaps.py --sessions security_* --no-stamp
"""

import os
import sys
import glob
import argparse
import subprocess
import tempfile
import shutil
from datetime import datetime, timedelta

# Reuse binary resolution, probing and filename parsing from the intrusion tool
from detect_intrusion import (
    FFMPEG, FFPROBE, run_ffprobe, HAS_PIL, _parse_media_timestamp,
)

try:
    from PIL import Image
    HAS_PIL_LOCAL = True
except ImportError:
    HAS_PIL_LOCAL = False

GAP_THRESHOLD = 60.0        # seconds; anything below is a routine relaunch hole
STAMP_SAMPLES = 9           # frames sampled per file for the stamp check
STAMP_MIN_FRACTION = 0.03   # white-pixel fraction in the stamp region that means "present"
TL_PREFIX = "timelapse_"
AUDIO_PREFIX = "audio_"


# ── Coverage intervals ────────────────────────────────────────────────────

def media_interval(path, prefix):
    """(start_datetime, end_datetime) for a recording, or (None, None)."""
    start = _parse_media_timestamp(os.path.basename(path), prefix)
    if start is None:
        return None, None
    info = run_ffprobe(path, "-show_format")
    try:
        duration = float(info.get("format", {}).get("duration", 0))
    except (TypeError, ValueError):
        duration = 0
    if duration <= 0:
        return start, None          # start known but unreadable/corrupt body
    return start, start + timedelta(seconds=duration)


def merge_intervals(intervals):
    """Merge overlapping or touching [(start, end), ...] into a sorted coverage map."""
    merged = []
    for start, end in sorted(intervals):
        if end <= start:
            continue
        if merged and start <= merged[-1][1]:
            merged[-1][1] = max(merged[-1][1], end)
        else:
            merged.append([start, end])
    return [(s, e) for s, e in merged]


def gaps_between(merged, threshold):
    """[(gap_start, gap_end, seconds), (…)] between adjacent merged intervals.

    Gaps below `threshold` are routine relaunch/boundary holes and returned
    separately so the report can show them without flagging them.
    """
    gaps, micro = [], []
    for (s1, e1), (s2, e2) in zip(merged, merged[1:]):
        hole = (s2 - e1).total_seconds()
        if hole <= 0:
            continue
        if hole >= threshold:
            gaps.append((e1, s2, hole))
        else:
            micro.append((e1, s2, hole))
    return gaps, micro


def collect_sessions(dirs):
    """Per-session audio-chunk metadata.

    Security mode is sound-triggered, so the camera channel is bursty by
    design — the hourly audio chunks are the continuous coverage channel.
    Intervals from all sessions are later merged: a session is one recorder
    run, so the time between runs is a real gap.
    """
    sessions = {}
    for d in dirs:
        if not os.path.isdir(d):
            print(f"⚠️  Session dir not found: {d}")
            continue
        audios = sorted(glob.glob(os.path.join(d, f"{AUDIO_PREFIX}*.m4a")))
        intervals, unreadable = [], 0
        for a in audios:
            start, end = media_interval(a, AUDIO_PREFIX)
            if end is not None:
                intervals.append((start, end))
            elif start is not None:
                unreadable += 1
        triggers = len(glob.glob(os.path.join(d, "trigger_*.mov")))
        sessions[d] = {"intervals": intervals, "unreadable": unreadable,
                       "audio_files": len(audios), "triggers": triggers}
    return sessions


def fmt_dt(dt):
    return dt.strftime("%b %d %H:%M:%S") if dt else "?"


def fmt_dur(seconds):
    seconds = int(round(seconds))
    h, rem = divmod(seconds, 3600)
    m, s = divmod(rem, 60)
    if h:
        return f"{h}h {m:02d}m {s:02d}s"
    if m:
        return f"{m}m {s:02d}s"
    return f"{s}s"


# ── Watermark presence check ──────────────────────────────────────────────

def stamp_region(width, height):
    """Bounding box of the burned-in timestamp, replicating the recorder's geometry.

    The recorder draws at top-right with margin = max(12, w/48) and font
    size = max(16, w/48); the text is ~19 chars of monospaced digits. Padding
    absorbs the shadow and estimate error.
    """
    font = max(16.0, width / 48.0)
    margin = max(12.0, width / 48.0)
    pad = 0.35 * font
    text_w = 19 * 0.62 * font          # 19 chars ≈ "yyyy-MM-dd HH:mm:ss"
    text_h = 1.35 * font               # glyph height + shadow blur
    x0 = max(0, int(width - margin - text_w - pad))
    x1 = min(width, int(width - margin + pad))
    y0 = max(0, int(margin - pad))     # y measured from the top of the frame
    y1 = min(height, int(margin + text_h + pad))
    return x0, y0, x1, y1


def check_stamp_region(png_path, region):
    """Fraction of near-white pixels inside the stamp region of a full-res frame."""
    with Image.open(png_path).convert("RGB") as img:
        crop = img.crop(region)
        pixels = list(crop.getdata())
    if not pixels:
        return 0.0
    white = sum(1 for r, g, b in pixels if min(r, g, b) > 200)
    return white / len(pixels)


def sample_stamp_presence(path, duration, num_samples):
    """[(t, fraction)] of white pixels in the stamp region at evenly-spaced times.

    fraction is None when the frame could not be extracted.
    """
    info = run_ffprobe(path, "-show_streams")
    width = height = 0
    for stream in info.get("streams", []):
        if stream.get("codec_type") == "video":
            width = int(stream.get("width", 0))
            height = int(stream.get("height", 0))
            break
    if width <= 0 or height <= 0:
        return None
    region = stamp_region(width, height)

    fractions = []
    tmpdir = tempfile.mkdtemp(prefix="stamp_")
    try:
        for i in range(num_samples):
            t = duration * (0.05 + 0.90 * i / max(num_samples - 1, 1))
            out_path = os.path.join(tmpdir, f"s{i:02d}.png")
            cmd = [
                FFMPEG, "-v", "quiet",
                "-ss", f"{t:.2f}",
                "-i", path,
                "-vframes", "1",
                "-f", "image2",
                out_path,
            ]
            try:
                subprocess.run(cmd, timeout=30, capture_output=True)
            except subprocess.TimeoutExpired:
                pass
            if os.path.exists(out_path) and os.path.getsize(out_path) > 0:
                fractions.append((t, check_stamp_region(out_path, region)))
            else:
                fractions.append((t, None))   # frame extraction failed
    finally:
        shutil.rmtree(tmpdir, ignore_errors=True)
    return fractions


# ── HTML report ───────────────────────────────────────────────────────────

def timeline_html(title, intervals, gaps, micro, span_start, span_end, threshold_str):
    """One channel's coverage as a horizontal bar: green = recorded, red = gap."""
    span = max((span_end - span_start).total_seconds(), 1)
    segs = []
    for s, e in intervals:
        left = (s - span_start).total_seconds() / span * 100
        width = (e - s).total_seconds() / span * 100
        segs.append(f'<div class="seg-ok" style="left:{left:.2f}%;width:{max(width, 0.15):.2f}%;'
                    f'" data-tooltip="{fmt_dt(s)} → {fmt_dt(e)}"></div>')
    for s, e, _ in gaps:
        left = (s - span_start).total_seconds() / span * 100
        width = (e - s).total_seconds() / span * 100
        segs.append(f'<div class="seg-gap" style="left:{left:.2f}%;width:{max(width, 0.15):.2f}%;'
                    f'" data-tooltip="GAP {fmt_dt(s)} → {fmt_dt(e)}"></div>')
    for s, e, _ in micro:
        left = (s - span_start).total_seconds() / span * 100
        width = (e - s).total_seconds() / span * 100
        segs.append(f'<div class="seg-micro" style="left:{left:.2f}%;width:{max(width, 0.1):.2f}%;'
                    f'" data-tooltip="relaunch hole {fmt_dt(s)} → {fmt_dt(e)}"></div>')

    gap_rows = ""
    for s, e, hole in gaps:
        gap_rows += (f"<tr><td>{fmt_dt(s)}</td><td>{fmt_dt(e)}</td>"
                     f"<td>{fmt_dur(hole)}</td></tr>\n")
    gap_table = ""
    if gaps:
        gap_table = f"""
      <table class="gap-table">
        <tr><th>Gap starts</th><th>Gap ends</th><th>Duration</th></tr>
        {gap_rows}
      </table>"""

    micro_note = (f'<div class="micro-note">{len(micro)} routine relaunch hole(s) below '
                  f'the {threshold_str} threshold (amber)</div>' if micro else "")
    return f"""
  <div class="mode-block">
    <div class="mode-title">{title}</div>
    <div class="timeline">{"".join(segs)}</div>
    <div class="timeline-scale">
      <span>{fmt_dt(span_start)}</span><span>{fmt_dt(span_end)}</span>
    </div>
    <div class="legend-gaps">
      <span><span class="dot dot-ok"></span>recorded</span>
      <span><span class="dot dot-micro"></span>relaunch hole</span>
      <span><span class="dot dot-gap"></span>gap ≥ threshold</span>
    </div>
    {micro_note}
    {gap_table}
  </div>"""


def stamp_verdict_badge(fractions):
    if fractions is None:
        return ("?", "unknown", "badge-muted")
    present = sum(1 for _, f in fractions if f is not None and f >= STAMP_MIN_FRACTION)
    total = len(fractions)
    if present == total:
        return (f"{present}/{total}", "stamp ok", "badge-clear")
    if present == 0:
        return (f"0/{total}", "no watermark (pre-v1.2.0?)", "badge-muted")
    return (f"{present}/{total}", "STAMP GAPS", "badge-alert")


def generate_html(out_path, tl_entry, session_entry, args):
    """Standalone dark-theme dashboard: timeline per channel + stamp verdict table."""
    css = """
  body { background:#0d1117; color:#e6edf3; font-family:-apple-system, 'Helvetica Neue', sans-serif;
         margin:0; padding:32px; }
  h1 { font-size:1.4rem; margin:0 0 4px; }
  .sub { color:#8b949e; font-size:0.85rem; margin-bottom:24px; }
  .cards { display:flex; gap:14px; flex-wrap:wrap; margin-bottom:28px; }
  .card { background:#161b22; border:1px solid #30363d; border-radius:10px; padding:14px 18px; min-width:130px; }
  .card .v { font-size:1.5rem; font-weight:700; }
  .card .k { font-size:0.75rem; color:#8b949e; margin-top:2px; }
  .mode-block { background:#161b22; border:1px solid #30363d; border-radius:10px;
                padding:18px 20px; margin-bottom:20px; }
  .mode-title { font-weight:700; font-size:0.95rem; margin-bottom:12px; }
  .timeline { position:relative; height:26px; background:#0d1117; border-radius:6px; overflow:hidden; }
  .timeline div { position:absolute; top:0; height:100%; }
  .seg-ok { background:#2ea043; }
  .seg-gap { background:#da3633; }
  .seg-micro { background:#9e6a03; }
  .timeline-scale { display:flex; justify-content:space-between; color:#8b949e;
                    font-size:0.72rem; margin-top:4px; }
  .legend-gaps { display:flex; gap:18px; font-size:0.75rem; color:#8b949e; margin-top:8px; }
  .dot { display:inline-block; width:9px; height:9px; border-radius:50%; margin-right:5px; }
  .dot-ok { background:#2ea043; } .dot-micro { background:#9e6a03; } .dot-gap { background:#da3633; }
  .micro-note { color:#9e6a03; font-size:0.75rem; margin-top:6px; }
  table { border-collapse:collapse; margin-top:12px; font-size:0.8rem; width:100%; }
  th { text-align:left; color:#8b949e; font-weight:600; padding:6px 10px;
       border-bottom:1px solid #30363d; }
  td { padding:6px 10px; border-bottom:1px solid #21262d; }
  .status-badge { display:inline-block; padding:2px 10px; border-radius:999px;
                  font-size:0.72rem; font-weight:700; }
  .badge-clear { background:#12342a; color:#3fb950; }
  .badge-alert { background:#3d1214; color:#f85149; }
  .badge-muted { background:#21262d; color:#8b949e; }
  div[data-tooltip]:hover::after { content:attr(data-tooltip); position:fixed; background:#000;
                                   color:#fff; padding:4px 8px; border-radius:6px; font-size:0.7rem; z-index:9; }
"""

    blocks = []
    if tl_entry and tl_entry["merged"]:
        blocks.append(timeline_html(
            f"🎬 Timelapse recordings ({len(tl_entry['files'])} file(s)) — continuous camera channel",
            tl_entry["merged"], tl_entry["gaps"], tl_entry["micro"],
            tl_entry["span_start"], tl_entry["span_end"],
            f"--gap-threshold {args.gap_threshold:.0f}s"))

    if session_entry:
        ctx_rows = ""
        for name, audios, triggers in session_entry["sessions"]:
            ctx_rows += f"<tr><td>{name}</td><td>{audios}</td><td>{triggers}</td></tr>\n"
        note = (f"🎙 Security sessions ({session_entry['n_sessions']}) — continuous audio channel; "
                f"camera is sound-triggered, so video gaps inside a session are by design")
        if session_entry["merged"]:
            blocks.append(timeline_html(note,
                                        session_entry["merged"], session_entry["gaps"],
                                        session_entry["micro"],
                                        session_entry["span_start"], session_entry["span_end"],
                                        f"--gap-threshold {args.gap_threshold:.0f}s"))
        else:
            blocks.append(f'<div class="mode-block"><div class="mode-title">{note}</div>'
                          f'<div class="micro-note">⚠️ no readable audio chunks — coverage unknown</div></div>')
        blocks.append(f"""
  <div class="mode-block">
    <div class="mode-title">📁 Session contents</div>
    <table>
      <tr><th>Session</th><th>Audio chunks</th><th>Trigger clips</th></tr>
      {ctx_rows}
    </table>
  </div>""")

    stamp_rows = ""
    for name, _s, _e, readable, fractions in (tl_entry["stamps"] if tl_entry else []):
        counts, label, badge = stamp_verdict_badge(fractions)
        stamp_rows += (f"<tr><td>{name}</td><td><span class='status-badge {badge}'>{label}</span></td>"
                       f"<td>{counts}</td></tr>\n")
    stamp_section = ""
    if stamp_rows:
        stamp_section = f"""
  <div class="mode-block">
    <div class="mode-title">🕒 Timestamp watermark integrity (sampled frames)</div>
    <table>
      <tr><th>Recording</th><th>Verdict</th><th>Samples with stamp</th></tr>
      {stamp_rows}
    </table>
  </div>"""

    total_gaps = (tl_entry["gaps"] and len(tl_entry["gaps"]) or 0) + \
        (session_entry["gaps"] and len(session_entry["gaps"]) or 0)
    longest = 0.0
    for entry in (tl_entry, session_entry):
        if entry:
            longest = max([longest] + [g[2] for g in entry["gaps"]])
    n_tl = len(tl_entry["files"]) if tl_entry else 0

    with open(out_path, "w") as f:
        f.write(f"""<!DOCTYPE html>
<html><head><meta charset="utf-8"><title>Recording Coverage Report</title>
<style>{css}</style></head>
<body>
<h1>🕒 Recording Coverage & Watermark Integrity</h1>
<div class="sub">generated {datetime.now().strftime('%b %d, %Y %H:%M:%S')} ·
gap threshold {fmt_dur(args.gap_threshold)} · {n_tl} timelapse file(s)</div>
<div class="cards">
  <div class="card"><div class="v">{total_gaps}</div><div class="k">gaps ≥ threshold</div></div>
  <div class="card"><div class="v">{fmt_dur(longest) if longest else "—"}</div><div class="k">longest gap</div></div>
</div>
{"".join(blocks)}
{stamp_section}
</body></html>""")
    return out_path


# ── Main ──────────────────────────────────────────────────────────────────

def main():
    parser = argparse.ArgumentParser(
        description="Detect recording coverage gaps and timestamp-watermark integrity.")
    parser.add_argument("--sessions", nargs="*", default=None,
                        help="Security session dirs (default: auto-discover security_*/)")
    parser.add_argument("--timelapse", nargs="*", default=None,
                        help="Timelapse .mov files (default: auto-discover timelapse_*.mov)")
    parser.add_argument("--gap-threshold", type=float, default=GAP_THRESHOLD,
                        help=f"Seconds of uncovered time that counts as a gap (default {GAP_THRESHOLD:.0f})")
    parser.add_argument("--stamp-samples", type=int, default=STAMP_SAMPLES,
                        help=f"Frames sampled per file for the stamp check (default {STAMP_SAMPLES})")
    parser.add_argument("--no-stamp", action="store_true",
                        help="Skip the watermark presence check")
    parser.add_argument("--output", default="coverage_report.html",
                        help="Report path (default coverage_report.html)")
    args = parser.parse_args()

    print("🕒 Recording Coverage & Watermark Integrity Checker")
    print("=" * 55)

    session_dirs = args.sessions
    if session_dirs is None:
        session_dirs = sorted(d for d in glob.glob("security_*") if os.path.isdir(d))
    tl_files = args.timelapse
    if tl_files is None:
        tl_files = sorted(glob.glob(f"{TL_PREFIX}*.mov"))

    if not session_dirs and not tl_files:
        print("❌ No security session folders or timelapse files found.")
        print("   Run from the recordings folder, or pass --sessions / --timelapse.")
        sys.exit(1)

    stamp_capable = HAS_PIL and HAS_PIL_LOCAL
    if args.no_stamp:
        stamp_capable = False
    elif not stamp_capable:
        print("⚠️  Pillow not available — skipping watermark presence check")

    tl_entry = None
    if tl_files:
        intervals, stamps, files_meta = [], [], []
        print(f"\n🎬 {len(tl_files)} timelapse recording(s)")
        for p in tl_files:
            if not os.path.isfile(p):
                print(f"⚠️  File not found: {p}")
                continue
            name = os.path.basename(p)
            start, end = media_interval(p, TL_PREFIX)
            if start is None:
                print(f"  ⚠️  {name}: cannot parse start time from filename — skipped")
                continue
            if end is None:
                print(f"  ⚠️  {name}: unreadable duration (corrupt? try recover_mov.py) "
                      f"— counted only at its start time")
                files_meta.append((name, start, None, False))
                continue
            intervals.append((start, end))
            files_meta.append((name, start, end, True))
            print(f"  📄 {name}: {fmt_dt(start)} → {fmt_dt(end)} ({fmt_dur((end - start).total_seconds())})")

            if stamp_capable:
                fractions = sample_stamp_presence(p, (end - start).total_seconds(),
                                                  max(args.stamp_samples, 2))
                counts, label, _badge = stamp_verdict_badge(fractions)
                print(f"      stamp: {label} ({counts})")
                stamps.append((name, start, end, True, fractions))

        merged = merge_intervals(intervals)
        gaps, micro = gaps_between(merged, args.gap_threshold)
        covered = sum((e - s).total_seconds() for s, e in merged)
        span = ((max(e for _, e in merged) - min(s for s, _ in merged)).total_seconds()
                if merged else 0)
        tl_entry = {
            "files": files_meta, "merged": merged, "gaps": gaps, "micro": micro,
            "span_start": min((s for s, _ in merged), default=None),
            "span_end": max((e for _, e in merged), default=None),
            "covered": covered, "span": span, "stamps": stamps,
        }
        if merged:
            print(f"  ✅ covered {fmt_dur(covered)} of a {fmt_dur(span)} span")
            for s, e, hole in gaps:
                print(f"  🚨 GAP {fmt_dt(s)} → {fmt_dt(e)} ({fmt_dur(hole)})")
            if micro:
                print(f"  🟠 {len(micro)} routine relaunch hole(s) below threshold")
        else:
            print("  ⚠️  no readable intervals — nothing to map")

    session_entry = None
    if session_dirs:
        print(f"\n📁 {len(session_dirs)} security session(s) — coverage via audio chunks")
        collected = collect_sessions(session_dirs)
        all_intervals = []
        total_unreadable = 0
        for d, s in collected.items():
            ctx = f"{s['audio_files']} audio, {s['triggers']} trigger clip(s)"
            if s["intervals"]:
                own = sum((e - x).total_seconds() for x, e in merge_intervals(s["intervals"]))
                print(f"  📁 {os.path.basename(d)}: {ctx} — recorded audio {fmt_dur(own)}")
            else:
                print(f"  📁 {os.path.basename(d)}: {ctx} — ⚠️ no readable audio chunks")
            if s["unreadable"]:
                print(f"      ⚠️ {s['unreadable']} audio chunk(s) unreadable")
            all_intervals.extend(s["intervals"])
            total_unreadable += s["unreadable"]

        merged = merge_intervals(all_intervals)
        gaps, micro = gaps_between(merged, args.gap_threshold)
        covered = sum((e - s).total_seconds() for s, e in merged)
        span = ((max(e for _, e in merged) - min(s for s, _ in merged)).total_seconds()
                if merged else 0)
        session_entry = {
            "n_sessions": len(collected), "merged": merged, "gaps": gaps,
            "micro": micro,
            "span_start": min((s for s, _ in merged), default=None),
            "span_end": max((e for _, e in merged), default=None),
            "covered": covered, "span": span, "unreadable": total_unreadable,
            "sessions": [(os.path.basename(d), s["audio_files"], s["triggers"])
                         for d, s in collected.items()],
        }
        if merged:
            for gs, ge, hole in gaps:
                print(f"  🚨 GAP {fmt_dt(gs)} → {fmt_dt(ge)} ({fmt_dur(hole)})")
            if micro:
                print(f"  🟠 {len(micro)} routine relaunch hole(s) below threshold")
            print(f"  ✅ audio covered {fmt_dur(covered)} of a {fmt_dur(span)} span")

    out_path = generate_html(args.output, tl_entry, session_entry, args)
    print(f"\n📊 Report saved: {out_path}")

    total_gaps = (tl_entry and len(tl_entry["gaps"]) or 0) + \
        (session_entry and len(session_entry["gaps"]) or 0)
    if total_gaps:
        print(f"🚨 {total_gaps} gap(s) ≥ {fmt_dur(args.gap_threshold)} — see the report timeline.")
    else:
        print("✅ No coverage gaps above threshold.")


if __name__ == "__main__":
    main()

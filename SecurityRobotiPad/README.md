# Security Robot — iPad

Battery-first native iPad security recorder. When armed it runs a 24-hour
profile that fits inside a single charge: **dark screen, 1 fps HEVC capture
with burned-in timestamps, in-app network blackout**.

Part of the security-robot project (sibling of the macOS `timelapse.swift` /
`timelapse_security.swift` recorders — the timestamp burn-in and sleep-stall
watchdog are ported from there).

## Why these settings

| iPad | Battery | 24h budget |
|---|---|---|
| iPad 10th gen | ~28.9 Wh | ~1.2 W average |
| iPad Pro 13" M4 | ~38 Wh | ~1.6 W average |

The screen-on draw (2.5–5 W) alone blows the budget, so when armed the app:

- sets brightness to 0 (backlight essentially off),
- stays **foreground** (idle timer disabled) so iOS never suspends it,
- throttles the camera to 1 fps at the hardware level (HEVC hardware encode),
- blocks all outbound networking (iOS has no API for real airplane mode),
- restarts the capture session via the watchdog if frames stall >12 s.

Result: roughly 0.5–0.8 W — comfortably inside budget with margin for battery
aging. Acceptance test: battery drain ≤ 4.2%/hour (`100% / 24h`).

## Build & run

1. Open `SecurityRobotiPad.xcodeproj` in Xcode (16 or newer).
2. Signing & Capabilities → select your personal team.
3. Connect an iPad (iOS 16+), select it as the run destination, and Run.
4. Grant camera permission on first launch. (The simulator has no camera —
   the UI runs but capture stays unavailable.)

## Kiosk setup (recommended before arming)

Guided Access cannot be enabled from code. On the iPad:

1. Settings → Accessibility → Guided Access → On, set a passcode.
2. In Guided Access **Options**: set Auto-Lock to **Never**.
3. Open this app, triple-click the Top button to lock it in kiosk mode.

The app detects kiosk state and shows a green "Kiosk ready" badge when active.

## Arming / disarming

- **ARM** button → 5-second countdown (tap anywhere to cancel) → the screen
  goes dark, recording starts at 1 fps, all networking is blocked.
- **Disarm** from the dark screen: double-tap anywhere → passcode prompt
  (default **1234** — change it in Settings → Security) → Disarm.
- While disarmed: live preview at 6 fps, recording off, network available.

## Recordings

- Location: Files → On My iPad → Security Robot → `Recordings/`
- Format: `rec-yyyyMMdd-HHmmss.mov`, 720p HEVC, timestamp burned into each
  frame (bottom-left, monospaced).
- Segments rotate every 15 min (configurable), oldest segments pruned beyond
  the retention limit (default 5 GB, configurable 1–10 GB).

## Meeting the 24h target

1. Charge to 100%, unplug, arm, enable Guided Access, leave overnight.
2. The app logs battery/level state changes; check Console.app filtered by
   subsystem `com.dparksports.SecurityRobotiPad`, or just read the battery
   percentage before/after a few hours and extrapolate.
3. Target: **≤ 4.2%/hour**. If you exceed it: confirm brightness really hit 0
   (LCD iPads keep a small residual draw), disable Low Power Mode conflicts,
   and keep Wi-Fi off if no remote access is needed.

## v1 limitations / roadmap

- Motion gating: motion score is computed and shown, but every frame at 1 fps
  is still encoded. Roadmap: skip encoding during long static stretches.
- No uploads while armed (network is blocked by design); add an upload-on-
  charge phase in `applyDisarmedProfile` or a charging observer.
- No background-audio fallback — the foreground/dark-screen approach was
  chosen instead (no App Store review risk of silent-audio hacks).
- No audio capture (mic adds ~0.2 W and complicates the pipeline).
- Passcode is convenience-level (UserDefaults), not Keychain-backed.

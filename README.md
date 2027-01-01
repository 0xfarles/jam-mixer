# Jam Mixer (macOS · Apple Silicon · Reference Archive)

> **Status — Reference Archive:** This repository preserves the standalone SwiftUI + Core Audio Milestone 1 prototype (working UI, lock-free 48 kHz mix engine, pre-protection metering, "Give me space" envelope, and 14-test suite). Active development has transitioned to the integrated `studio-mixer` module inside `practice-studio` (Java 25 FFM + native Core Audio `.dylib`).

Standalone 48 kHz stereo macOS mixer for balancing **Guitar** and **Groove Lab Guide** into **BlackHole 2ch → Hello A2A** while keeping the player's own room/headphone monitoring separate and steady.

## Signal Path

```text
FM9 recording pair or 48 kHz WAV ── Guitar trim / mute ──┐
                                                         ├── Master ── BlackHole 2ch ── Hello A2A
Isolated guide or 48 kHz WAV ────── Guide trim / mute ───┘                                 │
   └── Give me space (-12 dB hold / smooth release)                                        ▼
Guitar direct monitor (FM9) + optional Studio room guide ─────────────────────────── headphones
```

* **App monitoring is OFF:** Jam Mixer writes only to an explicitly armed output device (intended for `BlackHole 2ch`). It never opens any microphone in Milestone 1, never mutates macOS default input/output devices or hardware sample rates, and never automatically falls back to built-in speakers.
* **Disarmed on launch:** Startup keeps hardware output disarmed and runs an internal 48 kHz preview clock so meters, transport, and **Give me space** can be tested before transmitting audio.

## Build, Test, and Launch Commands

Run the headless automated test suite (no hardware, FM9, Studio, BlackHole, or running model required):

```sh
swift test --package-path /Users/farles/git/jam-mixer
```

Build the debug binary:

```sh
swift build --package-path /Users/farles/git/jam-mixer
```

Launch the mixer window preloaded with the local `jfugue_walk_v1` stand-in WAVs (`half.wav` on Guitar, `pad.wav` on Guide, output disarmed):

```sh
swift run --package-path /Users/farles/git/jam-mixer JamMixerApp --load-walk-demo
```

Launch the mixer window preloaded with built-in 48 kHz simulated Guitar + Guide loops:

```sh
swift run --package-path /Users/farles/git/jam-mixer JamMixerApp --load-sim-demo
```

Launch with custom 48 kHz stereo PCM WAV paths:

```sh
swift run --package-path /Users/farles/git/jam-mixer JamMixerApp --guitar-wav /Users/farles/git/mrt3-goose/data/eval/elevated_poc/jfugue_walk_v1/half.wav --guide-wav /Users/farles/git/mrt3-goose/data/eval/elevated_poc/jfugue_walk_v1/pad.wav
```

Package a double-clickable macOS `.app` bundle (`build/JamMixer.app`) and open it:

```sh
bash /Users/farles/git/jam-mixer/scripts/build_app.sh && open /Users/farles/git/jam-mixer/build/JamMixer.app
```

## Milestone 1 Controls

* **Guitar & Guide Strips:** Independently load 48 kHz 2-channel uncompressed PCM WAVs (16/24/32-bit int or 32-bit float) via **WAV…**, drag-and-drop, or the **Sources ▾** menu (which also includes local `jfugue_walk_v1` fixtures and five built-in 48 kHz simulated sources). Decoding runs strictly outside the audio callback. Invalid or non-48 kHz/non-stereo files report a clear error and silence only that strip.
* **Independent Transport:** Per-strip **Play**, **Stop**, **Restart (`|<`)**, and **Loop** leave the other strip's gain and sample position undisturbed.
* **Metering & Headroom:** Per-strip stereo L/R RMS and peak meters (`-6 dBFS` headroom marker and `0 dBFS` clip line). Master stereo sum is measured **before** the `±1.0` float boundary clamp, with a **latched overload indicator** (`OVERLOAD LATCHED`) and a **large Master Mute**.
* **Give Me Space:** Hold click on **HOLD · GIVE ME SPACE** (or hold **Spacebar** while the window is active) to apply a smooth temporary dB offset to Guide (`-12.0 dB` over `500 ms` ease-down and `1.00 s` release by default; all three values editable live). Releasing early reverses continuously from the instantaneous offset. Losing window/app focus automatically releases any held gesture. The underlying Guide fader and mute remain intact.

## Routing Checklist Before Arming BlackHole 2ch → Hello A2A

1. **Silence competing BlackHole writers:** With the FM9 disconnected, turn **OFF** `Main` on Input 1 in Ladiocast (so the MacBook mic is not sent to BlackHole) or quit Ladiocast. Turn **OFF** Practice Studio's direct `BlackHole 2ch` send when Jam Mixer owns the guide.
2. **Verify 48 kHz format:** In macOS **Audio MIDI Setup**, confirm `BlackHole 2ch` is set to `48,000.0 Hz`, `2 ch`. (Jam Mixer checks this read-only and refuses to arm if mismatched rather than altering system settings.)
3. **Prevent feedback:** Set Hello A2A's **Input** to `BlackHole 2ch` (48 kHz stereo) and Hello A2A's **Output** to your headphones or speakers — **never** back to `BlackHole 2ch`.
4. **Arm & check isolation:** In Jam Mixer, confirm `BlackHole 2ch` is selected in the top-right output menu, click **DISARMED → ARMED**, and verify on Hello A2A's **input** meter:
   * Guitar playing alone (`Guide` stopped or muted)
   * Guide playing alone (`Guitar` stopped or muted)
   * Both playing together while holding and releasing **Give me space**
   * **MASTER MUTE** engaged (A2A input meter falls completely quiet; note the generated band may continue free-running briefly after input falls silent)

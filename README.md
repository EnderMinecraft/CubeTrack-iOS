# CubeTrack

Real-time Rubik's Cube camera tracker, virtual 3D cube modeler, and solve analyzer for **iOS 16+**, featuring a clean, minimalistic OLED-first interface inspired by [CubeTime](https://github.com/CubeLabsNZ/CubeTime).

## Features

- **Real-Time Camera Capture & Tracking**: Uses `AVFoundation` (`60fps` pixel buffer pipeline) with CIE LAB color classification and temporal debouncing to capture the initial 54-sticker cube state and detect live layer turns (`U, R, F, D, L, B`, primes, and double turns).
- **In-Memory 3D Virtual Cube**: Full 54-sticker `CubeState` permutation model mirrored in real time onto an interactive `SceneKit` 3D cube.
- **Solve Replay**: Step-by-step 3D playback from the captured initial state with play/pause, timeline scrubbing, variable speed (`0.5x`–`4x`), and Raw vs. Optimized comparison.
- **Move Optimization**: Algebraic cancellation/merging (`R R'` -> empty, `R R` -> `R2`, opposite-face commutation) plus an iterative-deepening reduction pass.
- **State Breakdown & TPS**: Tracks overall TPS, peak rolling TPS, per-move step latency, 2D cube net snapshots at every move, and automatic CFOP phase splits (Cross, F2L, OLL, PLL).
- **Simulation / Manual Mode**: Built-in scramble generator and face-turn controls for testing tracking, replay, optimization, and stats without a physical cube.

## Building with GitHub Actions

Push this repository to GitHub. The included `.github/workflows/build-ipa.yml` workflow automatically runs on `macos-15`, generates `CubeTrack.xcodeproj` via `xcodegen`, builds an unsigned Release `.ipa`, and uploads `CubeTrack-unsigned.ipa` as a workflow artifact.

### Local Build

```bash
brew install xcodegen
xcodegen generate
open CubeTrack.xcodeproj
```

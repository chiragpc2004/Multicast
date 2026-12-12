# MultiCast architecture

## The pipeline

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/architecture-dark.svg">
  <img alt="Real-time threads in C (capture, fan-out, per-device ring, resampler, PI drift loop, AUHAL) above a Swift main-actor control plane, connected only through atomics" src="docs/images/architecture-light.svg" width="100%">
</picture>

| Component | File(s) | Role |
|---|---|---|
| AudioDeviceService | `Audio/AudioDeviceService.swift`, `Audio/CoreAudioHelpers.swift` | HAL enumeration (`kAudioHardwarePropertyDevices`), transport type, UID, rate, channels, alive state, reported latency. Listens for device list, default output, alive, rate and stream config changes. |
| AudioEngine | `Audio/AudioEngine.swift`, `Audio/DeviceOutput.swift` | One `kAudioUnitSubType_HALOutput` per device and one ring plus resampler per device. Owns the fan-out. |
| SyncController | `Audio/SyncController.swift` + `Core/mc_core.c` | Alignment math (targets from reported latency and trims) plus health monitoring (heartbeat, capture liveness, silence). The drift loop itself runs in C, per device. |
| CaptureService | `Capture/*.swift` | `AudioCaptureSource` protocol. Implementations: `ProcessTapCapture` (primary), `ScreenCaptureKitCapture`, `TestToneSource`. A future AudioServerPlugIn source plugs in here. |
| PresetStore | `Support/PresetStore.swift` | Named device sets with their volumes and trims. |
| MenuBarView | `UI/*.swift` | Popover, device rows, onboarding, settings. |
| Recovery | `Support/OutputRestoreGuard.swift`, `Audio/AggregateDeviceFactory.swift` | Saves and restores the default output; destroys leftover aggregates after a crash. |

## Why a process tap, not ScreenCaptureKit, is the primary capture path

ScreenCaptureKit (SCK) hears system audio, but it **cannot stop macOS from also playing it** on the default output. With SCK as the primary path, the default device would get the audio twice: once from macOS directly, and once from MultiCast about 40 ms later. The only fixes are an audio driver, or making one selected device the default and accepting that it can't be delayed.

macOS 14.2 added **Core Audio process taps**. A global tap that excludes our own process, with `muteBehavior = .mutedWhenTapped`, captures the full system mix *and silences it at the source* while we read it. MultiCast's own outputs are excluded, so they are unaffected. This gets the "MultiCast is the output" behaviour without a driver, so it is the primary path:

- `Automatic` → process tap on 14.2+, SCK on 14.0–14.1.
- SCK remains selectable, with the anchor-device compromise explained in the UI.
- The system Multi-Output aggregate (`kAudioAggregateDeviceIsStackedKey = 1`) is the third fallback.

All three sit behind `AudioCaptureSource` and write into the same fan-out.

## Real-time safety

Everything CoreAudio calls on its I/O threads is in `Core/mc_coreaudio.c` and `Core/mc_core.c`:

- **No Swift.** The render callback (`mc_auhal_render`) and the capture IOProc (`mc_tap_ioproc`) are C functions. Swift passes them in as exactly-typed function-pointer constants. No retain/release, exclusivity checks or metadata lookups can happen inside an IOProc.
- **No locks, allocation or logging.** Rings are SPSC with acquire/release atomics on 64-bit monotonic positions, and power-of-two capacity, so indexing is a mask. Statistics are published with a seqlock. Gain and target are relaxed atomics read once per callback.
- **Route changes are RCU-style.** `mc_fanout_set_routes` swaps the table pointer, then waits (on the main thread, sleeping) until the producer is not inside `write()`. Only then can the old table, and any consumer removed from it, be freed. Teardown order is always: remove from routes → stop and dispose the AU (synchronous; no more callbacks) → free the consumer.
- **Overflow and underrun policy.** The producer never overwrites unread data; excess frames are counted. A consumer that runs dry outputs silence and re-primes. It never plays stale or garbage samples.

## Clock drift correction

Every device has its own crystal. 100 ppm of drift is 6 ms per minute, so without correction two speakers audibly separate within minutes. Each consumer runs its own loop:

1. **Measure.** "How much audio is buffered for this device right now?" Raw ring fill is a poor measure. It is a sawtooth that jumps by a whole capture block (≈10 ms) whenever the producer writes, beating slowly against the device's own buffer size. So the producer **stamps** every write with host time, and the consumer extrapolates the producer's position to the moment its own buffer will be played:
   `fill = stamp_pos + (t_present − t_stamp)·rate − read_pos`.
   In the simulation it cut ratio wobble from ±150 ppm to 0.3 ppm.
2. **Control.** A PI controller drives `c`, the playback-speed correction. The resampler advances `src_rate/dst_rate · (1 + c)` input frames per output frame. With `R` = source rate, the loop is `e'' + R·kp·e' + R·ki·e = 0`. The defaults give ωn = 0.15 rad/s and ζ = 0.9, a slow (~40 s), barely overshooting loop that can't be heard. `|c|` is clamped to 2000 ppm (≈3.5 cents worst case, during large trims only). Anti-windup uses conditional integration.
3. **Resample.** 4-point Catmull-Rom (Hermite) interpolation, exact for linear signals. When source and device rates match and correction is off, the path is bit-exact pass-through. The same stage also converts between rates (e.g. 48 k capture to a 44.1 k headset), so no separate AU converter is needed.
4. **Big jumps.** If the error exceeds about 40 ms plus two device blocks (a large trim, or recovery from a stall), the consumer drops the excess or re-primes with silence immediately rather than slewing for tens of seconds. These events are counted and shown.

This is a varispeed resampler implemented in C rather than with `kAudioUnitSubType_Varispeed`. That keeps it testable away from the device and keeps the whole real-time path in one place.

## Latency alignment

For each device `d`: sound leaves at `target_d + hal_d`, where `hal_d` is the latency the HAL reports (device + safety offset + stream). We want `P + trim_d`, so

```
target_d = base + (trim_d − hal_d) − min_k(trim_k − hal_k)
```

The device with the most hardware latency gets the base buffer; the others wait for it. The base is never below 1.5 device buffers + 12 ms. The trims (the ±200 ms sliders) are stored per device **UID**. The Multi-Output fallback applies the same numbers as `kAudioSubDeviceExtraOutputLatencyKey` frames.

## Failure handling

| Situation | Detected by | Response |
|---|---|---|
| Device disconnected | device-list listener, `DeviceIsAlive` | remove output, `lost` badge and banner "macOS disconnected X — reconnect in System Settings"; re-added automatically when the UID reappears |
| macOS stops sending to a device (A2DP stream dropped) | heartbeat: no render for 1.5 s | remove, then retry with back-off 0.5 → 30 s; after 8 failures, `failed` with an explanation |
| AU refuses to start (second A2DP stream refused) | `AudioOutputUnitStart` error | same retry path |
| Sample rate or channel layout change | rate and stream-config listeners | rebuild that one output |
| Capture clock device vanishes / SCK stops | capture frame counter stalls for 2 s, or SCK delegate | restart capture (new clock); give up after 5 |
| Permission denied / nothing playing | 15 s of silence on all outputs | informational banner linking to Privacy |
| User picks another output while in fallback | default-output listener | step aside; nothing is overridden |
| Sleep / wake | NSWorkspace notifications | pause, then resume 3 s after wake |
| Quit, SIGTERM, SIGINT | `willTerminate`, dispatch signal sources | ordered teardown; restore default output if we changed it |
| Crash / `kill -9` | `restore.active` flag still set at launch | destroy leftover `app.multicast.*` aggregates; restore the previous default output if we changed it |

## Tests

- `Tests/Core/test_core.c`: 996 checks. Ring order, wraparound, overflow, mono and non-interleaved input, a threaded SPSC stress test (3 M frames), stamps, PI tracking across ±1000 ppm, overshoot, clamping and windup, bit-exact pass-through, resampler exactness, underrun handling, downmix, gain ramps, hard resync, route swaps under load, and the test-tone clock.
- `Tests/Core/sim_two_clocks.c`: the integration harness with **two file-based virtual outputs**. Event-driven simulation of independent drifting clocks, 20 minutes, with a timestamp ramp carried through the audio to measure true end-to-end latency per device. Writes WAVs.
- `Tests/MultiCastTests`: XCTest versions of the ring and PI tests, a 4-minute two-clock simulation, alignment math, battery parsing and presets.

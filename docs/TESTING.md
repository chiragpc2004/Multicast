# Testing MultiCast

## Automated

| Suite | Command | What it covers |
|---|---|---|
| C core unit tests | `make core-test` | 996 checks: ring buffer ordering, wrap-around and overflow; threaded SPSC stress; drift controller tracking, overshoot, clamping and wind-up; bit-exact pass-through; resampler exactness; underrun handling; gain ramps; hard resync; route swaps under load; test-tone clock |
| Sanitizers | `make core-sanitize` | The same suite under AddressSanitizer, UndefinedBehaviorSanitizer and ThreadSanitizer |
| Two-clock simulation | `make core-test` (runs after the unit tests) | Two file-backed virtual outputs on independent drifting clocks (48 kHz +100 ppm, 44.1 kHz −150 ppm) for 20 simulated minutes; measures true end-to-end latency per device; writes WAVs to `Tests/Core/out/` |
| XCTest | `make test` | Ring buffer, drift controller, a 4-minute two-clock run, alignment maths, battery parsing, presets |

Simulation pass criteria (current results):

```
aligned (120–600 s):        worst |A−B| = 0.000 ms
B +25 ms trim:              worst error  = 0.002 ms
A +150 ms trim (resync):    worst error  = 0.004 ms
drift estimate:             A −70.0 ppm (true −70.0), B +180.0 ppm (true +180.0)
ratio wobble:               ±0.3 ppm
underruns / overflows:      0 / 0
```

## Manual (real devices)

1. `make run`, complete the setup checklist and allow System Audio Recording.
2. Connect two Bluetooth devices, tick both, enable **Test tone**, press **Play**. Both rows should
   show `playing` and a drift reading within roughly ±300 ppm.
3. Trim one device until the beeps fuse. Disable the test tone, play music for 30 minutes:
   alignment holds and each row's *buffer* value stays within ~±1 ms.
4. Power one device off: a "macOS disconnected…" banner appears and the other keeps playing.
   Power it on: it rejoins within a few seconds.
5. Sleep and wake the Mac: routing resumes.
6. In *System Multi-Output* mode, `kill -9` MultiCast, then relaunch: the previous default output is
   restored and no `MultiCast Output` device is left behind in Audio MIDI Setup.

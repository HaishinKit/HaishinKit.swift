# HaishinKit for Swift: streaming compatibility report

**Tested November 30, 2026 (Japan time)** · <doc:streaming-compatibility-ja>

**Target: 2.3.3 candidate, untagged at measurement.** Main/B-frame presentation ordering remains unresolved. Decoded video and stereo audio were verified on six H.264 routes and the supported AV1/VP8/VP9 routes below. Audio ownership and playback-startup fixes were retested; complete B-frame ordering is separate work.

## Why this report matters

Support for the same protocol does not guarantee the same behavior across services. A connection can succeed while publishing or audio playback fails. Past reports include:

- [HaishinKit.kt #448](https://github.com/HaishinKit/HaishinKit.kt/issues/448): an extra RTMP command argument prevented publishing to Cloudflare Stream.
- [HaishinKit.swift #1540](https://github.com/HaishinKit/HaishinKit.swift/issues/1540): SRT audio was reported missing on Mux and later confirmed working after a fix.

These cases make tests against real streaming services necessary, including received video and audio. To sustain this testing and publish the results, we ask corporate sponsors to help cover paid service subscriptions and streaming traffic.

## Test conditions

- arm64 Mac, macOS 27.2.1 (26B131), Xcode 27.2. Publisher and receiver used the same Mac.
- MediaMTX 1.21.4 and Cloudflare Stream. SDK receivers, except Cloudflare HLS decoded by FFmpeg 9.0.2.
- Shared 60-second clip, with runtime timestamps and frame numbers. SDR 1280×720, 30 fps, 3 Mbps target, two-second keyframe interval.
- H.264 Baseline 3.1 without B-frames unless stated. AOM/VPX factories registered application-wide for AV1/VP8/VP9 selection.
- 48 kHz stereo, 128 kbps target: AAC-LC for RTMP/SRT, Opus for WHIP. Left 440 Hz; right 880 Hz.
- Local publication 35–50 s, reception 20 s (30 s for Main). Cloudflare publication 50 s, HLS 15 s of media, WHEP reception 20 s. Routes ran sequentially.

## H.264: local and hosted services

### MediaMTX

| Route | Video / audio | Valid markers | Median ms | p95 ms | Max ms |
|---|---|---:|---:|---:|---:|
| MediaMTX RTMP → RTMP | Decoding verified | 544 | 109.1 | 113.0 | 116.5 |
| MediaMTX SRT → SRT | Decoding verified | 544 | 386.5 | 391.2 | 395.3 |
| MediaMTX WHIP → WHEP | Decoding verified | 547 | 89.6 | 93.6 | 98.0 |

### Cloudflare Stream

| Route | Video / audio | Valid markers | Median ms | p95 ms | Max ms |
|---|---|---:|---:|---:|---:|
| Cloudflare RTMPS → HLS | Decoding verified | 270 | 25011.4 | 31574.0 | 32001.2 |
| Cloudflare SRT → HLS | Decoding verified | 329 | 9575.5 | 12913.2 | 13437.0 |
| Cloudflare WHIP → WHEP | Decoding verified | 544 | 112.0 | 116.7 | 124.2 |

![H.264 median and p95 latency by route, with separate axes and units.](streaming-local-hosted-latency.png)

Latency is timestamp overlay to decoded video, before display. HLS includes buffering and catch-up decoding and cannot be compared directly with SDK callback performance. Panels use separate axes and units.

## AV1 / VP8 / VP9

| Route | Video / audio | Valid markers | Median ms | p95 ms | Max ms |
|---|---|---:|---:|---:|---:|
| MediaMTX AV1 / Enhanced RTMP | Decoding verified | 544 | 37.4 | 41.7 | 42.7 |
| MediaMTX VP9 / Enhanced RTMP | Decoding verified | 550 | 19.1 | 22.3 | 65.0 |
| MediaMTX VP8 / WHIP → WHEP | Decoding verified | 574 | 13.7 | 16.3 | 18.1 |
| MediaMTX VP9 / WHIP → WHEP | Decoding verified | 550 | 16.8 | 20.8 | 42.2 |

![Verified latency observations for additional codecs.](streaming-codec-latency.png)

VP8 over RTMP was attempted, but MediaMTX 1.21.4 rejected fourCC `vp08`. That route remains unverified and is not counted as a success. AV1/VP9 Enhanced RTMP and VP8/VP9 RTC routes passed. Additional codecs were not tested against Cloudflare. These are not equal-quality comparisons or throughput guarantees.

## Main profile and presentation order

Independent inspection of the MediaMTX RTMP read stream confirmed Main, Level 3.1, 1280×720. B-frame disabling yielded B=0; enabling yielded B=132 of 180 inspected frames. Packet PTS/DTS and composition offsets were inspected on `73a09ab4`; the later `36711adf` change only affects SDK video reception, leaving this publisher unchanged.

### MediaMTX

| Route | Reordering allowed | Valid markers | Backsteps | Measured source |
|---|---|---:|---:|---|
| MediaMTX RTMP → RTMP | false | 844 | 0 | `36711adf` |
| MediaMTX RTMP → RTMP | true | 864 | 191 | `36711adf` |

Before the startup-clock fix, source frame numbers stepped backward 399 times in a 30-second receive window. The current clock-only measurement contains 191 marker/PTS backsteps across 864 valid markers. Video and audio decoded, but this Main/B-frame route fails the presentation-order criterion. Earlier PTS are accepted rather than discarded; complete ordering with seek and timestamp-wrap handling is deferred to a separate PR. The previous zero-backstep result came from the withdrawn filter and is not evidence for the current candidate.

![Presentation order before and after the startup-clock change; backsteps remain.](streaming-main-frame-order.png)

### Cloudflare Stream

Both requested-Main HLS cases passed on the second receive attempt, after an initial receiver startup failure. Cloudflare ingress SPS was not observed; received HLS does not establish the ingress profile.

| Route | Reordering allowed | Valid markers | Backsteps | Measured source |
|---|---|---:|---:|---|
| Cloudflare RTMPS → HLS | false | 270 | 0 | `c1fb6dc0` |
| Cloudflare RTMPS → HLS | true | 222 | 0 | `c1fb6dc0` |

## Restart and initial reception

Local H.264 RTMP/SRT/WHIP each passed twice on the same server/path, stopping and creating a new Session between publications. This is not forced network loss or automatic reconnection of the same Session.

| Route | First video, s | First audio, s | Audio boundary |
|---|---:|---:|---|
| Cloudflare RTMPS → HLS | 20.780 | 20.790 | PCM file write |
| Cloudflare SRT → HLS | 5.145 | 5.154 | PCM file write |
| Cloudflare WHIP → WHEP | 3.383 | 1.371 | Decoded callback |

Times start at the receive request. HLS audio means first PCM-file write; WHEP means decoded callback. RTMPS HLS required a retry after startup failure. The table starts at the successful request and excludes the failed attempt's duration.

## Callback intervals

![Monotonic-clock intervals between decoded-video callbacks; dashed line marks 33.3 ms at 30 fps.](streaming-callback-intervals.png)

HLS catch-up decoding is excluded. Axis ranges may differ. Callback timing does not measure physical display smoothness, freezes, audio latency or A/V synchronization.

## Defects found and fixes

- [#2031](https://github.com/HaishinKit/HaishinKit.swift/pull/2031): restore source compatibility for a 2.3.2 `VideoCodecSettings.init` function reference.
- [#2032](https://github.com/HaishinKit/HaishinKit.swift/pull/2032): retain each RTMP AAC packet and timestamp before asynchronous decoding. AV1/VP9 routes that failed the audio-tone criterion passed after the fix.
- [#2033](https://github.com/HaishinKit/HaishinKit.swift/pull/2033): the video-only startup clock. The retrograde-frame filter is withdrawn; AudioPlayer clock behavior and acceptance of earlier PTS are preserved.

## Measurement definitions and limits

- Same Mac clock, 1 ms timestamp-marker resolution; clock-adjustment uncertainty is unmeasured. Percentiles use nearest rank.
- Acceptance checks publishing completion, advancing markers without backsteps, PCM duration, RMS and left/right tones in a central one-second window. This is not a whole-stream video/audio loss audit.
- Charts use the last receive window for repeated local trials, not pooled samples. Separate windows include run-to-run variability.
- Physical devices, HDR/10-bit, forced software fallback on AV1-incapable hardware, display/speaker output, A/V sync, long-running behavior and network loss were not tested. The selected AV1 receive decoder was not independently identified.
- These are observations in the stated environment, not provider certification or production guarantees. Cloudflare's deployed version was not recorded.

## Reproduction and measured sources

- Remeasured SDK receive routes: [`36711adf`](https://github.com/HaishinKit/HaishinKit.swift/commit/36711adf8b03b2f2df14fb964cdb4b3edcd94dae), including #2031–#2033. Cloudflare RTMPS/SRT HLS observations use [`80086898`](https://github.com/HaishinKit/HaishinKit.swift/commit/800868989f8ea11aa297611b36406b099b4e1b86). Cloudflare Main/HLS observations use `c1fb6dc0`. The later SDK video-receive-only change does not affect those publications or HLS decoding.
- The rejected VP8/RTMP attempt used `c1fb6dc0`; it was not rerun on `36711adf` and is not a successful receive route.
- Fixture generator: `578c0aa845e1eaf98fa3d1e7c6ebc35506eaae4c`; SHA-256 `9586eb2dc7f64adb3d423a98b1ff451e1d03d9df0a227da01608eca95f16cfd1`. The same verified fixture was reused.
- [View sanitized measurements](https://github.com/HaishinKit/HaishinKit.swift/blob/4f8e546cf8a1b9a75da4aa5fd68a7fab835fbef5/HaishinKit/Sources/Docs.docc/Resources/streaming-2.3.3-measurements.json).
- Pin sources, verify the fixture hash, run routes sequentially, and retain PTS/marker order, PCM checks and retries. Graphs use sanitized numeric observations. Endpoints, credentials and recordings are excluded.

## Support this work

The service subscriptions needed for this report are funded by sponsorship. We plan to use support through [GitHub Sponsors](https://github.com/sponsors/shogo4405) for service fees, streaming and data transfer, devices, mobile connectivity, testing, and report writing. Results will be public, with updates at the same URL for each minor release. Previous editions remain in Git history.

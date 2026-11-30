# Streaming compatibility

**2.3.3 candidate · main `0f91f162` · measured 2026-11-30 · no release tag.**

This rerun includes the RTMP playback buffer and MPEG-TS timestamp fixes merged in #2037 and #2036. Success below requires advancing video markers, no marker/PTS backsteps where measured, and verified decoded stereo PCM. A successful connection alone is insufficient. Failures and unsupported combinations are retained.

## Conditions and boundaries

- Swift on arm64 macOS 27.2.1, Xcode 27.2; localhost MediaMTX 1.21.4. Cloudflare Stream uses the existing test input and is reported separately.
- Common Swift-generated SDR source: 1280×720, 30 fps, approximately 3 Mbps, keyframe interval 2 seconds. AAC 48 kHz stereo for RTMP/SRT; Opus for WHIP. Audio verification uses L=440 Hz / R=880 Hz.
- An `AudioPlayer` was attached for SDK playback. Frame measurements observe `StreamOutput` after the existing PTS-sorted `MediaLink` queue. Audio metrics observe decoded PCM, not audible speaker output. Player-clock advancement, display scanout, perceptual A/V sync, HDR, real devices, long-running wrap and loss resilience were not measured.
- Runtime marker-to-output latency uses the same Mac clock and a 1 ms marker. Clock-adjustment uncertainty is unmeasured. Cloudflare RTMPS/SRT are observed through FFmpeg HLS decode; WHIP is observed through SDK WHEP. HLS buffering/catch-up and SDK playback timing are different boundaries.

## Local basic routes and restart

Each route was stopped and republished once. Both iterations passed.

| Route / condition | Result | Frames | Marker / PTS backsteps | Latency median / p95, ms |
|---|---|---:|---:|---:|
| h264-rtmp · 1 | Pass | 547 | 0 / 0 | 17.5 / 23.4 |
| h264-rtmp · 2 | Pass | 553 | 0 / 0 | 17.0 / 21.7 |
| h264-srt · 1 | Pass | 568 | 0 / 0 | 297.9 / 313.4 |
| h264-srt · 2 | Pass | 545 | 0 / 0 | 297.9 / 307.7 |
| h264-whip · 1 | Pass | 577 | 0 / 0 | 17.2 / 24.6 |
| h264-whip · 2 | Pass | 576 | 0 / 0 | 17.0 / 23.1 |

## Additional codecs

| Route / condition | Result | Frames | Marker / PTS backsteps | Latency median / p95, ms |
|---|---|---:|---:|---:|
| av1-rtmp · 1 | Pass | 557 | 0 / 0 | 13.4 / 17.1 |
| vp8-rtmp · 1 | Failed / unverified | — | — / — | — / — |
| vp9-rtmp · 1 | Pass | 562 | 0 / 0 | 10.1 / 14.8 |
| vp8-whip · 1 | Pass | 574 | 0 / 0 | 10.5 / 14.0 |
| vp9-whip · 1 | Pass | 574 | 0 / 0 | 9.8 / 14.5 |
| hevc-srt-nob-corrected · 1 | Pass | 846 | 0 / 0 | 294.1 / 309.1 |
| hevc-srt-b-corrected · 1 | Failed / unverified | 850 | 213 / 213 | 354.1 / 433.2 |

MediaMTX rejected RTMP VP8 with `unsupported fourCC: vp08`; that server combination remains unverified, while VP8 WHIP/WHEP passed. HEVC without B-frames passed after correcting the test setup: the initial trial selected the common codec-factory path, which does not carry the VideoToolbox-specific reordering preference. That invalid no-B trial actually contained B-frames and is excluded from acceptance. The corrected trial uses the existing profile-based VideoToolbox path, and independent TS inspection confirms B=0. This was a test-tool correction, not an SDK timestamp fix.

HEVC/SRT with B-frames is a separate diagnostic row above. A decoded-media result must not be mistaken for ordered or smooth playback.

## RTMP Main and buffering

| Route / condition | Result | Frames | Marker / PTS backsteps | Latency median / p95, ms |
|---|---|---:|---:|---:|
| main-no-b-buffer0 · 1 | Pass | 846 | 0 / 0 | 17.5 / 25.3 |
| main-b-buffer0 · 1 | Failed / unverified | 876 | 396 / 396 | 81.5 / 136.7 |
| main-b-buffer300 · 1 | Pass | 847 | 0 / 0 | 383.7 / 436.1 |
| main-b-buffer300 · 2 | Pass | 843 | 0 / 0 | 379.3 / 434.0 |

Independent inspection confirmed H.264 Main, Level 3.1, 1280×720: no-B produced B=0, and the unbuffered B-frame case contained B=132 of 180 inspected frames. Without buffering, the latter had 396 marker/PTS backsteps across 876 frames. With `try await stream.setBufferTime(0.3)` before playback, both short trials passed (847 and 843 frames, zero backsteps). A finite window does not guarantee ordering of later arrivals. Per-frame residence can batch output into one display tick, and a view may draw only its latest frame. No earlier frame is discarded to hide a backstep.

![Source frame order at RTMP queue output.](streaming-main-frame-order.png)

## Cloudflare Stream

| Route / condition | Result | Frames | Marker / PTS backsteps | Latency median / p95, ms |
|---|---|---:|---:|---:|
| h264-rtmps | Pass | 270 | 0 / — | 26866.3 / 31992.4 |
| h264-srt | Pass | 449 | 0 / — | 10238.5 / 13753.6 |
| h264-whip | Pass | 546 | 0 / 0 | 23.6 / 29.5 |
| main-no-b-rtmps | Pass | 270 | 0 / — | 23526.7 / 30709.6 |
| main-b-rtmps | Pass | 447 | 0 / — | 9337.6 / 11717.9 |

RTMPS Baseline HLS required a second receive attempt; its latency/startup figures describe that successful request and exclude the failed first startup. Main is the requested encoder profile; hosted ingress SPS/slice types were not independently inspected. HLS output success does not prove the same order in native RTMP playback. Missing HLS PTS-order metrics are unmeasured, not zero.

![Local SDK output and hosted HLS/WHEP latency; separate boundaries and axes.](streaming-local-hosted-latency.png)

![Additional local codec output latency.](streaming-codec-latency.png)

## OBS HEVC/SRT comparison

OBS VideoToolbox sent HEVC Main 1280×720 with B-frames. The SDK received 871 frames with zero output-PTS backsteps. No known source marker was present, so image-counter order was unmeasured. A separate MediaMTX SRT-read TS capture decoded 875 frames (I=16, B=644, P=215) without FFmpeg/ffprobe warnings. Packet DTS and FFmpeg-decoded PTS were monotonic; PTS−DTS was 0 through approximately 232 ms.

A diagnostic HaishinKit common-factory HEVC B-frame send also produced no FFmpeg warnings or negative PTS−DTS, but native SDK playback had 212 backsteps across 846 frames. These observations do not establish that adding another timestamp offset is necessary. Both TS captures are from MediaMTX's SRT read output, not byte-for-byte OBS or SDK publisher ingress. The actual display and the cause of the different native playback result remain unconfirmed.

## Output intervals and evidence

![SDK output callback intervals, not screen freezes; independent axes.](streaming-callback-intervals.png)

The dashed line is 33.3 ms for 30 fps. Output batches and callback gaps are not physical display-freeze counts. PCM checks use a central one-second tone/RMS window plus sample counts; they are not a whole-stream audio-loss audit.

[Sanitized measurement data](https://github.com/HaishinKit/HaishinKit.swift/blob/b22592b79447a00637c89507985143dddc10b7c6/HaishinKit/Sources/Docs.docc/Resources/streaming-2.3.3-measurements.json) records each trial separately, including failures and missing values. Candidate SDK: `0f91f1624bd7d1c953b4a6a9824d935b6ccb9f90`; common source SHA-256: `9586eb2dc7f64adb3d423a98b1ff451e1d03d9df0a227da01608eca95f16cfd1`. Verification tools and raw diagnostics stay private. No keys, endpoint URLs, raw wall-clock timestamps or recordings are included.

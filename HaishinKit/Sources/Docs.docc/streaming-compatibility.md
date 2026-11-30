# Streaming compatibility

**2.3.3 candidate · merged main `3f209822` · measured 2026-11-30 · no release tag.**

This rerun follows the merge of SRT playback buffering (#2039) and timestamp-prefix wrapping (#2040), together with RTMP buffering (#2037) and the timestamp low-bit correction (#2036). The supported acceptance conditions passed 21/21 trials. Unbuffered B-frame controls are shown separately and excluded from that configured-buffer acceptance count.

## Conditions and limits

- arm64 macOS 27.2.1, Xcode 27.2; localhost MediaMTX 1.21.4 and the existing Cloudflare Stream test input, reported separately.
- Same Swift-generated SDR source: 1280×720 at 30 fps, approximately 3 Mbps, keyframe interval 2 seconds. RTMP/SRT use AAC 48 kHz stereo; WHIP uses Opus. Decoded PCM is checked against L=440 Hz / R=880 Hz.
- Basic/additional SDK receive requests last 20 seconds; Main/B-frame requests last 30 seconds. Hosted HLS requests last 15 seconds and WHEP 20 seconds. Actual decoded observation windows can be shorter because startup is included; frame counts are not directly comparable FPS measurements.
- SDK receivers attach `AudioPlayer`; video is observed at `StreamOutput` after the existing PTS-sorted `MediaLink` queue. Audio metrics describe decoded PCM. A zero buffer retains the legacy ten-PCM-buffer audio startup rule.
- Every stop/republication trial uses a fresh connection and stream. Same-instance close/change/play races and duplicate receiver loops are known, deferred review findings in #2039; these trials do not verify that path. Mid-stream frame/packet loss and insufficient receiver bandwidth are deferred by request.
- Physical display, audible output, player-clock progress, perceptual A/V sync, HDR, real devices, long-running timestamp wrap and loss resilience are unmeasured. A finite window cannot guarantee ordering of every late frame. Per-frame waiting can batch outputs, and a view may draw only the latest image in a display tick.

## Local basic routes and restart

| Route / condition | Result | Frames | Marker / PTS backsteps | Median / p95 latency, ms |
|---|---|---:|---:|---:|
| h264-rtmp · 1 | Pass | 552 | 0 / 0 | 16.3 / 22.0 |
| h264-rtmp · 2 | Pass | 550 | 0 / 0 | 16.3 / 22.7 |
| h264-srt · 1 | Pass | 547 | 0 / 0 | 297.1 / 318.1 |
| h264-srt · 2 | Pass | 547 | 0 / 0 | 296.2 / 309.9 |
| h264-whip · 1 | Pass | 570 | 0 / 0 | 15.6 / 20.2 |
| h264-whip · 2 | Pass | 579 | 0 / 0 | 16.2 / 35.5 |

## Additional local codecs

| Route / condition | Result | Frames | Marker / PTS backsteps | Median / p95 latency, ms |
|---|---|---:|---:|---:|
| av1-rtmp · 1 | Pass | 547 | 0 / 0 | 13.6 / 18.8 |
| vp9-rtmp · 1 | Pass | 551 | 0 / 0 | 9.4 / 45.3 |
| vp8-whip · 1 | Pass | 547 | 0 / 0 | 10.6 / 14.9 |
| vp9-whip · 1 | Pass | 573 | 0 / 0 | 9.7 / 21.9 |
| hevc-srt (no B) · 1 | Pass | 569 | 0 / 0 | 299.7 / 366.3 |

RTMP/VP8 is excluded: unchanged MediaMTX 1.21.4 rejected `vp08` in the earlier `0f91f162` matrix. It was not retried or counted as successful in this rerun. VP8 WHIP/WHEP is tested separately. HEVC uses the profile-based VideoToolbox path so the requested B-frame control is applied; the earlier common-factory no-B setup error is not reused as acceptance evidence. AV1's hardware/software decoder selection was not independently identified.

## B-frame playback and 300 ms buffering

Before playback, use `try await stream.setBufferTime(0.3)` on RTMPStream or SRTStream. The configured duration is seconds in 0...1, defaults to zero, and is distinct from SRT socket latency.

| Route / condition | Result | Frames | Marker / PTS backsteps | Median / p95 latency, ms |
|---|---|---:|---:|---:|
| main-no-b-buffer0 · 1 | Pass | 870 | 0 / 0 | 17.0 / 23.7 |
| main-b-buffer0 · 1 | Control: order fails | 856 | 376 / 376 | 85.1 / 135.8 |
| main-b-buffer300 · 1 | Pass | 843 | 0 / 0 | 396.5 / 444.2 |
| main-b-buffer300 · 2 | Pass | 847 | 0 / 0 | 395.4 / 441.2 |
| hevc-b-buffer0 · 1 | Control: order fails | 865 | 328 / 328 | 385.6 / 1202.7 |
| hevc-b-buffer300 · 1 | Pass | 841 | 0 / 0 | 694.7 / 736.4 |
| hevc-b-buffer300 · 2 | Pass | 835 | 0 / 0 | 694.8 / 737.8 |

Zero-buffer B-frame rows are explicit comparison controls. The 300 ms rows are the acceptance conditions and include stop/republication. Source markers and PTS are both checked; no retrograde frame filter is used. These results establish queue-output behavior in the recorded windows, not a universal B-frame or display-smoothness guarantee.

![First 100 B-frame outputs; count annotations cover each complete trial.](streaming-main-frame-order.png)

## Cloudflare Stream

| Route / condition | Result | Frames | Marker / PTS backsteps | Median / p95 latency, ms |
|---|---|---:|---:|---:|
| h264-rtmps | Pass | 270 | 0 / — | 25995.8 / 32005.1 |
| h264-srt | Pass | 449 | 0 / — | 12666.3 / 16253.8 |
| h264-whip | Pass | 547 | 0 / 0 | 24.5 / 33.5 |
| main-no-b-rtmps | Pass | 270 | 0 / — | 25827.8 / 32486.6 |
| main-b-rtmps | Pass | 447 | 0 / — | 11739.5 / 13761.9 |

RTMPS/SRT are observed through FFmpeg HLS decoding; WHIP is observed through SDK WHEP. HLS buffering and catch-up are different from native SDK playback. Baseline and Main/no-B RTMPS HLS each required a second startup attempt. The data records failed startup attempts as well as the successful retry, and latency figures start at the selected successful request. Hosted Main is the requested encoder profile; ingress SPS/slices were not independently inspected. HLS PTS-order metrics are unmeasured, not zero. HLS success does not prove native RTMP playback order.

![Marker-to-output latency for local SDK and hosted HLS/WHEP; separate axes and boundaries.](streaming-local-hosted-latency.png)

![Additional local codec latency.](streaming-codec-latency.png)

## Earlier OBS and sender diagnostics

Earlier on `0f91f162`, OBS VideoToolbox HEVC/SRT with B-frames produced zero SDK output-PTS backsteps across 871 frames; no known image-counter marker was present. Its MediaMTX SRT-read capture decoded 875 frames without FFmpeg warnings. This OBS trial was not repeated on the current merged main and is not counted above.

Pre-merge direct publisher captures in the normal HEVC+B, H.264 Main+B and HEVC no-B configurations had zero malformed timestamp prefixes or backwards PCR, and no negative PTS−DTS where DTS was explicit. HEVC decoded without FFmpeg warnings; H.264 reported `Increasing reorder buffer to 2` but completed. The separately reproduced signed/33-bit boundary prefix defect is fixed by #2040; it was not established as the cause of the native unbuffered playback backsteps. No additional presentation-time offset was added. MediaMTX read-side captures and direct publisher bytes remain distinct observations.

## Output intervals and evidence

![SDK output intervals; independent axes, not physical display-freeze counts.](streaming-callback-intervals.png)

The dashed line is 33.3 ms at 30 fps. Callback batches/gaps are not screen-freeze counts. The central one-second PCM tone/RMS check and sample counts are not a whole-stream loss audit. Runtime marker latency uses the same Mac clock at 1 ms resolution; clock-adjustment uncertainty is unmeasured.

[Sanitized per-trial numeric data](https://github.com/HaishinKit/HaishinKit.swift/blob/ce0ef4cdebf1eba7dd39c38d1ec12defebbf0595/HaishinKit/Sources/Docs.docc/Resources/streaming-2.3.3-measurements.json) retains controls, failed attempts and missing values. Measured SDK: `3f209822387d64e404a1998c428402aca77912b8`; source SHA-256: `9586eb2dc7f64adb3d423a98b1ff451e1d03d9df0a227da01608eca95f16cfd1`. Verification tools, raw endpoint logs, timestamps and recordings stay private.

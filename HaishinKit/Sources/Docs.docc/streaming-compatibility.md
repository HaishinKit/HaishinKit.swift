# Streaming compatibility

**2.3.3 candidate · merged main `3f209822` · measured 2026-11-30 · no release tag.**

- **Verified:** MediaMTX and Cloudflare Stream delivered progressing decoded video and non-silent PCM in the routes below. Some Cloudflare HLS conditions required a second startup request.
- **Settings:** In the tested B-frame conditions, a 300 ms RTMP/SRT playback buffer eliminated SDK-output marker and PTS backsteps. The default is zero seconds; buffering adds latency. Set `try await stream.setBufferTime(0.3)` before playback.
- **Scope:** Physical display smoothness, audible speaker output and perceptual A/V sync were not measured. Stop/republication used fresh connections and streams; same-instance reuse and automatic network-loss recovery were not verified.

**OK** means the row's stated video/PCM and, where tested, output-order conditions passed. **NG** means an exercised condition failed. **Unverified** means evidence needed for that judgment is missing; **Excluded** means the condition was outside this rerun. Receiver-codec identification is reported separately from video/PCM success.

## MediaMTX

The receiver is HaishinKit. Video/audio codec columns describe publishing settings; independent profile observations are retained in the measurement details.

| Publisher | Publish protocol | Receive protocol | Video codec | Audio codec | Receiver | Result | Notes |
|---|---|---|---|---|---|---|---|
| HaishinKit.swift | RTMP | RTMP | H.264 | AAC | HaishinKit.swift | OK | Also passed after stop/republication with a fresh session |
| HaishinKit.swift | SRT | SRT | H.264 | AAC | HaishinKit.swift | OK | Also passed after stop/republication with a fresh session |
| HaishinKit.swift | WHIP | WHEP | H.264 | Opus | HaishinKit.swift | OK | Also passed after stop/republication with a fresh session |
| HaishinKit.swift | RTMP | RTMP | AV1 | AAC | HaishinKit.swift | OK | Decoder hardware/software selection was not independently identified |
| HaishinKit.swift | RTMP | RTMP | VP9 | AAC | HaishinKit.swift | OK |  |
| HaishinKit.swift | WHIP | WHEP | VP8 | Opus | HaishinKit.swift | OK |  |
| HaishinKit.swift | WHIP | WHEP | VP9 | Opus | HaishinKit.swift | OK |  |
| HaishinKit.swift | SRT | SRT | HEVC | AAC | HaishinKit.swift | OK | No B frames |
| HaishinKit.swift | RTMP | RTMP | VP8 | AAC | HaishinKit.swift | Excluded | Previously rejected by the same MediaMTX version; not retried here |

### B frames and playback buffering

The receiver is HaishinKit and the audio codec is AAC. Video codec/profile names are publishing settings. The initial local H.264 Main trials also have independent read-side profile/frame-type observations.

| Publish protocol | Receive protocol | Video codec / condition | Playback buffer | Result | Notes |
|---|---|---|---:|---|---|
| RTMP | RTMP | H.264 Main, no B frames | 0 ms | OK | |
| RTMP | RTMP | H.264 Main, B frames | 0 ms | NG | Comparison control: marker/PTS backsteps |
| RTMP | RTMP | H.264 Main, B frames | 300 ms | OK | Also passed after stop/republication with a fresh session |
| SRT | SRT | HEVC, B frames | 0 ms | NG | Comparison control: marker/PTS backsteps |
| SRT | SRT | HEVC, B frames | 300 ms | OK | Also passed after stop/republication with a fresh session |

### Local basic routes and restart

| Route / condition | Result | Frames | Marker / PTS backsteps | Median / p95 latency, ms |
|---|---|---:|---:|---:|
| h264-rtmp · 1 | OK | 552 | 0 / 0 | 16.3 / 22.0 |
| h264-rtmp · 2 | OK | 550 | 0 / 0 | 16.3 / 22.7 |
| h264-srt · 1 | OK | 547 | 0 / 0 | 297.1 / 318.1 |
| h264-srt · 2 | OK | 547 | 0 / 0 | 296.2 / 309.9 |
| h264-whip · 1 | OK | 570 | 0 / 0 | 15.6 / 20.2 |
| h264-whip · 2 | OK | 579 | 0 / 0 | 16.2 / 35.5 |

### Additional local codecs

| Route / condition | Result | Frames | Marker / PTS backsteps | Median / p95 latency, ms |
|---|---|---:|---:|---:|
| av1-rtmp · 1 | OK | 547 | 0 / 0 | 13.6 / 18.8 |
| vp9-rtmp · 1 | OK | 551 | 0 / 0 | 9.4 / 45.3 |
| vp8-whip · 1 | OK | 547 | 0 / 0 | 10.6 / 14.9 |
| vp9-whip · 1 | OK | 573 | 0 / 0 | 9.7 / 21.9 |
| hevc-srt (no B) · 1 | OK | 569 | 0 / 0 | 299.7 / 366.3 |

RTMP/VP8 is excluded: unchanged MediaMTX 1.21.4 rejected `vp08` in the earlier `0f91f162` matrix. It was not retried or counted as successful in this rerun. VP8 WHIP/WHEP is tested separately. HEVC uses the profile-based VideoToolbox path so the requested B-frame control is applied; the earlier common-factory no-B setup error is not reused as acceptance evidence. AV1's hardware/software decoder selection was not independently identified.

![Additional local codec latency.](streaming-codec-latency.png)

### B-frame playback and 300 ms buffering

Before playback, use `try await stream.setBufferTime(0.3)` on RTMPStream or SRTStream. The configured duration is seconds in 0...1, defaults to zero, and is distinct from SRT socket latency.

| Route / condition | Result | Frames | Marker / PTS backsteps | Median / p95 latency, ms |
|---|---|---:|---:|---:|
| main-no-b-buffer0 · 1 | OK | 870 | 0 / 0 | 17.0 / 23.7 |
| main-b-buffer0 · 1 | NG | 856 | 376 / 376 | 85.1 / 135.8 |
| main-b-buffer300 · 1 | OK | 843 | 0 / 0 | 396.5 / 444.2 |
| main-b-buffer300 · 2 | OK | 847 | 0 / 0 | 395.4 / 441.2 |
| hevc-b-buffer0 · 1 | NG | 865 | 328 / 328 | 385.6 / 1202.7 |
| hevc-b-buffer300 · 1 | OK | 841 | 0 / 0 | 694.7 / 736.4 |
| hevc-b-buffer300 · 2 | OK | 835 | 0 / 0 | 694.8 / 737.8 |

Zero-buffer B-frame rows are explicit comparison controls. The 300 ms rows are the acceptance conditions and include stop/republication. Source markers and PTS are both checked; no retrograde frame filter is used. These results establish queue-output behavior in the recorded windows, not a universal B-frame or display-smoothness guarantee.

![First 100 B-frame outputs; count annotations cover each complete trial.](streaming-main-frame-order.png)

## Cloudflare Stream

Codec arrows mean **publishing setting → independently identified receiving codec**. The retained results do not independently identify receiving codecs; those cells remain unverified even where decoded video/PCM passed. HLS output and SDK playback are separate observation boundaries.

| Publisher | Publish protocol | Receive protocol | Video codec | Audio codec | Receiver | Result | Notes |
|---|---|---|---|---|---|---|---|
| HaishinKit.swift | RTMPS | HLS | H.264 → Unverified | AAC → Unverified | FFmpeg | OK | Passed on the second startup request |
| HaishinKit.swift | SRT | HLS | H.264 → Unverified | AAC → Unverified | FFmpeg | OK |  |
| HaishinKit.swift | WHIP | WHEP | H.264 → Unverified | Opus → Unverified | HaishinKit.swift | OK |  |
| HaishinKit.swift | RTMPS | HLS | H.264 Main, no B frames → Unverified | AAC → Unverified | FFmpeg | OK | Passed on the second startup request |
| HaishinKit.swift | RTMPS | HLS | H.264 Main, reordering enabled → Unverified | AAC → Unverified | FFmpeg | OK |  |

The hosted input's actual Main Profile was not independently inspected. Failed startup attempts remain in the per-trial data; successful retries do not turn them into first-attempt successes.

### Per-trial measurements

| Route / condition | Result | Frames | Marker / PTS backsteps | Median / p95 latency, ms |
|---|---|---:|---:|---:|
| h264-rtmps | OK | 270 | 0 / — | 25995.8 / 32005.1 |
| h264-srt | OK | 449 | 0 / — | 12666.3 / 16253.8 |
| h264-whip | OK | 547 | 0 / 0 | 24.5 / 33.5 |
| main-no-b-rtmps | OK | 270 | 0 / — | 25827.8 / 32486.6 |
| main-b-rtmps | OK | 447 | 0 / — | 11739.5 / 13761.9 |

RTMPS/SRT are observed through FFmpeg HLS decoding; WHIP is observed through SDK WHEP. HLS buffering and catch-up are different from native SDK playback. Baseline and Main/no-B RTMPS HLS each required a second startup attempt. The data records failed startup attempts as well as the successful retry, and latency figures start at the selected successful request. Hosted Main is the requested encoder profile; ingress SPS/slices were not independently inspected. HLS PTS-order metrics are unmeasured, not zero. HLS success does not prove native RTMP playback order.

## Shared measurement conditions and evidence

These existing measurements are reformatted here; no new connection trial was performed for this documentation update. The configured acceptance conditions passed 21/21 trials. Two unbuffered B-frame controls are NG and excluded from that acceptance count.

### Conditions and limits

- arm64 macOS 27.2.1, Xcode 27.2; localhost MediaMTX 1.21.4 and the existing Cloudflare Stream test input, reported separately.
- Same Swift-generated SDR source: 1280×720 at 30 fps, approximately 3 Mbps, keyframe interval 2 seconds. RTMP/SRT use AAC 48 kHz stereo; WHIP uses Opus. Decoded PCM is checked against L=440 Hz / R=880 Hz.
- Basic/additional SDK receive requests last 20 seconds; Main/B-frame requests last 30 seconds. Hosted HLS requests last 15 seconds and WHEP 20 seconds. Actual decoded observation windows can be shorter because startup is included; frame counts are not directly comparable FPS measurements.
- SDK receivers attach `AudioPlayer`; video is observed at `StreamOutput` after the existing PTS-sorted `MediaLink` queue. Audio metrics describe decoded PCM. A zero buffer retains the legacy ten-PCM-buffer audio startup rule.
- Every stop/republication trial uses a fresh connection and stream. Same-instance close/change/play races and duplicate receiver loops remain known limitations; these trials do not verify that path. Mid-stream frame/packet loss and insufficient receiver bandwidth are deferred by request.
- Physical display, audible output, player-clock progress, perceptual A/V sync, HDR, real devices, long-running timestamp wrap and loss resilience are unmeasured. A finite window cannot guarantee ordering of every late frame. Per-frame waiting can batch outputs, and a view may draw only the latest image in a display tick.

### Earlier OBS and sender diagnostics

Earlier on `0f91f162`, OBS VideoToolbox HEVC/SRT with B-frames produced zero SDK output-PTS backsteps across 871 frames; no known image-counter marker was present. Its MediaMTX SRT-read capture decoded 875 frames without FFmpeg warnings. This OBS trial was not repeated on the current merged main and is not counted above.

Pre-merge direct publisher captures in the normal HEVC+B, H.264 Main+B and HEVC no-B configurations had zero malformed timestamp prefixes or backwards PCR, and no negative PTS−DTS where DTS was explicit. HEVC decoded without FFmpeg warnings; H.264 reported `Increasing reorder buffer to 2` but completed. The separately reproduced signed/33-bit boundary prefix defect is fixed in the measured code; it was not established as the cause of the native unbuffered playback backsteps. No additional presentation-time offset was added. MediaMTX read-side captures and direct publisher bytes remain distinct observations.

### Output intervals and evidence

![Marker-to-output latency for local SDK and hosted HLS/WHEP; separate axes and boundaries.](streaming-local-hosted-latency.png)

![SDK output intervals; independent axes, not physical display-freeze counts.](streaming-callback-intervals.png)

The dashed line is 33.3 ms at 30 fps. Callback batches/gaps are not screen-freeze counts. The central one-second PCM tone/RMS check and sample counts are not a whole-stream loss audit. Runtime marker latency uses the same Mac clock at 1 ms resolution; clock-adjustment uncertainty is unmeasured.

[Sanitized per-trial numeric data](https://github.com/HaishinKit/HaishinKit.swift/blob/ce0ef4cdebf1eba7dd39c38d1ec12defebbf0595/HaishinKit/Sources/Docs.docc/Resources/streaming-2.3.3-measurements.json) retains controls, failed attempts and missing values. Measured SDK: `3f209822387d64e404a1998c428402aca77912b8`; source SHA-256: `9586eb2dc7f64adb3d423a98b1ff451e1d03d9df0a227da01608eca95f16cfd1`. Verification tools, raw endpoint logs, timestamps and recordings stay private.

### Evidence to collect next

Prioritize independently observed publishing/receiving codecs and profiles, the AV1 decoder actually selected, and maximum latency. Independent receiver-codec records and maximum latency are missing from the current summary; do not infer them from previous values. Observe service ingress separately from playback output where access permits.

Prepare devices and observation methods before checking physical display, audible output, player-clock progress or A/V sync. Same-instance reuse, loss and bandwidth-shortage cases remain outside this edition and require an agreed future scope.

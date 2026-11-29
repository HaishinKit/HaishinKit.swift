# HaishinKit for Swift: streaming compatibility report

**Tested November 29, 2026 (Japan time)** · <doc:streaming-compatibility-ja>

**Release version:** unassigned — preliminary development test.

All six short tests delivered decoded video and non-silent stereo audio. Retries and untested areas are listed below.

## Why this report matters

Support for the same protocol does not guarantee the same behavior across services. A connection can succeed while publishing or audio playback fails. Past reports include:

- [HaishinKit.kt #448](https://github.com/HaishinKit/HaishinKit.kt/issues/448): an extra RTMP command argument prevented publishing to Cloudflare Stream.
- [HaishinKit.swift #1540](https://github.com/HaishinKit/HaishinKit.swift/issues/1540): SRT audio was reported missing on Mux and later confirmed working after a fix.

These cases make tests against real streaming services necessary, including received video and audio. To sustain this testing and publish the results, we ask corporate sponsors to help cover paid service subscriptions and streaming traffic.

## Test conditions

- **Publisher:** arm64 Mac, macOS 27.2.1 (26B131). iOS devices were not tested.
- **Receiver:** The same Mac. Swift SDK for MediaMTX/WHEP; FFmpeg 9.0.2 for HLS.
- **Source:** the same Swift-generated 60-second test clip for both SDKs, with runtime timestamps and frame numbers.
- **Video settings:** SDR H.264 Baseline 3.1, 1280×720, 30 fps, 3 Mbps target, two-second keyframe interval, no B frames.
- **Audio settings:** 48 kHz stereo, 128 kbps; AAC-LC for RTMP/SRT, Opus for WHIP. Left: 440 Hz; right: 880 Hz.

Latency runs from timestamp overlay to decoded video, before display. p95 means 95% of valid marker samples were at or below that value. The same Mac clock was used, with 1 ms marker resolution.

## MediaMTX connection tests

[MediaMTX v1.21.4](https://github.com/bluenviron/mediamtx/releases/tag/v1.21.4) on the same Mac. Publishing: 15 seconds per case; reception: up to 8 seconds per attempt.

| Publish → receive | Video / audio | Valid markers | Median ms | p95 ms | Max ms | Clock-correction error ms |
|---|---|---:|---:|---:|---:|---|
| RTMP → RTMP | Decoding verified | 186 | 16.4 | 22.7 | 98.0 | Same clock; 1 ms marker resolution |
| SRT → SRT | Decoding verified | 186 | 298.4 | 306.3 | 391.1 | Same clock; 1 ms marker resolution |
| WHIP → WHEP | Decoding verified | 200 | 17.9 | 26.2 | 115.7 | Same clock; 1 ms marker resolution |

**Retries and setup changes**

- RTMP was rerun after adding a wait for server readiness.
- SRT was rerun after declaring the expected audio/video tracks and using stream IDs compatible with the tested Swift URL parser.

## Cloudflare Stream connection tests

[Cloudflare Stream](https://www.cloudflare.com/products/stream/). Publishing: 50 seconds per case. HLS reception: 15 seconds of media; WHEP reception: 20 seconds. Methods ran sequentially.

| Publish → receive | Video / audio | Valid markers | Median ms | p95 ms | Max ms | Clock-correction error ms |
|---|---|---:|---:|---:|---:|---|
| RTMPS → HLS | Decoding verified | 270 | 27420.9 | 31681.7 | 32109.1 | Same clock; 1 ms marker resolution |
| SRT → HLS | Decoding verified | 448 | 20215.5 | 22456.4 | 22857.7 | Same clock; 1 ms marker resolution |
| WHIP → WHEP | Decoding verified | 607 | 23.6 | 32.0 | 118.7 | Same clock; 1 ms marker resolution |

HLS includes buffering and segment delivery. HLS and WHEP figures are not a like-for-like performance comparison.

**Retries and exclusions**

- RTMPS HLS reception failed at startup, then succeeded on the second attempt.
- SRT was retested after correcting the expected-track setup.
- A preliminary WHEP receiver probe crashed while reading a pixel buffer. The probe was fixed before the accepted run.

### Initial reception

Times start at the receive request. HLS audio records the first detected PCM-file write; WHEP audio records the first decoded callback. Audible playback was not measured.

| Route | First decoded video, s | First audio observation, s | Audio boundary | Attempt |
|---|---:|---:|---|---|
| RTMPS → HLS | 21.233 | 21.246 | PCM file write | Second receive attempt after HLS startup failure |
| SRT → HLS | 15.643 | 15.648 | PCM file write | First receive attempt in the corrected test |
| WHIP → WHEP | 1.366 | 1.171 | Decoded-audio callback | First receive attempt in the accepted test |

RTMPS values start at the second request; total time including the failed first attempt is not aggregated.

## Untested and unmeasured

- Long-running stability, continuous loss-free delivery, disconnect/reconnect, and receiver recovery time.
- Display/speaker output, display freezes, audio latency, and A/V synchronization.
- Other devices/networks, bandwidth/RTT/loss, and a complete per-case audit of received video format, bitrate, and frame rate.

Publishing completion and advancing video markers were verified. Audio checks used PCM duration plus RMS and channel tones in a central one-second window. These are observations in the stated environment, not service-provider certification or a production guarantee. HaishinKit defines the test conditions and criteria.

## Measurement details

- Measured source: [`578c0aa845e1eaf98fa3d1e7c6ebc35506eaae4c`](https://github.com/HaishinKit/HaishinKit.swift/commit/578c0aa845e1eaf98fa3d1e7c6ebc35506eaae4c).
- Clip SHA-256: `9586eb2dc7f64adb3d423a98b1ff451e1d03d9df0a227da01608eca95f16cfd1`.
- Percentiles use nearest rank. Marker counts are sample counts, not a frame-loss audit. Static tones do not measure audio latency or A/V sync.
- Reproduction: pin the source, generate and hash the clip, run publishers/receivers sequentially, and retain raw timestamps, PCM checks, retries, and clock measurements.
- Reports and redacted logs are retained locally. A public evidence bundle and related issue links are not publicly attached. Cloudflare's deployed software version was not recorded.


## Support this work

The service subscriptions needed for this report are funded by sponsorship. We plan to use support through [GitHub Sponsors](https://github.com/sponsors/shogo4405) for service fees, streaming and data transfer, devices, mobile connectivity, testing, and report writing. Results will be public, with updates at the same URL for each minor release. Previous editions remain in Git history.

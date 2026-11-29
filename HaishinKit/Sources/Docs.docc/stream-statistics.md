# Stream statistics and broadcast history

Distinguish media production from transport activity using caller-driven snapshots and optional local recording.

## Read statistics through StreamSession

```swift
if let statistics = await session.getStatistics(resetInterval: true) {
    print(statistics.sendBitrate) // Measured transport bits/second.
    print(statistics.encoding?.video?.bitrate as Any) // Compressed encoder output.
    print(statistics.encoding?.video?.outputsPerSecond as Any)
}
```

Callers choose the cadence. `resetInterval: true` starts the next rate interval after the
snapshot, preserving cumulative counters and receiver feedback. `false` preserves the current
interval. Rates use actual monotonic elapsed time. Empty/invalid intervals and unavailable
measurements return `nil`; a measured idle interval is zero. A connection or encoder restart
starts a new baseline; no difference is taken across reset generations.

`RTMPConnection`, `SRTConnection`, and `RTCPeerConnection` also expose `getStatistics` for
low-level integrations. Connection snapshots do not include an unrelated stream's encoding
counters. Use `StreamSession` to combine the connection and its stream, or explicitly call
`stream.getEncodingStatistics(resetInterval:)`.

The existing `StreamSession` and `StreamConvertible` requirements remain unchanged. Optional
`StreamSessionStatisticsProvider` and `StreamEncodingStatisticsProvider` capabilities supply
data; existing custom conformers return `nil` without changes.

## Migrate legacy monitoring in 2.4

RTMP/SRT no longer start an internal one-second monitoring task. `getStatistics` only measures;
it does not drive a bitrate strategy. The opt-in recorder schedules its own explicit sampling,
without dispatching strategy events. RTC uses the canonical snapshots and has no legacy monitor.

Applications that still use a configured legacy bitrate strategy, `RTMPStream.currentFPS`,
`RTMPStream.info.currentBytesPerSecond`, or cached `SRTConnection.performanceData` must explicitly
refresh them. For example, own and cancel this task with the application's broadcast lifecycle:

```swift
let monitoring = Task {
    while !Task.isCancelled {
        do { try await Task.sleep(nanoseconds: 1_000_000_000) } catch { return }
        _ = await session.updateStatistics(resetInterval: true)
    }
}
// At the end of the broadcast:
monitoring.cancel()
```

`RTMPConnection` and `SRTConnection` expose the same `updateStatistics` operation for low-level
callers. A `false` peek preserves baselines/native intervals and does not dispatch a strategy
or refresh stream information. The first sample establishes a baseline and returns `nil`.
Subsequent rates use the actual elapsed monotonic time, not an assumed one-second interval.
Coordinate one driver per connection. `getStatistics` has a separate interval and never clears
native SRT interval counters. A resetting legacy refresh also clears SRT's native interval
metrics; cumulative totals remain cumulative.

This is a behavioral change: strategies and legacy information stay idle unless explicitly
driven. Existing custom sessions need not adopt `StreamSessionMonitoringDriver`; unsupported
sessions (including RTC) return `nil` from `updateStatistics`. The examples own their monitoring
tasks. RTMP acknowledgements run from received-byte progress and continue without any monitoring
or recorder task. The UInt16 legacy FPS field starts at zero until an interval is measured;
prefer the optional canonical encoder-output FPS when distinguishing unknown from measured zero.

## Save one file per broadcast

Use the platform SQLite implementation; no database package is required. A shared store owns
a directory and protects active recordings from retention/deletion by other recorders in the
same process. Share the store when multiple windows record into the same directory.

```swift
let store = StreamSessionRecordingStore(directory: historyDirectory)
let recorder = try StreamSessionRecorder(store: store, interval: 1)

try await recorder.start(
    session: session,
    metadata: .init(protocol: "RTMP", videoCodec: "H.264",
                    audioCodec: "AAC", targetVideoBitrate: 2_500_000),
    capture: { await mixer.getCaptureStatistics(resetInterval: true) }
)
try await session.connect { /* Existing disconnect handling. */ }

// Later, after deliberately ending the broadcast:
try await session.close()
await recorder.stop()

let histories = try await store.list()
if let history = histories.first {
    let sqlite = try await store.export(history.id)
    let jsonLines = try await store.exportJSONLines(history.id)
    // Write the data to caller-selected destinations. Nothing is uploaded.
}
```

Await `start` before connecting. Only an explicitly started recorder polls, and only after
publication/playback starts. Idle sessions and closed recorders do not create a new statistics
timer. The recorder calls `getStatistics(resetInterval: true)`; coordinate additional readers
that reset the same interval. The optional capture provider owns its own measurement interval.
`stop` drains the built-in source's latest lifecycle event, cancels polling and closes recording
work; it never closes the caller's network session.

Each `<recordingId>.sqlite` contains one broadcast. Unexpected disconnection/reconnection of the
same watched session preserves that ID and creates another `attemptId`. Deliberate session
closure ends the broadcast; a later connect creates another file. Stopping/replacing the recorder
also ends its broadcast. Automatic network reconnection is not added by the recorder.

Observe `recorder.updates()` or read `recorder.state` for live snapshots, a bounded recent graph,
and storage/limit state. Query `store.points`, `store.sampleAt`, and `store.events` for history.
Time selection returns the most recent measured sample at or before the requested offset;
missing spans are not interpolated. Events and samples share source monotonic offsets and a
single wall-clock anchor, so wall-clock adjustments cannot change rate calculations.

The default limits are 8 MiB of payload per broadcast and the newest 20 finished histories or
40 MiB of finished payload, whichever is reached first. Active files are protected; SQLite file
overhead is additional. Limits are configurable on the store. Reaching a recording limit stops
new saved samples while live observations continue; inspect `limited` and `storageError`.
Partial/interrupted histories remain readable. This is local diagnostic storage, not external
telemetry, an automatic bitrate controller, or a guarantee of delivery to viewers.

On tvOS, the example uses the caches directory. tvOS can remove it between launches; local
history is not durable storage on that platform. See Apple's
[tvOS storage guidance](https://developer.apple.com/videos/play/wwdc2023/10256/).

## Measurement boundaries

| Measurement | Definition |
| --- | --- |
| Configured video/audio target | The stream's current codec settings; an existing bitrate strategy can change them. The recording's initial metadata preserves its starting target. |
| Encoder video target | The current requested encoder target, not measured encoded throughput or a guarantee that hardware achieves the target. |
| Encoded video/audio | Compressed VideoToolbox output sample bytes and AVAudioConverter compressed `byteLength`, before muxing/network submission. Empty outputs are excluded. Audio output counts are access units/packets, not PCM frames. |
| Encoder output FPS | Completed encoded video samples per measured monotonic interval. First-generation rates are unmeasured. Decoder output is not counted as encoding. |
| Camera input | AVFoundation `didOutput` callbacks across attached cameras, before mixing/encoding. `failedRequests` counts `didDrop` callbacks, not encoder/GPU drops. Manual, asset and test-signal sources have no camera measurement. |
| RTMP/RTMPS | Socket application bytes, including handshake/control messages; RTMPS counts plaintext supplied before TLS. Queue bytes have not completed `NWConnection` content processing. IP/TCP/TLS framing is excluded. |
| SRT | Native `CBytePerfMon` cumulative byte/packet counters and retransmissions. Buffer duration, RTT and bandwidth estimate are native measurements. |
| RTC | Raw RTP accepted by `rtcSendMessage` and delivered to the Swift RTP receiver, before SRTP/after decryption. Excludes RTCP, ICE, DTLS/SRTP framing, SCTP/data channels and native retransmissions. This is submission, not wire or viewer delivery. |

RTC loss/jitter and REMB are latest matching-SSRC remote reports, with local receipt age.
Video jitter uses the 90 kHz media clock. The current Swift RTP path does not expose the sent
SR timestamps needed for media RTT, so RTT is `nil`; SCTP's peer RTT is never substituted.
Old reports remain visible with their age instead of being treated as fresh. A send rate below
the configured target does not by itself prove network congestion; low-motion encoding can
produce fewer bytes. External software encoders are unmeasured unless a provider supplies
their counters. GPU/muxer/encoder drops and RTMP/RTC queue residence are not inferred.

## Connection events and custom providers

`await session.events()` creates an independent ordered subscription, without taking over the
existing `readyState` stream. Events include connection attempts/success, publication start,
closure and safe reason identifiers. RTMP `media_send_started`/`media_send_resumed` means the
first coded chunk completed local content processing in that attempt, not that a complete frame
was decoded remotely. RTC `rtp_media_submitted` records the first sampled evidence of RTP
submission. SRT does not fabricate a media-write completion observation.

Statistics-only custom sessions can adopt `StreamSessionStatisticsProvider` and implement
`sampleStatistics`. Its default event methods return an empty stream/no checkpoint. Recording
requires ordered lifecycle events with a stable attempt UUID, and a strictly increasing sequence
for a supported drain checkpoint. Every event subscription must receive each lifecycle occurrence;
`latestSessionEvent` must identify the latest emitted occurrence. Return `nil` if checkpoint
support is unavailable; then callers must ensure their own event delivery has drained before
stopping. Never put destination URLs, stream keys, authorization values, identifiers or raw
exception text in events. Low-level integrations can instead await `recorder.record(event,
metadata:)` and `recorder.record(statistics)` themselves; do not mix manual and session-managed
recording on one recorder.

The portable SQLite schema and JSON Lines contract are described in <doc:stream-recording-format>.

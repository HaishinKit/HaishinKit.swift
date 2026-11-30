# Video playback order and timeline changes

Understand native picture reordering, transport clocks, and cancellation during playback.

## Picture order before display pacing

VideoToolbox does not promise presentation-order callbacks. The built-in H.264 and
HEVC decoder reads the sequence parameter sets and holds the declared decoded-picture
reorder bound before emitting the lowest PTS. If a format carries multiple SPSs,
the largest bound is used. Formats without an explicit bound use the standard DPB
limit conservatively, up to 16 pictures.

The reorder window reuses `TypedBlockQueue` and its CoreMedia PTS-sorting handlers.
It retains at most the bound plus the picture being emitted. The existing playback
queue then paces those already ordered pictures against the display/audio clock.
Sorting a queue alone cannot order a future B picture that has not arrived yet.

Native decompression waits for the submitted call's callback before accepting the
next picture, so the bitstream bound applies to decode order rather than arbitrary
asynchronous completion order. This may reduce decode parallelism compared with
asynchronous submission. A zero reorder bound introduces no extra picture wait;
this is not a throughput or physical-display latency guarantee for every device.

This SPS window applies to the built-in VideoToolbox H.264/HEVC strategy. Other
registered decoder strategies remain responsible for their codec's display order.
No generic timeout or unconditional "older PTS" discard filter is added to playback.

## New video timelines

A seek or replacement stream can legitimately move PTS backwards or forwards.
Explicit source epochs are assigned on RTMP play/reset/seek acknowledgement,
accepted RTP source replacement or confirmed sequence restart, and declared
MPEG-TS discontinuities. A backwards decode timestamp also starts a fresh video
decoder context. A backwards presentation timestamp alone does not.

Old native callbacks, queued input and display pictures from a retired epoch cannot
enter the new timeline. The first new picture rebases video pacing; the audio engine
is not restarted by this operation. This change does not establish end-to-end A/V
synchronization after a seek or repair independent audio timestamp handling.

RTP source replacement follows the receiver's inactivity/keyframe admission rules.
A confirmed sequence restart needs four consecutive packets after inactivity and
excludes the recent 3,000-packet window. A source restart waits for a new keyframe;
unchanged H.264 parameter sets can be reused for a same-source restart.

## Counter wrap is not a seek

RTP video's 32-bit clock and MPEG-TS's 33-bit clock are extended to signed 64-bit tick
counts. Small backwards PTS steps required by B pictures are preserved. TS PTS is
projected relative to DTS so fields straddling the very first wrap stay in the same
clock cycle. Adjacent clock observations must be less than half a counter period
apart; modulo arithmetic alone cannot infer an arbitrary multi-period gap.

A TS discontinuity indication cancels incomplete old PES data and starts a new
clock/epoch. An indication on the program's PCR PID also resets that program's
associated elementary-stream clocks. A normal counter wrap retains the epoch.

## Finish versus cancellation

``VideoCodecSession/finish()`` drains the native strategy and emits the remaining
held pictures in PTS order. RTMP end-of-input draining is ordered after preceding
video packets. Draining a decoder queues its pictures for playback; it does not
mean that they have already appeared on a physical display.

Explicit stop/close, source replacement and cancellation may discard pending old
pictures, including pictures still waiting for display. They do not promise lossless
playback at cancellation. Packet loss, invalid bitstreams and native decode failures
also remain distinct from the reorder guarantee for valid input.

See <doc:streaming-compatibility> for measured connection results and their limits,
and <doc:video-codec-registration> for registered strategies and codec selection.

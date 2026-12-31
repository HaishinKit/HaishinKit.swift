# Moving from 2.3.x to 2.4.0

## Animation overlays

Starting with 2.4.0, the `LottieHaishinKit` product moves to the separate [LottieScreenObjects Swift package](https://github.com/HaishinKit/LottieScreenObjects). Apps using Lottie must add that package in SwiftPM, select its `LottieScreenObjects` product and replace `import LottieHaishinKit` with `import LottieScreenObjects`. The `LottieScreenObject` class and its animation API remain unchanged.

PAG animation overlays are available from [PAGScreenObjects](https://github.com/HaishinKit/PAGScreenObjects). Both packages are opt-in and the core SDK can resolve without either animation library.

## Submitting media to a mixer

Both `append` overloads on ``MediaMixer`` are now `nonisolated`. After `await mixer.startRunning()`, call them directly from a synchronous callback. Remove `await` and any per-sample `Task` used to submit input.

```swift
func submit(_ pcm: AVAudioPCMBuffer, at time: AVAudioTime, to mixer: MediaMixer) {
    mixer.append(pcm, when: time)
}
```

Submit each track in order. The mixer serializes input on its audio and video capture queues, so a call can wait for earlier work. It consumes PCM before returning and delivers output asynchronously. Keep submitted video and its image storage read-only while in use.

If a callback limits the lifetime of the sample object, as ReplayKit does, use `try CMSampleBuffer(copying: sample)` to retain the image in a separate sample. Copy the pixels too if the source overwrites them.

## Submitting media directly to a stream

Both `append` overloads on ``StreamConvertible`` are now `nonisolated`. Call them directly on RTMP, SRT and WebRTC streams. Each call synchronously queues the input for later processing. Creating a separate task per sample can reorder those calls before they reach the queue.

```swift
func submit(_ pcm: AVAudioPCMBuffer, at time: AVAudioTime, to stream: any StreamConvertible) {
    stream.append(pcm, when: time)
}
```

Keep audio, video and their backing storage read-only for as long as they are retained. A stream can still be reading PCM after `append` returns. Copy buffers that your source will overwrite. Submit each track in timestamp order. Direct input shares a FIFO with mixer callbacks and bypasses the mixer's pending video limit.

Stop the producer and use ``StreamConvertible/flushInput()`` before reading state that depends on the submitted samples or detaching an output. Leaving `await` on `append` no longer waits for processing.

```swift
await stream.flushInput()
await stream.removeOutput(recorder)
let url = try await recorder.stopRecording()
```

The wait covers stream input and synchronous output callbacks. Codecs, recorders and transports have their own queues. RTMP drains accepted input on close. SRT can discard pending input on close, and WebRTC can discard it when sending starts or stops. Finish flushing before starting any of these transitions if a preview or recorder needs the pending samples.

Custom stream conformers must implement both `append` methods as synchronous `nonisolated` entry points and implement `flushInput() async` to wait for their input processing.

## Recording PCM

``StreamRecorder`` now retains PCM for conversion on its actor. When using ``MediaMixer`` or a built-in stream, attach the recorder with `addOutput` as before. If you invoke the recorder's `mixer` or `stream` callbacks directly, pass read-only buffers and copy any storage your source will reuse. Returning from a callback or flushing the stream can leave audio pending in the recorder.

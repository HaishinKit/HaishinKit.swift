# Moving from 2.3.x to 2.4.0

## Animation overlays

Starting with 2.4.0, the `LottieHaishinKit` product moves to the separate [LottieScreenObjects Swift package](https://github.com/HaishinKit/LottieScreenObjects). Apps using Lottie must add that package in SwiftPM, select its `LottieScreenObjects` product and replace `import LottieHaishinKit` with `import LottieScreenObjects`. The `LottieScreenObject` class and its animation API remain unchanged.

PAG animation overlays are available from [PAGScreenObjects](https://github.com/HaishinKit/PAGScreenObjects). Both packages are opt-in and the core SDK can resolve without either animation library.

## Submitting media to a mixer

Both `append` overloads on ``MediaMixer`` are now `nonisolated`. After `await mixer.startRunning()`, call them directly from a synchronous callback. Remove `await` and any per-sample `Task` used to submit input. Calls to ``StreamConvertible`` keep their existing actor isolation.

```swift
func submit(_ pcm: AVAudioPCMBuffer, at time: AVAudioTime, to mixer: MediaMixer) {
    mixer.append(pcm, when: time)
}
```

Submit each track in order. The mixer serializes input on its audio and video capture queues, so a call can wait for earlier work. It consumes PCM before returning and delivers output asynchronously. Keep submitted video and its image storage read-only while in use.

If a callback limits the lifetime of the sample object, as ReplayKit does, use `try CMSampleBuffer(copying: sample)` to retain the image in a separate sample. Copy the pixels too if the source overwrites them.

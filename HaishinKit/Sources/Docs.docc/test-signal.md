# Video-only test signal

Add color bars and a moving marker to a composition without a camera or microphone.

```swift
@ScreenActor
func addTestSignal(to mixer: MediaMixer) throws {
    let signal = TestSignalScreenObject()
    signal.size = CGSize(width: 640, height: 360)
    signal.frameRate = 30
    try mixer.screen.addChild(signal)
}

let mixer = MediaMixer()
var settings = await mixer.videoMixerSettings
settings.mode = .offscreen // Required for composition without a camera.
await mixer.setVideoMixerSettings(settings)
try await addTestSignal(to: mixer)
// Register the preview, recorder or stream output before starting.
await mixer.startRunning()
```


Configure objects on `ScreenActor`. The pattern's native size is 1280 × 720;
`frameRate` is clamped to 1–240 (default 30). It controls the pattern's counter and
motion, independently of the mixer's output FPS. Animation follows compositor
timestamps, including inside nested containers, without a separate timer or delegate.

`ScreenObjectSnapshotFactory`, `SceneFile` and `ScreenObjectFactory` save and restore
this built-in type. The shared type is `testSignal`, with `elements.frameRate` as a
decimal string. Older snapshots without this setting use 30. Layout and visibility
use the common scene properties. No media resource or audio is generated. Runtime
elapsed time is not saved; restoration starts a new timeline on first render.

The Kotlin implementation uses the same bars, marker position and counter. Text can
differ with platform fonts. This SDR diagnostic pattern is not a calibrated color,
HDR or end-to-end latency measurement source. `TestSignalPattern.draw` also allows
sample applications to reuse the bitmap drawing independently of a scene.

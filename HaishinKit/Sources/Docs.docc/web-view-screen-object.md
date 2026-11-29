# Web page overlays

Render a web page as a video-only ScreenObject.

`WebViewScreenObject` snapshots a web page on the main actor and composites the most recent image without blocking video rendering. It is available on macOS, iOS, Mac Catalyst, and visionOS. On tvOS, scene restoration retains the node as an invisible unsupported object.

```swift
@ScreenActor
func addWebOverlay(to screen: Screen) throws {
    let overlay = WebViewScreenObject()
    overlay.url = URL(string: "https://example.com/overlay")
    overlay.size = CGSize(width: 1280, height: 720)
    overlay.frameRate = 15
    try screen.addChild(overlay)
}
```

Configure the object on `ScreenActor`. Set `html` to render inline HTML instead of loading the URL; `url` then supplies the HTTP(S) base URL for relative links. The default viewport is 1280 × 720. Requests are limited to 1–30 snapshots per second (15 by default), with one in flight; a busy browser reuses the previous image. Viewports above 4096 pixels per dimension or 8,388,608 total pixels render nothing. Hidden objects do not request snapshots, but their page scripts may continue running. Call `stop()` before removing or discarding an overlay to clear its image and release browser resources; `start()` recreates it when rendered again.

## Scene files

In the macOS example, choose **Objects → Add → WebView**, then **Edit web page…** in the object inspector. Choose URL or HTML, set the snapshot rate, and apply. New sources display a local HTML clock so you can test without a server. Changes are saved with the scene.

The portable type is `webView`. The `elements` dictionary stores `url`, `html`, and decimal `frameRate`; common layout, visibility, and corner radius use the standard snapshot fields. Unknown element keys are retained. `SceneFile` stores this configuration without browser cookies, history, or downloaded page resources. Inline HTML travels with the scene; linked resources still require network access. Restoring a scene creates a new browser session, and rendering starts page loading. Android restoration requires a context-aware `ScreenObjectFactory`.

Only open trusted scene files: HTML can execute JavaScript and access network resources. Top-level navigation is limited to HTTP(S) and the blank HTML document; there is no native script bridge or local file access. The application's network and transport-security rules still apply. Do not store credentials or expiring secrets in scene URLs or HTML.

## Limitations

**Web page playback audio is not imported into MediaMixer.** This object has no audio track. Autoplay requires a user gesture, and it is intended for graphics, captions, and browser overlays rather than general media playback. It does not use or change ScreenCaptureKit.

Snapshots are not equivalent to screen capture: protected media, hardware-accelerated video, WebGL, and other browser surfaces may be absent or stale. Browser engines can produce different fonts, layout, timing, or colors. There is no pointer/keyboard interaction or guaranteed video-frame synchronization. Test the actual page on each target platform.

On macOS, this implementation's WebKit snapshots have an opaque page background; transparent HTML does not provide a transparent composition overlay. No private WebKit API is used to change this behavior.

WebKit uses a nonpersistent website data store. Inline pages and remote scripts still run in a browser; stopping an object does not revoke network requests that have already completed.

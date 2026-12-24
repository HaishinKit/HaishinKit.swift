# Choose the iOS example's language

Use Japanese or English independently of the device's system language.

1. Open **Preference → App language** in the example to open its page in Settings.
2. Select **Language**, then choose **日本語** or **English**.
3. Return to the example. iOS applies the change by relaunching the app when needed.

You can also open Settings directly: **Settings → Apps → HaishinKit** on iOS 18
and later, or **Settings → HaishinKit** on iOS 16 and 17.

If **Language** is absent, add Japanese or English under **Settings → General →
Language & Region → Add Language**. Keep the current device language when prompted,
then return to the app's Settings page to choose its language independently.

Saved connection URLs, stream names, and capture preferences remain stored.

The setting covers the tabs, preferences, publishing controls, playback messages,
help, screen-sharing controls, codec and license screen labels, and permission
messages. Codec identifiers, device names, user-entered content, and license terms
retain their original wording.

The example sets `UIPrefersShowingLanguageSettings` so supported iOS versions show
the language option even when the device has only one preferred language. See
Apple’s [Build multilingual-ready apps](https://developer.apple.com/videos/play/wwdc2024/10185/).

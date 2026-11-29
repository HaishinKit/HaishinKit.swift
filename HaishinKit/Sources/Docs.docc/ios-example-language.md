# Choose the iOS example's language

Use Japanese or English independently of the device's system language.

1. Open **Settings → Apps → HaishinKit → Language** on your iPhone or iPad.
2. Choose **日本語** or **English**.
3. Return to the example. iOS applies the change by relaunching the app when needed.

The example's **Preference → App language** button opens its page in Settings.
Saved connection URLs, stream names, and capture preferences remain stored.

The setting covers the tabs, preferences, publishing controls, playback messages,
help, screen-sharing controls, codec and license screen labels, and permission
messages. Codec identifiers, device names, user-entered content, and license terms
retain their original wording.

The example sets `UIPrefersShowingLanguageSettings` so supported iOS versions show
the language option even when the device has only one preferred language. See
Apple’s [Build multilingual-ready apps](https://developer.apple.com/videos/play/wwdc2024/10185/).

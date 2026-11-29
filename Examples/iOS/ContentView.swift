import SwiftUI

struct ContentView: View {
    var body: some View {
        TabView {
            PreferenceView()
                .tabItem {
                    Image(systemName: "person.circle")
                    Text("Preference")
                }

            PublishView()
                .tabItem {
                    Image(systemName: "record.circle")
                    Text("Publish")
                }

            if #available(iOS 17.0, *), UIDevice.current.userInterfaceIdiom == .pad {
                UVCView()
                    .tabItem {
                        Image(systemName: "record.circle")
                        Text("UVC Camera")
                    }
            }

            if #available(iOS 27.0, *) {
                ScreenCaptureView()
                    .tabItem {
                        Image(systemName: "rectangle.on.rectangle")
                        Text(String(localized: "Screen sharing", table: "ScreenCapture"))
                    }
            }

            PlaybackView()
                .tabItem {
                    Image(systemName: "play.circle")
                    Text("Playback")
                }
        }
    }
}

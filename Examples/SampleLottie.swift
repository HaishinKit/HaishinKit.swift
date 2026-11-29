import Foundation
import HaishinKit
import Lottie
import LottieHaishinKit

#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Shares the bundled 8-bit Cat animation across the example applications.
@ScreenActor
enum SampleLottie {
    static func makeCat(id: String) async throws -> LottieScreenObject {
        guard let url = Bundle.main.url(forResource: "8-bit-cat", withExtension: "json") else {
            throw CocoaError(.fileNoSuchFile)
        }
        let animation = try LottieAnimation.from(data: Data(contentsOf: url))
        let object = try await LottieScreenObject(animation: animation, id: id)
        object.size = .init(width: 200, height: 200)
        object.isLooping = true
        object.play()
        return object
    }

    static func installCat(on mixer: MediaMixer) async throws {
        let screen = mixer.screen
        let id = "example-overlay-cat"
        guard screen.findById(id) == nil else { return }
        let cat = try await makeCat(id: id)
        guard screen.findById(id) == nil else { return }
        #if os(iOS)
        // Keep clear of the secondary camera in the upper-right corner.
        cat.horizontalAlignment = .left
        cat.verticalAlignment = .bottom
        cat.layoutMargin = .init(top: 0, left: 24, bottom: 32, right: 0)
        #else
        cat.horizontalAlignment = .right
        cat.layoutMargin = .init(top: 80, left: 0, bottom: 0, right: 24)
        #endif
        try screen.addChild(cat)
    }
}

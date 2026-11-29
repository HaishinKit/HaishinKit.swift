import Foundation
import HaishinKit
import Lottie
import LottieHaishinKit

#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Shares the bundled Kotlin pumpkin animation across the example applications.
@ScreenActor
enum SampleLottie {
    static func makePumpkin(id: String) async throws -> LottieScreenObject {
        guard let url = Bundle.main.url(forResource: "pumpkin", withExtension: "json") else {
            throw CocoaError(.fileNoSuchFile)
        }
        let animation = try LottieAnimation.from(data: Data(contentsOf: url))
        let object = try await LottieScreenObject(animation: animation, id: id)
        object.size = .init(width: 240, height: 160)
        object.isLooping = true
        object.play()
        return object
    }

    static func installPumpkin(on mixer: MediaMixer) async throws {
        let screen = mixer.screen
        let id = "example-overlay-pumpkin"
        guard screen.findById(id) == nil else { return }
        let pumpkin = try await makePumpkin(id: id)
        guard screen.findById(id) == nil else { return }
        pumpkin.horizontalAlignment = .right
        pumpkin.layoutMargin = .init(top: 80, left: 0, bottom: 0, right: 24)
        try screen.addChild(pumpkin)
    }
}

import AOMHaishinKit
import HaishinKit

enum RTMPAV1FactoryRegistration {
    static let ready = Task { try await VideoCodecRegistry.shared.register(AOMVideoCodecFactory()) }
}

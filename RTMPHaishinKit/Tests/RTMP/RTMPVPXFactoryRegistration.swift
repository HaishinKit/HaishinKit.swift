import HaishinKit
import VPXHaishinKit

enum RTMPVPXFactoryRegistration {
    static let ready = Task { try await VideoCodecRegistry.shared.register(VPXVideoCodecFactory()) }
}

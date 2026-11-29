import CoreMedia
import Foundation
@testable import HaishinKit

final class VideoCodecTestLifetime: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    private var ends = 0
    var created: Int { lock.withLock { count } }
    var invalidated: Int { lock.withLock { ends } }
    func create() { lock.withLock { count += 1 } }
    func end() { lock.withLock { ends += 1 } }
}

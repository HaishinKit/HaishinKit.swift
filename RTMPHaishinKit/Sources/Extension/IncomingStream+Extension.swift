import CoreMedia
import HaishinKit

extension IncomingStream {
    func append(_ message: RTMPVideoMessage, presentationTimeStamp: CMTime, formatDesciption: CMFormatDescription?, sourceEpoch: Int64 = 0) {
        guard let buffer = message.makeSampleBuffer(presentationTimeStamp, formatDesciption: formatDesciption) else {
            return
        }
        VideoPlaybackTimeline.setSource(sourceEpoch, on: buffer)
        append(buffer)
    }
}

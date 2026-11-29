/// One atomic snapshot of the common encoder output context, before muxing or transport submission.
package struct VideoCodecOutputStatistics: Sendable, Equatable {
    package let generation: Int64
    package var totalBytes: Int64
    package var totalOutputBuffers: Int64
}

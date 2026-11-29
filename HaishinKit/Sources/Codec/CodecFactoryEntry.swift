struct CodecFactoryEntry: Sendable {
    let factory: any VideoCodecFactory
    let info: VideoCodecFactoryInfo
}

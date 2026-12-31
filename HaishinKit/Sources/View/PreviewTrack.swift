/// An explicit nil disables mixer video. Without a modifier the source controls the selection.
enum PreviewTrack {
    case automatic
    case selected(UInt8?)
}

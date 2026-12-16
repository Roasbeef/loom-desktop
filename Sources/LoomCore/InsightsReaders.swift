// The views that read one shared Insights host: the inbox, and each thread window. The host must
// be open while any of them is on screen, and it must be opened once, not once per view that
// appears. A selection in the inbox remakes the thread pane, so a view that opened the host on
// every appearance would start a full read for each row the reader arrowed through. This value
// counts the readers and says when the host opens and closes: on the first reader and on the
// last one leaving, and at no other time.

/// The count of views reading one host.
public struct InsightsReaders: Sendable, Equatable {
    public enum Effect: Sendable, Equatable {
        case open
        case close
    }

    public private(set) var count = 0

    public init() {}

    /// A view that reads the host appeared. Only the first one opens it.
    ///
    /// ## Examples
    ///
    /// ```swift
    /// var readers = InsightsReaders()
    /// readers.start()  // .open
    /// readers.start()  // nil
    /// ```
    public mutating func start() -> Effect? {
        count += 1
        return count == 1 ? .open : nil
    }

    /// A view that read the host left. Only the last one closes it, and a stop with no reader
    /// does nothing.
    public mutating func stop() -> Effect? {
        guard count > 0 else { return nil }
        count -= 1
        return count == 0 ? .close : nil
    }
}

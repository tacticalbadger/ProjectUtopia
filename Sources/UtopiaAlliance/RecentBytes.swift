// The newest part of what a terminal has printed, kept by a worker so that
// a prime that reconnects sees where things stand.
import Foundation

public struct RecentBytes {
    public private(set) var bytes: [UInt8] = []
    private let limit: Int

    public init(limit: Int = 262_144) {
        self.limit = max(0, limit)
    }

    public mutating func append(_ more: ArraySlice<UInt8>) {
        if more.count >= limit {
            bytes = Array(more.suffix(limit))
            return
        }
        bytes.append(contentsOf: more)
        if bytes.count > limit { bytes.removeFirst(bytes.count - limit) }
    }
}

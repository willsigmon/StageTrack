import Foundation

/// Time from a locally decoded frame to an analyzed preview. The camera's
/// capture time and the network transit time are not available here.
public struct PreviewTiming: Equatable, Sendable {
    public static let staleAfter: TimeInterval = 0.55
    public let milliseconds: Int
    public let delayed: Bool

    public init?(receivedAt: TimeInterval, now: TimeInterval, wasDelayed: Bool = false) {
        let age = now - receivedAt
        guard receivedAt >= 0, (0...Self.staleAfter).contains(age) else { return nil }
        milliseconds = Int(age * 1_000)
        // Warn at half the processing budget. A lower recovery threshold
        // keeps a stream near the boundary from flickering every frame.
        delayed = age >= Self.staleAfter * (wasDelayed ? 0.4 : 0.5)
    }
}

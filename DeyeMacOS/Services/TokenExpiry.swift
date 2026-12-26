import Foundation

/// Expiry metadata for an access token.
///
/// DeyeCloud returns `expiresIn` as a string containing a number of seconds
/// (for example `"5183999"`, roughly 60 days). A token is refreshed proactively
/// once it enters a small safety margin before it expires. The margin is capped
/// at half the token lifetime so a short-lived token never refreshes immediately
/// after it was issued.
public struct TokenExpiry: Equatable, Sendable {
    public static let defaultSafetyMargin: TimeInterval = 300

    public let issuedAt: Date
    public let expiresAt: Date
    public let refreshAt: Date

    /// Returns `nil` when `expiresIn` is not a usable positive lifetime.
    public init?(
        issuedAt: Date,
        expiresIn: TimeInterval,
        safetyMargin: TimeInterval = TokenExpiry.defaultSafetyMargin
    ) {
        guard expiresIn.isFinite, expiresIn > 0 else { return nil }
        let effectiveMargin = min(max(0, safetyMargin), expiresIn / 2)
        self.issuedAt = issuedAt
        self.expiresAt = issuedAt.addingTimeInterval(expiresIn)
        self.refreshAt = expiresAt.addingTimeInterval(-effectiveMargin)
    }

    /// True once `now` reaches the proactive refresh deadline (or the expiry itself).
    public func requiresRefresh(at now: Date) -> Bool {
        now >= refreshAt
    }

    /// Parses DeyeCloud's `expiresIn` string as seconds.
    public static func parseExpiresIn(_ raw: String?) -> TimeInterval? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              let seconds = TimeInterval(trimmed),
              seconds.isFinite,
              seconds > 0 else {
            return nil
        }
        return seconds
    }
}

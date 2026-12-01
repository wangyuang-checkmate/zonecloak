public enum ExitState: Equatable, Codable, Sendable { case unconfirmed, confirmed(ZoneID), direct, unstable, stoppedFollowing }

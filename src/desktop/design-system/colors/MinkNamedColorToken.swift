import Foundation

/// Named palette entry used for documentation, tests, and design tooling.
public struct MinkNamedColorToken: Sendable, Hashable {
    public let name: String
    public let token: MinkColorToken

    public init(name: String, token: MinkColorToken) {
        self.name = name
        self.token = token
    }
}

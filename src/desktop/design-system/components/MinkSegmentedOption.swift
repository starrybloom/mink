import Foundation

/// A segment option for `MinkSegmentedControl`.
public struct MinkSegmentedOption<Value: Hashable & Sendable>: Identifiable, Sendable {
    public let value: Value
    public let title: String
    public let systemIcon: MinkIconName?

    public var id: Value { value }

    public init(value: Value, title: String, systemIcon: MinkIconName? = nil) {
        self.value = value
        self.title = title
        self.systemIcon = systemIcon
    }
}


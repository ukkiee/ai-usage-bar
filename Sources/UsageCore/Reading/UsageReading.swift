import Foundation

public enum Provider: String, Codable, Sendable {
    case claude
    case codex
}

/// One rate-limit Window of a Usage Reading.
///
/// `id` is what everything matches on (persistence, carry forward) and is never a
/// display string. `label` names a Window no fixed name exists for, such as a
/// Model-Scoped Window's model; it is empty for the Session and Weekly Windows.
public struct UsageWindow: Codable, Equatable, Sendable {
    public static let sessionID = "session"
    public static let weeklyID = "weekly"

    /// The model's display name is part of the identity: Claude sends
    /// `scope.model.id` as null, and dropping the name would merge two
    /// Model-Scoped Windows into one.
    public static func modelScopedID(_ model: String) -> String { "weekly_scoped:" + model }

    public var id: String
    public var label: String
    /// Used share, 0–100.
    public var used: Double
    public var resetsAt: Date?

    public init(id: String, label: String = "", used: Double, resetsAt: Date? = nil) {
        self.id = id
        self.label = label
        self.used = used
        self.resetsAt = resetsAt
    }
}

/// Every Window of one Account at one moment. The record we persist; everything
/// the user sees about limits is derived from it.
public struct UsageReading: Codable, Equatable, Sendable {
    public var provider: Provider
    public var plan: String
    public var windows: [UsageWindow]
    public var capturedAt: Date

    public init(provider: Provider, plan: String, windows: [UsageWindow], capturedAt: Date) {
        self.provider = provider
        self.plan = plan
        self.windows = windows
        self.capturedAt = capturedAt
    }

    public func window(_ id: String) -> UsageWindow? {
        windows.first { $0.id == id }
    }

    private enum CodingKeys: String, CodingKey {
        case provider, plan, windows, capturedAt, planNames
    }

    /// A Reading saved without `planNames` was saved before the plans were
    /// renamed, and its plan takes the current name (`PlanName`).
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        provider = try container.decode(Provider.self, forKey: .provider)
        let plan = try container.decode(String.self, forKey: .plan)
        self.plan = container.contains(.planNames) ? plan : PlanName.restored(plan, provider: provider)
        windows = try container.decode([UsageWindow].self, forKey: .windows)
        capturedAt = try container.decode(Date.self, forKey: .capturedAt)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(provider, forKey: .provider)
        try container.encode(plan, forKey: .plan)
        try container.encode(windows, forKey: .windows)
        try container.encode(capturedAt, forKey: .capturedAt)
        try container.encode(PlanName.savedVersion, forKey: .planNames)
    }
}

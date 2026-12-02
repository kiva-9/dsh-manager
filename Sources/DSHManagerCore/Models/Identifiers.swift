import Foundation

/// A strongly typed identifier. The domain marker prevents accidental ID reuse.
public struct DomainID<Domain: Sendable & Hashable>: RawRepresentable, Codable, Hashable, Sendable, CustomStringConvertible {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public init(_ rawValue: String) {
        self.init(rawValue: rawValue)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        self.rawValue = try container.decode(String.self)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    public var description: String { rawValue }
}

extension DomainID: ExpressibleByStringLiteral {
    public init(stringLiteral value: String) {
        self.init(value)
    }
}

public enum InstanceIDDomain: Sendable, Hashable {}
public enum NodeRuntimeIDDomain: Sendable, Hashable {}
public enum RuntimeGenerationIDDomain: Sendable, Hashable {}
public enum DataGenerationIDDomain: Sendable, Hashable {}
public enum ActivationIDDomain: Sendable, Hashable {}
public enum LaunchIDDomain: Sendable, Hashable {}
public enum UpdateTransactionIDDomain: Sendable, Hashable {}
public enum BackupIDDomain: Sendable, Hashable {}
public enum LogEventIDDomain: Sendable, Hashable {}
public enum InstallCacheKeyDomain: Sendable, Hashable {}
public enum FileLeaseIDDomain: Sendable, Hashable {}

public typealias InstanceID = DomainID<InstanceIDDomain>
public typealias NodeRuntimeID = DomainID<NodeRuntimeIDDomain>
public typealias RuntimeGenerationID = DomainID<RuntimeGenerationIDDomain>
public typealias DataGenerationID = DomainID<DataGenerationIDDomain>
public typealias ActivationID = DomainID<ActivationIDDomain>
public typealias LaunchID = DomainID<LaunchIDDomain>
public typealias UpdateTransactionID = DomainID<UpdateTransactionIDDomain>
public typealias BackupID = DomainID<BackupIDDomain>
public typealias LogEventID = DomainID<LogEventIDDomain>
public typealias InstallCacheKey = DomainID<InstallCacheKeyDomain>
public typealias FileLeaseID = DomainID<FileLeaseIDDomain>

import DSHManagerCore
import Foundation

public struct ReadyURLValidation: Sendable, Hashable {
    public let cleanURL: URL
    public let hasCurrentLaunchBinding: Bool
}

public enum ReadyURLParserValidation {
    public static func sanitizeForReport(_ url: URL?) -> URL? {
        guard let url, var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        components.query = nil
        components.fragment = nil
        return components.url
    }
}

import Foundation

public enum InstanceProfilePolicy {
    public static func validate(_ name: String) throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed == name, name != ".", name != "..",
              !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains), trimmed.lowercased() != "desktop", !trimmed.contains("/"), !trimmed.contains("\\") else {
            throw DSHManagerError.validation(ValidationError(
                code: "instance.invalid_profile",
                message: "The profile name is empty, reserved, or contains a path separator.",
                diagnosticContext: DiagnosticContext(operation: "instance.validateProfile", errorCategory: "validation"),
                userImpact: "The instance cannot be created or started with this profile.",
                recoveryActions: [.retry]
            ))
        }
    }
}

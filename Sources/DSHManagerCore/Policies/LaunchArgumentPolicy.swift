import Foundation

public enum LaunchArgumentPolicy {
    public static func parse(_ arguments: [String]) throws -> [AllowedLaunchArgument] {
        var parsed: [AllowedLaunchArgument] = []
        var index = 0
        while index < arguments.count {
            let argument = arguments[index]
            let literal: String
            if argument == "--trusted-host" {
                guard index + 1 < arguments.count else {
                    throw rejectedArgument(at: index)
                }
                literal = arguments[index + 1]
                index += 2
            } else if argument.hasPrefix("--trusted-host=") {
                literal = String(argument.dropFirst("--trusted-host=".count))
                index += 1
            } else {
                throw rejectedArgument(at: index)
            }
            guard isLoopbackLiteral(literal) else {
                throw rejectedArgument(at: index - 1)
            }
            let typed = AllowedLaunchArgument.trustedHost(loopbackLiteral: literal)
            if !parsed.contains(typed) { parsed.append(typed) }
        }
        return parsed
    }

    public static func validate(_ arguments: [AllowedLaunchArgument]) throws -> [String] {
        try trustedHostLiterals(arguments).map { "--trusted-host=\($0)" }
    }

    public static func trustedHostLiterals(_ arguments: [AllowedLaunchArgument]) throws -> [String] {
        try arguments.map { argument in
            guard case .trustedHost(let literal) = argument, isLoopbackLiteral(literal) else {
                throw DSHManagerError.validation(ValidationError(
                    code: "launch_argument.invalid_typed_value",
                    message: "The typed launch argument is not an allowed loopback literal.",
                    diagnosticContext: DiagnosticContext(operation: "launch.validate", errorCategory: "validation"),
                    userImpact: "The instance cannot be started with these launch arguments.",
                    recoveryActions: [.retry]
                ))
            }
            return literal
        }
    }

    public static func isLoopbackLiteral(_ value: String) -> Bool {
        if value == "::1" || value == "[::1]" { return true }
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        let numbers = parts.compactMap { Int($0) }
        guard numbers.count == 4, numbers[0] == 127, numbers.allSatisfy({ (0...255).contains($0) }) else { return false }
        return true
    }

    private static func rejectedArgument(at index: Int) -> DSHManagerError {
        DSHManagerError.validation(ValidationError(
            code: "launch_argument.rejected",
            message: "A reserved, unsafe, or unsupported launch argument was rejected.",
            diagnosticContext: DiagnosticContext(
                operation: "launch.parse",
                errorCategory: "validation",
                underlyingErrorDescription: "argument_index=\(index)"
            ),
            userImpact: "The instance cannot be started with these launch arguments.",
            recoveryActions: [.retry]
        ))
    }
}

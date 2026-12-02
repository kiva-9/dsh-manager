import Foundation
import Testing
@testable import DSHManagerCore

@Suite("DSHManagerError")
struct ErrorMappingTests {
    @Test("Errors expose stable code, impact, and recovery actions")
    func errorContract() {
        let context = DiagnosticContext(
            operation: "registry.resolve",
            instanceID: "instance",
            errorCategory: "network",
            underlyingErrorDescription: "HTTP 503"
        )
        let error = DSHManagerError.registry(RegistryError(
            code: "registry.unavailable",
            message: "The npm Registry is unavailable.",
            diagnosticContext: context,
            isRetryable: true,
            userImpact: "The installed version remains unchanged.",
            recoveryActions: [.retry, .exportDiagnostics]
        ))
        #expect(error.code == "registry.unavailable")
        #expect(error.message == "The npm Registry is unavailable.")
        #expect(error.userImpact == "The installed version remains unchanged.")
        #expect(error.recoveryActions == [.retry, .exportDiagnostics])
        #expect(error.isRetryable)
        #expect(error.diagnosticContext == context)
    }

    @Test("Non-zero exits are not uniformly labelled crashes")
    func nonzeroExitIsNotAlwaysCrash() {
        let normalExit = Fixtures.processExit(kind: .normal, exitCode: 1).failure
        let argumentError = Fixtures.processExit(kind: .argumentError, exitCode: 1).failure
        let signalExit = Fixtures.processExit(kind: .signal, exitCode: -1, signal: 9).failure
        let startupFailure = Fixtures.processExit(kind: .startupFailure, exitCode: 1).failure
        let expectedStop = Fixtures.processExit(kind: .expectedStop, exitCode: 0, expected: true).failure

        #expect(!normalExit.isCrash)
        #expect(!argumentError.isCrash)
        #expect(signalExit.isCrash)
        #expect(!startupFailure.isCrash)
        #expect(!expectedStop.isCrash)
        #expect(normalExit.kind != argumentError.kind)
        #expect(normalExit.kind != startupFailure.kind)
    }

    @Test("Process errors preserve their specific safe description")
    func processErrorMapping() {
        let processError = ProcessError(
            code: "process.argument_error",
            message: "DSH rejected a launch argument.",
            diagnosticContext: DiagnosticContext(operation: "process.start", errorCategory: "arguments"),
            isRetryable: false,
            userImpact: "The instance did not start.",
            recoveryActions: [.retry, .viewLogs]
        )
        let mapped = DSHManagerError.process(processError)
        #expect(mapped.code == "process.argument_error")
        #expect(mapped.message == "DSH rejected a launch argument.")
        #expect(!mapped.message.lowercased().contains("crash"))
    }

    @Test("Cancellation and validation errors remain Codable")
    func cancellationAndValidationCodable() throws {
        let cancellation = DSHManagerError.cancellation
        #expect(cancellation.code == "manager.cancelled")
        #expect(cancellation.isRetryable)
        let decoded = try JSONDecoder().decode(DSHManagerError.self, from: JSONEncoder().encode(cancellation))
        #expect(decoded == cancellation)

        let validation = DSHManagerError.validation(ValidationError(
            code: "validation.invalid",
            message: "Invalid value.",
            userImpact: "No changes were made.",
            recoveryActions: [.retry]
        ))
        let decodedValidation = try JSONDecoder().decode(DSHManagerError.self, from: JSONEncoder().encode(validation))
        #expect(decodedValidation == validation)
    }
}

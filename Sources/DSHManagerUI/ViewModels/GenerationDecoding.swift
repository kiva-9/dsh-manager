import DSHManagerCore
import Foundation

struct UIRuntimeManifest: Codable, Sendable {
    let schemaVersion: Int
    let generation: RuntimeGeneration
}

struct UIActivationManifest: Codable, Sendable {
    let schemaVersion: Int
    let activation: ActivationRecord
}

struct UIDataManifest: Codable, Sendable {
    let schemaVersion: Int
    let generation: DataGeneration
}

enum GenerationManifestReader {
    nonisolated static func runtime(_ record: GenerationRecord) throws -> RuntimeGeneration {
        guard record.kind == .runtime else { throw ManifestError.unexpectedKind }
        let manifest = try JSONDecoder().decode(UIRuntimeManifest.self, from: Data(contentsOf: record.manifestPath.url))
        guard manifest.schemaVersion == 1, manifest.generation.id.rawValue == record.id else {
            throw ManifestError.invalidManifest(record.id)
        }
        return manifest.generation
    }

    nonisolated static func activation(_ record: GenerationRecord) throws -> ActivationRecord {
        guard record.kind == .activation else { throw ManifestError.unexpectedKind }
        let manifest = try JSONDecoder().decode(UIActivationManifest.self, from: Data(contentsOf: record.manifestPath.url))
        guard manifest.schemaVersion == 1, manifest.activation.id.rawValue == record.id else {
            throw ManifestError.invalidManifest(record.id)
        }
        return manifest.activation
    }

    nonisolated static func data(_ record: GenerationRecord) throws -> DataGeneration {
        guard record.kind == .data else { throw ManifestError.unexpectedKind }
        let manifest = try JSONDecoder().decode(UIDataManifest.self, from: Data(contentsOf: record.manifestPath.url))
        guard manifest.schemaVersion == 1, manifest.generation.id.rawValue == record.id else {
            throw ManifestError.invalidManifest(record.id)
        }
        return manifest.generation
    }
}

enum ManifestError: Error, Sendable, CustomStringConvertible {
    case unexpectedKind
    case invalidManifest(String)

    var description: String {
        switch self {
        case .unexpectedKind: return "generation.kind_mismatch"
        case .invalidManifest(let id): return "generation.invalid_manifest:\(id)"
        }
    }
}

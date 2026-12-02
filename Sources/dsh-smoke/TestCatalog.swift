import Foundation

struct CatalogEntry: Codable, Sendable, Hashable {
    let kind: String
    let id: String
    let title: String
    let level: String
    let gates: [String]
    let evidence: [String]
    let postMVP: Bool
}

enum TestCatalog {
    private typealias Spec = (id: String, title: String, level: String, gates: [String], evidence: [String], postMVP: Bool)

    private static let tests: [Spec] = [
        ("T01", "Dynamic dist-tag resolution and immutable installed identity", "U/I/L", ["G0", "G2"], ["E01", "E02", "E08"], false),
        ("T02", "Exact-version metadata validation fails closed", "U/I/L", ["G0", "G2"], ["E01", "E02", "E08"], false),
        ("T03", "SHA-512 SRI verification and corrupted artifact rejection", "U/I/S", ["G0", "G1"], ["E01", "E03"], false),
        ("T04", "Runtime-generated family lockfile consistency", "U/I", ["G0", "G1"], ["E01", "E03"], false),
        ("T05", "Node semver compatibility from target engines", "U/I", ["G0", "G1"], ["E01", "E02"], false),
        ("T06", "Isolated Node and official npm installation", "I/S/L", ["G1", "G2"], ["E02", "E03", "E08"], false),
        ("T07", "Installed CLI and native component smoke", "S/L", ["G1", "G2"], ["E03", "E08"], false),
        ("T08", "npm alias, peer, optional, bundled, bin, and script semantics", "U/I/S", ["G0", "G1"], ["E01", "E03"], false),
        ("T09", "Cache identity includes platform, Node, lock, optional, and script sets", "U/I", ["G0", "G1"], ["E01", "E03"], false),
        ("T10", "Archive path, link, type, mode, and size rejection", "U/I/S", ["G0", "G1"], ["E01", "E03", "E09"], false),
        ("T11", "Profile initialization preserves existing patches", "I/S", ["G1", "G2"], ["E03", "E08"], false),
        ("T12", "Destructive default-profile reset requires confirmation", "I/S/L", ["G1", "G2"], ["E03", "E06", "E08"], false),
        ("T13", "Environment precedence and bootstrap name boundaries", "U/I", ["G0", "G1"], ["E01", "E03"], false),
        ("T14", "Credential permissions and exclusive writer behavior", "X/I/L", ["G0", "G2"], ["E03", "E05", "E08"], false),
        ("T15", "Authentication 401, 303, signed Cookie, and connect flow", "U/X/I/L", ["G0", "G1", "G2"], ["E01", "E04", "E08"], false),
        ("T16", "Origin, Host, and fetch-metadata request fences", "X/I/L", ["G0", "G1", "G2"], ["E01", "E04"], false),
        ("T17", "Readiness requires current ready log plus 303 Cookie", "U/X/I/L", ["G0", "G1", "G2"], ["E01", "E04", "E06"], false),
        ("T18", "Same-Session kernel single-writer lock", "X/I/S", ["G0", "G1"], ["E03", "E05"], false),
        ("T19", "Profile patch serialization and complete atomic writes", "X/I", ["G0", "G1"], ["E03", "E05"], false),
        ("T20", "Reserved desktop profile rejection", "U/I/L", ["G0", "G1", "G2"], ["E01", "E03", "E06"], false),
        ("T21", "Unknown task evidence blocks automatic activation", "U/X/I/L", ["G0", "G1", "G2"], ["E01", "E06", "E08"], false),
        ("T22", "Explicit unknown-task stop confirmation has no race guarantee", "X/I", ["G0", "G1"], ["E03", "E06"], false),
        ("T23", "Process-group stop, grace period, and explicit force boundary", "X/I/S/L", ["G0", "G1", "G2"], ["E03", "E05", "E08"], false),
        ("T24", "Complete update phase sequence and single atomic current switch", "I/S/L", ["G1", "G2"], ["E03", "E06", "E08"], false),
        ("T25", "Pre-switch install failures preserve current and data", "I/S", ["G1"], ["E03", "E06", "E09"], false),
        ("T26", "Post-switch failure rolls back and retains new data", "I/S/L", ["G1", "G2"], ["E03", "E06", "E08"], false),
        ("T27", "Encrypted backup and verified restore", "I/S/L", ["G1", "G2"], ["E03", "E05", "E08"], false),
        ("T28", "Disk-space failure stops before switching", "I/S", ["G1"], ["E03", "E06", "E09"], false),
        ("T29", "npm and Desktop channel domains remain independent", "U/I", ["G0", "G1"], ["E01", "E06", "E07"], false),
        ("T30", "Manager self-update isolation", "I/S/L", ["G0", "G3"], ["E03", "E06", "E10"], false),
        ("T31", "Final app and DMG signature, stapling, and hash verification", "S/L", ["G3"], ["E10", "E11"], false),
        ("T32", "Clean-user DMG installation and Gatekeeper validation", "L", ["G3"], ["E08", "E11"], false),
        ("T33", "Actions approval, candidate identity, and final attestation", "I/L", ["G3"], ["E10", "E12"], false),
        ("T34", "Canary secret scanning and zero-leak diagnostics", "U/X/I/S", ["G0", "G1", "G2"], ["E01", "E05", "E09"], false),
        ("T35", "Reduced Motion and VoiceOver contract", "U/L", ["G0", "G2"], ["E06", "E07", "E08"], false),
        ("T36", "CLT product builds and bundle assembly", "X/S/L", ["G0", "G1", "G2"], ["E03", "E10", "E11"], false),
        ("T37", "Manager detach, broker adopt, and crash recovery", "X/I/L", ["G0", "G1", "G2"], ["E03", "E05", "E08"], false),
        ("T38", "Process CPU, memory, and uptime evidence", "X/I/L", ["G1", "G2"], ["E03", "E06", "E08"], false),
        ("T39", "Live logs, progress, search, export, and diagnostics", "U/X/I/L", ["G0", "G1", "G2"], ["E01", "E05", "E07"], false),
        ("T40", "Multi-version coexistence and explicit historical activation", "I/S/L", ["G1", "G2"], ["E03", "E06", "E08"], false),
        ("T41", "Instance isolation and canonical shared-root locks", "U/I/L", ["G0", "G1", "G2"], ["E01", "E03", "E07"], false),
        ("T42", "Persistent isolated Web Cookie and reauthentication", "I/L", ["G1", "G2"], ["E04", "E07", "E08"], false),
        ("T43", "Background installation stops at READY", "U/X/I/L", ["G0", "G1", "G2"], ["E01", "E03", "E06"], false),
        ("T44", "Light and dark native Operate-state visuals", "U/L", ["G0", "G2"], ["E07", "E08"], false),
        ("T45", "Keyboard, VoiceOver, status text, and error copy", "U/X/L", ["G0", "G1", "G2"], ["E06", "E07", "E08"], false),
        ("T46", "Source, documentation, release artifacts, and provenance completeness", "S/L", ["G3"], ["E08", "E10", "E12"], false),
        ("T47", "Upgrade guide is read only from the exact tarball", "U/S/L", ["G0", "G1", "G2"], ["E01", "E02", "E08"], false),
        ("T48", "Primary product flows are terminal-independent", "U/I/L", ["G1", "G2"], ["E06", "E07", "E08"], false),
        ("T49", "New data generation survives rollback without old-data overwrite", "X/I/L", ["G1", "G2"], ["E03", "E05", "E06", "E08"], false),
        ("T50", "Generation, backup, transaction, deletion, and history protocols", "U/I/L", ["G0", "G1", "G2"], ["E01", "E03", "E06", "E08"], false),
        ("T51", "Bounded EventBus multicast and sequence-gap accounting", "U/X/I", ["G0", "G1"], ["E01", "E06"], false),
        ("T52", "Typed instance configuration and reserved argument rejection", "U/I", ["G0", "G1"], ["E01", "E03", "E06"], false),
        ("T53", "Native inventory, ad-hoc signing, and post-script audit", "I/S/L", ["G1", "G3"], ["E03", "E09", "E11"], false),
        ("T54", "Web loopback origin, handoff, download, and window boundaries", "X/I/L", ["G0", "G1", "G2"], ["E04", "E07", "E09"], false),
        ("T55", "Manager lease and cross-process shared-root contention", "X/I", ["G0", "G1"], ["E03", "E05", "E06"], false)
    ]

    private static let manual: [Spec] = [
        ("M01", "Clean-user first install and real DSH smoke", "L", ["G2"], ["E01", "E02", "E03", "E04", "E08"], false),
        ("M02", "Two real instances, isolation, metrics, and stop boundary", "L", ["G2"], ["E03", "E04", "E05", "E08"], false),
        ("M03", "Real process grace, detach, adopt, and crash recovery", "L", ["G2"], ["E03", "E05", "E08"], false),
        ("M04", "Real update, unknown-task deferral, failure, and rollback", "L", ["G2"], ["E02", "E03", "E06", "E08"], false),
        ("M05", "Backup, restore, space failure, and diagnostic export", "L", ["G2"], ["E03", "E05", "E08", "E09"], false),
        ("M06", "Light, dark, keyboard, VoiceOver, and Reduced Motion acceptance", "L", ["G2"], ["E07", "E08"], false),
        ("M07", "Signed and notarized release validation on a clean Mac", "L", ["G3"], ["E10", "E11"], false),
        ("M08", "Protected Actions approval and final attestation validation", "L", ["G3"], ["E10", "E12"], false)
    ]

    private static let evidence: [Spec] = [
        ("E01", "Automated unit and fixture results", "E", [], [], false),
        ("E02", "Live Registry and exact upgrade-guide snapshot", "E", [], [], false),
        ("E03", "Install, integration, and smoke results", "E", [], [], false),
        ("E04", "Authentication and health evidence", "E", [], [], false),
        ("E05", "Process, lock, and permission evidence", "E", [], [], false),
        ("E06", "State-machine and update evidence", "E", [], [], false),
        ("E07", "UI and accessibility evidence", "E", [], [], false),
        ("E08", "Manual acceptance sign-off", "E", [], [], false),
        ("E09", "Security, redaction, and fault-injection evidence", "E", [], [], false),
        ("E10", "Build and release artifacts", "E", [], [], false),
        ("E11", "Signature and notarization evidence", "E", [], [], false),
        ("E12", "Actions and approval evidence", "E", [], [], false)
    ]

    static func entries() throws -> [CatalogEntry] {
        let entries = tests.map { CatalogEntry(kind: "test", id: $0.id, title: $0.title, level: $0.level,
                                                gates: $0.gates, evidence: $0.evidence, postMVP: $0.postMVP) }
            + manual.map { CatalogEntry(kind: "manual", id: $0.id, title: $0.title, level: $0.level,
                                         gates: $0.gates, evidence: $0.evidence, postMVP: $0.postMVP) }
            + evidence.map { CatalogEntry(kind: "evidence", id: $0.id, title: $0.title, level: $0.level,
                                           gates: $0.gates, evidence: $0.evidence, postMVP: $0.postMVP) }
        let ids = entries.map(\.id)
        let expectedTests = (1...55).map { String(format: "T%02d", $0) }
        let expectedManual = (1...8).map { String(format: "M%02d", $0) }
        let expectedEvidence = (1...12).map { String(format: "E%02d", $0) }
        guard Set(ids).count == ids.count,
              Set(entries.filter { $0.kind == "test" }.map(\.id)) == Set(expectedTests),
              Set(entries.filter { $0.kind == "manual" }.map(\.id)) == Set(expectedManual),
              Set(entries.filter { $0.kind == "evidence" }.map(\.id)) == Set(expectedEvidence) else {
            throw SmokeError("catalog.incomplete", "The test catalog has duplicate or missing IDs.")
        }
        return entries
    }
}

import CryptoKit
import Foundation
import DSHManagerCore

enum BackupCrypto {
    static let magic = Array("DSHBKP01".utf8)
    static let chunkSize = 64 * 1024

    static func encrypt(_ plaintext: Data,
                        key: Data,
                        backupID: BackupID,
                        context: String) throws -> Data {
        let key = SymmetricKey(data: key)
        var output = Data(magic)
        append(UInt32(chunkSize), to: &output)
        let chunkCount = (plaintext.count + chunkSize - 1) / chunkSize
        append(UInt64(chunkCount), to: &output)
        var index = 0
        while index < plaintext.count {
            let end = min(index + chunkSize, plaintext.count)
            let chunk = plaintext.subdata(in: index..<end)
            let sequence = UInt64(index / chunkSize)
            var sequenceBytes = Data()
            append(sequence, to: &sequenceBytes)
            let aad = authenticationData(backupID: backupID, context: context, sequence: sequence)
            let sealed = try AES.GCM.seal(chunk, using: key, nonce: AES.GCM.Nonce(), authenticating: aad)
            output.append(contentsOf: sequenceBytes)
            output.append(contentsOf: sealed.nonce.withUnsafeBytes { Data($0) })
            output.append(sealed.ciphertext)
            output.append(sealed.tag)
            index = end
        }
        output.append(authenticationCode(for: output, key: key, backupID: backupID))
        return output
    }

    static func decrypt(_ payload: Data,
                        key: Data,
                        backupID: BackupID,
                        context: String) throws -> Data {
        guard payload.count >= magic.count + 4 + 8 + 32,
              Array(payload.prefix(magic.count)) == magic else {
            throw BackupCryptoError.invalidFormat
        }
        let macRange = (payload.count - 32)..<payload.count
        let expectedMAC = payload.subdata(in: macRange)
        let body = payload.subdata(in: 0..<(payload.count - 32))
        let key = SymmetricKey(data: key)
        guard constantTimeEqual(expectedMAC, authenticationCode(for: body, key: key, backupID: backupID)) else {
            throw BackupCryptoError.authenticationFailed
        }
        var offset = magic.count
        func readUInt32() -> UInt32? {
            guard offset + 4 <= body.count else { return nil }
            let value = body.subdata(in: offset..<(offset + 4)).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
            offset += 4
            return UInt32(bigEndian: value)
        }
        func readUInt64() -> UInt64? {
            guard offset + 8 <= body.count else { return nil }
            let value = body.subdata(in: offset..<(offset + 8)).withUnsafeBytes { $0.loadUnaligned(as: UInt64.self) }
            offset += 8
            return UInt64(bigEndian: value)
        }
        guard let storedChunkSize = readUInt32(),
              storedChunkSize > 0, storedChunkSize <= 16 * 1024 * 1024,
              let chunkCount = readUInt64(),
              chunkCount <= UInt64(body.count / (8 + 12 + 16)) + 1 else {
            throw BackupCryptoError.invalidFormat
        }
        var plaintext = Data()
        for sequence in 0..<chunkCount {
            guard offset + 8 + 12 + 16 <= body.count else { throw BackupCryptoError.invalidFormat }
            let storedSequence = body.subdata(in: offset..<(offset + 8)).withUnsafeBytes { UInt64(bigEndian: $0.loadUnaligned(as: UInt64.self)) }
            offset += 8
            guard storedSequence == sequence else { throw BackupCryptoError.invalidFormat }
            let nonceData = body.subdata(in: offset..<(offset + 12))
            offset += 12
            let remaining = body.count - offset
            let ciphertextLength: Int
            if sequence + 1 == chunkCount {
                ciphertextLength = remaining
            } else {
                guard remaining >= Int(storedChunkSize) + 16 else { throw BackupCryptoError.invalidFormat }
                ciphertextLength = Int(storedChunkSize) + 16
            }
            guard ciphertextLength >= 16, offset + ciphertextLength <= body.count else { throw BackupCryptoError.invalidFormat }
            let combined = nonceData + body.subdata(in: offset..<(offset + ciphertextLength))
            offset += ciphertextLength
            let sealed = try AES.GCM.SealedBox(combined: combined)
            let aad = authenticationData(backupID: backupID, context: context, sequence: sequence)
            plaintext.append(try AES.GCM.open(sealed, using: key, authenticating: aad))
        }
        guard offset == body.count else { throw BackupCryptoError.invalidFormat }
        return plaintext
    }

    static func randomKey() -> Data {
        SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    }

    private static func authenticationData(backupID: BackupID, context: String, sequence: UInt64) -> Data {
        var data = Data(magic)
        data.append(contentsOf: backupID.rawValue.utf8)
        data.append(0)
        data.append(contentsOf: context.utf8)
        var sequenceData = Data()
        append(sequence, to: &sequenceData)
        data.append(sequenceData)
        return data
    }

    private static func authenticationCode(for body: Data, key: SymmetricKey, backupID: BackupID) -> Data {
        let salt = Data(backupID.rawValue.utf8)
        let prk = HMAC<SHA256>.authenticationCode(for: salt, using: key)
        var info = Data("dsh-manager-backup-hmac-v1".utf8)
        info.append(0x01)
        let okm = HMAC<SHA256>.authenticationCode(for: info, using: SymmetricKey(data: prk))
        return Data(HMAC<SHA256>.authenticationCode(for: body, using: SymmetricKey(data: okm)))
    }

    private static func append<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
        var bigEndian = value.bigEndian
        withUnsafeBytes(of: &bigEndian) { data.append(contentsOf: $0) }
    }

    private static func constantTimeEqual(_ lhs: Data, _ rhs: Data) -> Bool {
        guard lhs.count == rhs.count else { return false }
        var difference: UInt8 = 0
        for index in lhs.indices { difference |= lhs[index] ^ rhs[index] }
        return difference == 0
    }
}

enum BackupCryptoError: Error {
    case invalidFormat
    case authenticationFailed
}

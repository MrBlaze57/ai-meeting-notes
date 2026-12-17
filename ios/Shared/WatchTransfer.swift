import CryptoKit
import Foundation

/// The attachment and digest travel through WatchConnectivity. The receipt only
/// acknowledges import on the paired phone, never publication in Spaces.
struct WatchTransfer: Codable, Sendable, Equatable {
    static let key = "meeting-notes.watch.v1"
    static let receiptKey = "meeting-notes.phone-receipt.v1"
    let id: UUID
    let date: Date
    let interrupted: Bool
    let sha256: String
    let bytes: Int

    init(id: UUID, date: Date, interrupted: Bool, source: URL) throws {
        self.id = id
        self.date = date
        self.interrupted = interrupted
        (bytes, sha256) = try RecordingHash.digest(source)
    }

    func verify(_ file: URL) throws {
        guard try RecordingHash.digest(file) == (bytes, sha256) else { throw WatchTransferError.changed }
    }

    var metadata: [String: Any] { get throws { [Self.key: try JSONEncoder().encode(self)] } }
    var receipt: [String: Any] { get throws { [Self.receiptKey: try JSONEncoder().encode(self)] } }

    static func unpack(_ metadata: [String: Any]?, receipt: Bool = false) throws -> WatchTransfer {
        guard let data = metadata?[receipt ? receiptKey : key] as? Data, data.count < 2048 else {
            throw WatchTransferError.invalid
        }
        let transfer = try JSONDecoder().decode(Self.self, from: data)
        guard transfer.bytes > 0, transfer.bytes <= RecordingHash.limit,
              transfer.sha256.utf8.count == 64, transfer.sha256.allSatisfy(\.isHexDigit),
              transfer.date.timeIntervalSince1970 >= 0, transfer.date <= Date().addingTimeInterval(86400) else {
            throw WatchTransferError.invalid
        }
        return transfer
    }
}

enum WatchTransferError: LocalizedError {
    case changed, invalid, damaged
    var errorDescription: String? {
        switch self {
        case .changed: "The Watch copy changed. Keep the original and retry."
        case .invalid: "The Watch transfer could not be identified."
        case .damaged: "The recording is missing or exceeds 2 GiB."
        }
    }
}

enum RecordingHash {
    static let limit = Int(clamping: Int64(2_147_483_648))
    static func digest(_ url: URL) throws -> (Int, String) {
        var url = url
        url.removeAllCachedResourceValues()
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true,
              let count = values.fileSize, count > 0, count <= limit else { throw WatchTransferError.damaged }
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        var hash = SHA256()
        var read = 0
        while let chunk = try input.read(upToCount: 1 << 20), !chunk.isEmpty {
            try Task.checkCancellation()
            read += chunk.count
            guard read <= count else { throw WatchTransferError.damaged }
            hash.update(data: chunk)
        }
        guard read == count else { throw WatchTransferError.damaged }
        return (read, hash.finalize().map { String(format: "%02x", $0) }.joined())
    }
}

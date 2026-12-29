import CryptoKit
import Security
import EditorCore
import Foundation

struct EditRecord: Codable {
    let source: URL
    let fingerprint: Data
    let owner: Bool
    let pages: [DraftPage]
    let outline: [Bookmark]
    let page: Int?
    let zoom: CGFloat
    let number: Int
    let hadProtection: Bool
}

enum DraftStore {
    static let encryptionPreference = "encryptLocalDrafts"
    static var encryptionEnabled: Bool { UserDefaults.standard.bool(forKey: encryptionPreference) }
    // Existing AES-GCM records have no header. Only explicitly tagged drafts are plain.
    private static let plainHeader = Data("LocalPDFEditor.Plain.v1\n".utf8)
    static func encrypted(_ url: URL) throws -> Bool {
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        return try input.read(upToCount: plainHeader.count) != plainHeader
    }
    static var hasKey: Bool { cached != nil }
    static var enabled: Bool { !UserDefaults.standard.bool(forKey: "disableDrafts") }
    static var days: Int { UserDefaults.standard.object(forKey: "draftDays") as? Int ?? 30 }
    static let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("LocalPDFEditor/Drafts")
    static func file(_ url: URL) -> URL {
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path
        return folder.appendingPathComponent(SHA256.hash(data: Data(path.utf8)).map { String(format: "%02x", $0) }.joined() + ".draft")
    }

    private static var cached: SymmetricKey?
    // A cancelled prompt must not recur on each timer, tab switch or close.
    private static var accessFailure: NSError?
    static var needsRetry: Bool { accessFailure != nil }
    static func allowRetry() { accessFailure = nil }

    private static func key(create: Bool) throws -> SymmetricKey {
        if let cached { return cached }
        if let accessFailure { throw accessFailure }
        var query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "LocalPDFEditor.Drafts.v1", kSecAttrAccount as String: "local",
            kSecReturnData as String: true]
        var result: CFTypeRef?
        var status = SecItemCopyMatching(query as CFDictionary, &result)
        let bytes: Data
        if status == errSecItemNotFound && create {
            bytes = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
            query.removeValue(forKey: kSecReturnData as String)
            query[kSecValueData as String] = bytes
            query[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            status = SecItemAdd(query as CFDictionary, nil)
        } else {
            bytes = result as? Data ?? Data()
        }
        guard status == errSecSuccess, bytes.count == 32 else {
            let error = NSError(domain: NSOSStatusErrorDomain, code: Int(status))
            if status != errSecItemNotFound { accessFailure = error }
            throw error
        }
        let value = SymmetricKey(data: bytes)
        cached = value
        return value
    }

    static func write(_ record: EditRecord) throws {
        let url = file(record.source)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        var directory = folder
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try directory.setResourceValues(values)
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let payload = try encoder.encode(record)
        // Turning protection off never downgrades an existing encrypted draft.
        let existing = FileManager.default.fileExists(atPath: url.path)
        let protect = try encryptionEnabled || (existing && encrypted(url))
        let bytes: Data
        if protect {
            guard let sealed = try AES.GCM.seal(payload, using: key(create: true),
                                                authenticating: Data(url.lastPathComponent.utf8)).combined
            else { throw PDFError.exportFailed }
            bytes = sealed
        } else {
            bytes = plainHeader + payload
        }
        try bytes.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    static func read(_ url: URL, allowKeychain: Bool = true) throws -> EditRecord {
        let bytes = try Data(contentsOf: url)
        let data: Data
        if bytes.starts(with: plainHeader) {
            data = bytes.dropFirst(plainHeader.count)
        } else {
            guard allowKeychain || hasKey else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(errSecInteractionNotAllowed)) }
            let box = try AES.GCM.SealedBox(combined: bytes)
            data = try AES.GCM.open(box, using: key(create: false), authenticating: Data(url.lastPathComponent.utf8))
        }
        let record = try PropertyListDecoder().decode(EditRecord.self, from: data)
        guard file(record.source).lastPathComponent == url.lastPathComponent else { throw PDFError.invalidPage }
        return record
    }

    static func remove(_ url: URL) throws {
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
    }

    static func files() throws -> [URL] {
        guard FileManager.default.fileExists(atPath: folder.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "draft" }
    }

    static func expired(_ url: URL) throws -> Bool {
        guard days > 0, let date = try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate else { return false }
        return Date().timeIntervalSince(date) > Double(days) * 86400
    }
}

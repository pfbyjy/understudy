import CryptoKit
import Foundation
import Security

struct Notice: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

struct Keys: Codable {
    var bot = ""
    var app = ""
    var claude: String?
    var encryption = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }

    private static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "app.understudy.Understudy",
        kSecAttrAccount as String: "Connection"
    ]

    static func read() throws -> Keys? {
        var attributes = query
        attributes[kSecReturnData as String] = true
        var result: CFTypeRef?
        let code = SecItemCopyMatching(attributes as CFDictionary, &result)
        if code == errSecItemNotFound { return nil }
        guard code == errSecSuccess, let data = result as? Data else {
            throw Notice("Unlock the login keychain and reopen Understudy.")
        }
        return try JSONDecoder().decode(Keys.self, from: data)
    }

    func save() throws {
        let value = [kSecValueData as String: try JSONEncoder().encode(self)]
        var code = SecItemUpdate(Self.query as CFDictionary, value as CFDictionary)
        if code == errSecItemNotFound {
            var item = Self.query
            item[kSecValueData as String] = value[kSecValueData as String]
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            code = SecItemAdd(item as CFDictionary, nil)
        }
        guard code == errSecSuccess else { throw Notice("Could not save to the login keychain.") }
    }
}

final class Storage {
    private let directory = URL.applicationSupportDirectory.appending(path: "Understudy", directoryHint: .isDirectory)
    private var url: URL { directory.appending(path: "requests.sealed") }
    private var descriptor: Int32 = -1
    private var key: SymmetricKey?

    func openForWriting() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        descriptor = open(directory.appending(path: "lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard descriptor >= 0, flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            throw Notice("Another copy of Understudy may already be running.")
        }
    }

    deinit { if descriptor >= 0 { close(descriptor) } }

    func load(readOnly: Bool = false) throws -> (Keys, Archive) {
        if !readOnly { try openForWriting() }
        let exists = FileManager.default.fileExists(atPath: url.path)
        let saved = try Keys.read()
        guard saved != nil || !exists else { throw Notice("Restore the Understudy item in Keychain.") }
        let keys = saved ?? Keys()
        if saved == nil && !readOnly { try keys.save() }
        let secret = SymmetricKey(data: keys.encryption)
        var archive = Archive()
        if exists {
            let box = try AES.GCM.SealedBox(combined: Data(contentsOf: url))
            archive = try JSONDecoder().decode(Archive.self, from: AES.GCM.open(box, using: secret))
        }
        if !readOnly { key = secret }
        return (keys, archive)
    }

    func save(_ archive: Archive) throws {
        guard let key, let sealed = try AES.GCM.seal(JSONEncoder().encode(archive), using: key).combined
        else { throw Notice("Cannot save requests on this Mac.") }
        try sealed.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

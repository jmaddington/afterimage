import CryptoKit
import Foundation
import Security

/// Seals pictures that wait on disk for their secret check: AES-256-GCM under a key only Afterimage can read.
// AIDEV-NOTE: privacy-critical. What is sealed is a screenshot with nothing hidden yet. The key never touches the
// AIDEV-NOTE: library folder for a real library: it lives in the Keychain, this device only, never synced.
public final class Vault: @unchecked Sendable {
    public enum Failure: Error { case key(String), sealed }

    private let load: () throws -> SymmetricKey
    private let lock = NSLock()
    private var cached: SymmetricKey?

    private init(_ load: @escaping () throws -> SymmetricKey) { self.load = load }

    /// A key that lasts as long as this process: for tests. What it seals can't be opened after a restart.
    public static func fresh() -> Vault {
        let k = SymmetricKey(size: .bits256)
        return Vault { k }
    }

    /// The key of a throwaway library (`AFTERIMAGE_HOME`), kept in a file beside it so the Keychain is left alone.
    public static func file(_ url: URL) -> Vault {
        Vault {
            if let d = try? Data(contentsOf: url), d.count == 32 { return SymmetricKey(data: d) }
            let k = SymmetricKey(size: .bits256)
            let d = k.withUnsafeBytes { Data($0) }
            guard FileManager.default.createFile(atPath: url.path, contents: d, attributes: [.posixPermissions: 0o600]) else { throw Failure.key("couldn't write the key file") }
            return k
        }
    }

    /// The key of the person's own library, in their login Keychain.
    public static func keychain(service: String = "com.jmaddington.afterimage.waiting") -> Vault {
        Vault {
            let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: "key"]
            var found: CFTypeRef?
            var q = base
            q[kSecReturnData as String] = true
            q[kSecMatchLimit as String] = kSecMatchLimitOne
            let s = SecItemCopyMatching(q as CFDictionary, &found)
            if s == errSecSuccess, let d = found as? Data, d.count == 32 { return SymmetricKey(data: d) }
            guard s == errSecItemNotFound else { throw Failure.key("Keychain said \(s)") }
            let k = SymmetricKey(size: .bits256)
            var add = base
            add[kSecValueData as String] = k.withUnsafeBytes { Data($0) }
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            add[kSecAttrSynchronizable as String] = false
            add[kSecAttrLabel as String] = "Afterimage waiting pictures"
            let a = SecItemAdd(add as CFDictionary, nil)
            if a == errSecDuplicateItem {
                // Another copy of Afterimage made it in the same moment: theirs is the key.
                var theirs: CFTypeRef?
                if SecItemCopyMatching(q as CFDictionary, &theirs) == errSecSuccess, let d = theirs as? Data, d.count == 32 { return SymmetricKey(data: d) }
            }
            guard a == errSecSuccess else { throw Failure.key("Keychain said \(a)") }
            return k
        }
    }

    private func key() throws -> SymmetricKey {
        lock.lock()
        defer { lock.unlock() }
        if let cached { return cached }
        let k = try load()
        cached = k
        return k
    }

    static let magic = Data("AIMG1".utf8)

    public func seal(_ plain: Data) throws -> Data {
        guard let box = try AES.GCM.seal(plain, using: key(), authenticating: Self.magic).combined else { throw Failure.sealed }
        return Self.magic + box
    }

    public func open(_ sealed: Data) throws -> Data {
        guard sealed.starts(with: Self.magic) else { throw Failure.sealed }
        return try AES.GCM.open(AES.GCM.SealedBox(combined: sealed.dropFirst(Self.magic.count)), using: key(), authenticating: Self.magic)
    }
}

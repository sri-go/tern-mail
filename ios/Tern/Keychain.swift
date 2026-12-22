import Foundation
import Security

/// Keeps the session token in the keychain, never in plain settings.
///
/// Releases for the Mac leave that to a program beside the app, which stays the same from one update
/// to the next, so macOS doesn't ask for the keychain password after each (see tern-keychain.c).
enum Keychain {
    private static let service = "dev.tern.mail"

    static func read(_ key: String) -> String? {
        #if os(macOS)
        if MacKeychain.exists {
            if case .done(let value) = MacKeychain.run("read", key) { return value }
            // Saved by a version from before the helper? macOS asks about that one a last time.
            guard !MacKeychain.moved, let old = readItem(key) else { return nil }
            if case .done = MacKeychain.run("save", key, input: old) { forgetOldItem(key) }
            return old
        }
        #endif
        return readItem(key)
    }

    static func save(_ value: String, for key: String) {
        #if os(macOS)
        if case .done = MacKeychain.run("save", key, input: value) { return forgetOldItem(key) }
        #endif
        saveItem(value, for: key)
    }

    static func delete(_ key: String) {
        #if os(macOS)
        if MacKeychain.exists {
            _ = MacKeychain.run("delete", key)
            if MacKeychain.moved { return }
        }
        #endif
        deleteItem(key)
    }

    // ---------- the item itself ----------

    private static func readItem(_ key: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func saveItem(_ value: String, for key: String) {
        deleteItem(key)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecValueData as String: Data(value.utf8),
        ]
        SecItemAdd(query as CFDictionary, nil)
    }

    private static func deleteItem(_ key: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
        ]
        SecItemDelete(query as CFDictionary)
    }

    #if os(macOS)
    /// The helper has it now, so the item an older version saved isn't read again. It's deleted if
    /// macOS lets us without asking for a password.
    private static func forgetOldItem(_ key: String) {
        guard !MacKeychain.moved else { return }
        MacKeychain.moved = true
        SecKeychainSetUserInteractionAllowed(false)
        deleteItem(key)
        SecKeychainSetUserInteractionAllowed(true)
    }
    #endif
}

#if os(macOS)
/// Runs Contents/Helpers/tern-keychain, which only release builds have.
private enum MacKeychain {
    enum Answer {
        case done(String)
        case failed
    }

    /// Apart from the item older versions saved, which the helper couldn't read or replace.
    private static let service = "dev.tern.mail.mac"
    private static let helper = Bundle.main.bundleURL.appending(path: "Contents/Helpers/tern-keychain")
    static let exists = FileManager.default.isExecutableFile(atPath: helper.path)

    /// Whether the sign-in has been handed to the helper.
    static var moved: Bool {
        get { UserDefaults.standard.bool(forKey: "keychainMoved") }
        set { UserDefaults.standard.set(newValue, forKey: "keychainMoved") }
    }

    /// The value goes through pipes: a command's arguments can be seen by every program on the Mac.
    static func run(_ action: String, _ key: String, input: String = "") -> Answer {
        guard exists else { return .failed }
        let process = Process(), stdin = Pipe(), stdout = Pipe()
        process.executableURL = helper
        process.arguments = [action, service, key]
        process.standardInput = stdin
        process.standardOutput = stdout
        // Writing to a helper that has already quit should be an error here, not the end of Tern.
        _ = fcntl(stdin.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        do {
            try process.run()
            try stdin.fileHandleForWriting.write(contentsOf: Data(input.utf8))
            try stdin.fileHandleForWriting.close()
            let output = try stdout.fileHandleForReading.readToEnd() ?? Data()
            process.waitUntilExit()
            return process.terminationStatus == 0 ? .done(String(decoding: output, as: UTF8.self)) : .failed
        } catch {
            return .failed
        }
    }
}
#endif

// SPDX-FileCopyrightText: 2026 Mattia Egloff <mattia.egloff@pm.me>
//
// SPDX-License-Identifier: GPL-3.0-or-later

// Secure storage using iOS Keychain with file-based fallback for simulator

import Foundation
import Security

enum KeychainServiceError: Error {
    case duplicateEntry
    case unknown(OSStatus)
    case notFound
    case invalidData
    case deviceLocked // errSecInteractionNotAllowed (-25308)
}

/// Name-addressed secret storage; `KeychainService` in the app, a fake in tests.
protocol KeychainStoring {
    func save(key: String, data: Data) throws
    func load(key: String) throws -> Data
    func delete(key: String) throws
}

class KeychainService: KeychainStoring {
    static let shared = KeychainService()

    private let service = "app.vauchi.ios"

    // Track if Keychain is available (may fail in simulator)
    private var useFileStorage = false
    private var fileStoragePath: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Vauchi")
            .appendingPathComponent("keystore")
    }

    private init() {
        #if targetEnvironment(simulator)
            // In simulator, test if Keychain works
            let testKey = "__keychain_test__"
            let testData = Data([0x01, 0x02, 0x03])
            do {
                try saveToKeychain(key: testKey, data: testData)
                _ = try loadFromKeychain(key: testKey)
                try deleteFromKeychain(key: testKey)
                print("KeychainService: Keychain working in simulator")
            } catch {
                print("KeychainService: Keychain unavailable (error: \(error)), using file storage")
                useFileStorage = true
                // Ensure directory exists
                if let path = fileStoragePath {
                    try? FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
                }
            }
        #endif
    }

    // MARK: - Public API

    func save(key: String, data: Data) throws {
        if useFileStorage {
            try saveToFile(key: key, data: data)
        } else {
            try saveToKeychain(key: key, data: data)
        }
    }

    func load(key: String) throws -> Data {
        if useFileStorage {
            try loadFromFile(key: key)
        } else {
            try loadFromKeychain(key: key)
        }
    }

    func delete(key: String) throws {
        if useFileStorage {
            try deleteFromFile(key: key)
        } else {
            try deleteFromKeychain(key: key)
        }
    }

    /// Removes all items stored for this app service (used on storage reset, vauchi/private#1018).
    func deleteAll() throws {
        if useFileStorage {
            if let path = fileStoragePath {
                if FileManager.default.fileExists(atPath: path.path) {
                    try FileManager.default.removeItem(at: path)
                }
                try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
            }
        } else {
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
            ]
            let status = SecItemDelete(query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else {
                throw KeychainServiceError.unknown(status)
            }
        }
    }

    // MARK: - Keychain Operations

    /// Non-migrating accessibility class: keeps Core's database encryption key
    /// and cohort notice rollback-guard anchor strictly on this device and out
    /// of iCloud/Finder backups.
    static let requiredAccessibility: CFString = kSecAttrAccessibleWhenUnlockedThisDeviceOnly

    func makeSaveQuery(key: String, data: Data) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecValueData as String: data,
            kSecAttrAccessible as String: Self.requiredAccessibility,
            kSecAttrSynchronizable as String: kCFBooleanFalse as Any,
        ]
    }

    func makeUpdateAttributes(data: Data) -> [String: Any] {
        [
            kSecValueData as String: data,
            kSecAttrAccessible as String: Self.requiredAccessibility,
        ]
    }

    private func saveToKeychain(key: String, data: Data) throws {
        let saveQuery = makeSaveQuery(key: key, data: data)

        let updateQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
        ]

        let updateAttributes = makeUpdateAttributes(data: data)

        // Try to update first (upgrades legacy WhenUnlocked items in place)
        var status = SecItemUpdate(updateQuery as CFDictionary, updateAttributes as CFDictionary)

        if status == errSecItemNotFound {
            status = SecItemAdd(saveQuery as CFDictionary, nil)
        }

        guard status == errSecSuccess else {
            if status == errSecInteractionNotAllowed {
                throw KeychainServiceError.deviceLocked
            }
            throw KeychainServiceError.unknown(status)
        }
    }

    private func loadFromKeychain(key: String) throws -> Data {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]

        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)

        guard status == errSecSuccess else {
            if status == errSecItemNotFound {
                throw KeychainServiceError.notFound
            }
            if status == errSecInteractionNotAllowed {
                throw KeychainServiceError.deviceLocked
            }
            throw KeychainServiceError.unknown(status)
        }

        guard let item = result as? [String: Any],
              let data = item[kSecValueData as String] as? Data
        else {
            throw KeychainServiceError.invalidData
        }

        // Transparently migrate legacy kSecAttrAccessibleWhenUnlocked items from
        // earlier alpha builds to ThisDeviceOnly without losing state.
        let currentAccessibility = item[kSecAttrAccessible as String] as? String
        if currentAccessibility != (Self.requiredAccessibility as String) {
            migrateAccessibilityToDeviceOnly(key: key)
        }

        return data
    }

    private func migrateAccessibilityToDeviceOnly(key: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
        ]
        let attributes: [String: Any] = [
            kSecAttrAccessible as String: Self.requiredAccessibility,
        ]
        _ = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
    }

    private func deleteFromKeychain(key: String) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
        ]

        let status = SecItemDelete(query as CFDictionary)

        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainServiceError.unknown(status)
        }
    }

    // MARK: - File Storage Operations (Fallback for Simulator)

    private func fileURL(for key: String) -> URL? {
        fileStoragePath?.appendingPathComponent(key.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? key)
    }

    private func saveToFile(key: String, data: Data) throws {
        guard let dir = fileStoragePath, let url = fileURL(for: key) else {
            throw KeychainServiceError.unknown(-1)
        }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try data.write(to: url, options: .completeFileProtection)
    }

    private func loadFromFile(key: String) throws -> Data {
        guard let url = fileURL(for: key) else {
            throw KeychainServiceError.unknown(-1)
        }
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw KeychainServiceError.notFound
        }
        return try Data(contentsOf: url)
    }

    private func deleteFromFile(key: String) throws {
        guard let url = fileURL(for: key) else {
            throw KeychainServiceError.unknown(-1)
        }
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }

    // MARK: - Convenience

    func saveString(_ value: String, forKey key: String) throws {
        guard let data = value.data(using: .utf8) else {
            throw KeychainServiceError.invalidData
        }
        try save(key: key, data: data)
    }

    func loadString(forKey key: String) throws -> String {
        let data = try load(key: key)
        guard let string = String(data: data, encoding: .utf8) else {
            throw KeychainServiceError.invalidData
        }
        return string
    }

    // MARK: - Vauchi specific

    func saveStorageKey(_ key: Data) throws {
        try save(key: "storage_key", data: key)
    }

    func loadStorageKey() throws -> Data {
        try load(key: "storage_key")
    }

    func saveIdentityBackup(_ backup: Data) throws {
        try save(key: "identity_backup", data: backup)
    }

    func loadIdentityBackup() throws -> Data {
        try load(key: "identity_backup")
    }
}

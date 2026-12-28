import Foundation

public struct CloudSyncCoordinator: Sendable {
    public init() {}

    static let manifestName = "manifest.json"
    static let appProfilePlain = "app-profile.json"
    static let appProfileEncrypted = "app-profile.sbmbsync"
    static let coreConfigPlain = "sing-box-config.json"
    static let coreConfigEncrypted = "sing-box-config.sbmbsync"

    static func versionedPayloadName(base: String, revision: Int) -> String {
        let suffix = String(UUID().uuidString.prefix(8)).lowercased()
        let ext = (base as NSString).pathExtension
        let stem = (base as NSString).deletingPathExtension
        return ext.isEmpty ? "\(stem)-r\(revision)-\(suffix)" : "\(stem)-r\(revision)-\(suffix).\(ext)"
    }

    static var manifestEncoder: JSONEncoder {
        let e = JSONEncoder(); e.outputFormatting = [.sortedKeys, .prettyPrinted]; e.dateEncodingStrategy = .iso8601
        return e
    }
    static var manifestDecoder: JSONDecoder {
        let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d
    }
    static var profileEncoder: JSONEncoder {
        let e = JSONEncoder(); e.outputFormatting = [.sortedKeys, .prettyPrinted]; return e
    }

    /// Computes a deterministic SHA-256 fingerprint of shared sing-box core configuration by
    /// stripping machine-local `experimental.clash_api` (and removing `experimental` if empty)
    /// and stripping machine-local `services` entries with `type == "api"` (removing `services`
    /// if empty while keeping non-`api` services), then canonically sorting JSON keys.
    /// Falls back to raw SHA-256 for non-object payloads.
    public static func normalizedCoreConfigHash(from rawConfigData: Data) -> String {
        guard var root = (try? JSONSerialization.jsonObject(with: rawConfigData)) as? [String: Any] else {
            return SyncCrypto.sha256Hex(rawConfigData)
        }
        if var experimental = root["experimental"] as? [String: Any] {
            experimental.removeValue(forKey: "clash_api")
            if experimental.isEmpty {
                root.removeValue(forKey: "experimental")
            } else {
                root["experimental"] = experimental
            }
        }
        if let services = root["services"] as? [Any] {
            let filteredServices = services.filter { item in
                guard let dict = item as? [String: Any],
                      (dict["type"] as? String) == "api" else {
                    return true
                }
                return false
            }
            if filteredServices.isEmpty {
                root.removeValue(forKey: "services")
            } else {
                root["services"] = filteredServices
            }
        }
        guard let canonical = try? JSONSerialization.data(
            withJSONObject: root,
            options: [.sortedKeys, .withoutEscapingSlashes]
        ) else {
            return SyncCrypto.sha256Hex(rawConfigData)
        }
        return SyncCrypto.sha256Hex(canonical)
    }

    public func inspect(
        backend: any CloudSyncBackend,
        backendKind: SyncBackendKind = .disabled,
        lastSyncedRevision: Int,
        localAppProfileHash: String,
        localCoreConfigHash: String
    ) async throws -> CloudSyncInspection {
        let checkedAt = Date()
        guard let data = try await backend.readFile(named: Self.manifestName) else {
            return CloudSyncInspection(backend: backendKind, remoteManifest: nil, comparison: .noRemote,
                                       hasRemoteAppProfileUpdate: false, hasRemoteCoreConfigUpdate: false, checkedAt: checkedAt)
        }
        let remote: SyncManifest
        do { remote = try Self.manifestDecoder.decode(SyncManifest.self, from: data) }
        catch { throw CloudSyncError.invalidManifest }
        if remote.schemaVersion > 1 { throw CloudSyncError.incompatibleVersion(remote.schemaVersion) }

        let appHash = remote.appProfileSHA256 ?? ""
        let remoteCorePreferredHash = remote.coreConfigNormalizedSHA256 ?? remote.coreConfigSHA256 ?? ""
        let coreMatchesLocal: Bool = {
            if remoteCorePreferredHash.isEmpty {
                return localCoreConfigHash.isEmpty
            }
            if localCoreConfigHash == remoteCorePreferredHash {
                return true
            }
            if let rawHash = remote.coreConfigSHA256, !rawHash.isEmpty, localCoreConfigHash == rawHash {
                return true
            }
            return false
        }()
        let hasAppUpdate = !appHash.isEmpty && appHash != localAppProfileHash
        let hasCoreUpdate = !remoteCorePreferredHash.isEmpty && !coreMatchesLocal

        let comparison: SyncComparisonState
        if remote.revision == lastSyncedRevision {
            // Same baseline revision: any hash drift means local changes (=localNewer) unless remote
            // was advanced by another device which bumps revision; keep simple: if hashes differ from
            // local and revision equal to lastSynced, treat as inSync when hashes match, else localNewer.
            // However if local hashes are empty (never synced locally tracked) fall back to inSync when revision matches.
            if appHash == localAppProfileHash && coreMatchesLocal {
                comparison = .inSync
            } else if localAppProfileHash.isEmpty && localCoreConfigHash.isEmpty {
                comparison = .inSync
            } else {
                comparison = .localNewer
            }
        } else if remote.revision > lastSyncedRevision {
            // Remote advanced. If local also diverged from last synced hashes we cannot know baseline
            // hashes here; caller passes current local hashes. If remote revision > last and hashes
            // differ, it's remoteNewer (common case). Diverged is used by push conflict path.
            comparison = .remoteNewer
        } else {
            comparison = .localNewer
        }
        return CloudSyncInspection(backend: backendKind, remoteManifest: remote, comparison: comparison,
                                   hasRemoteAppProfileUpdate: hasAppUpdate, hasRemoteCoreConfigUpdate: hasCoreUpdate,
                                   checkedAt: checkedAt)
    }

    // Convenience matching spec signature (without backendKind)
    public func inspect(
        backend: any CloudSyncBackend,
        lastSyncedRevision: Int,
        localAppProfileHash: String,
        localCoreConfigHash: String
    ) async throws -> CloudSyncInspection {
        try await inspect(backend: backend, backendKind: .disabled, lastSyncedRevision: lastSyncedRevision,
                          localAppProfileHash: localAppProfileHash, localCoreConfigHash: localCoreConfigHash)
    }

    public static func sanitizeCoreConfigForSync(_ rawConfigData: Data) throws -> Data {
        let value: Any
        do {
            value = try JSONSerialization.jsonObject(with: rawConfigData)
        } catch {
            throw CloudSyncError.invalidData(L10n.t("sync_error.core_config_invalid_json"))
        }
        guard var root = value as? [String: Any] else {
            throw CloudSyncError.invalidData(L10n.t("sync_error.core_config_invalid_json"))
        }
        if let services = root["services"] as? [Any] {
            let shared = services.filter { item in
                guard let dict = item as? [String: Any] else { return true }
                return (dict["type"] as? String) != "api"
            }
            if shared.isEmpty { root.removeValue(forKey: "services") }
            else { root["services"] = shared }
        }
        if var experimental = root["experimental"] as? [String: Any] {
            experimental.removeValue(forKey: "clash_api")
            if experimental.isEmpty { root.removeValue(forKey: "experimental") }
            else { root["experimental"] = experimental }
        }
        return try JSONSerialization.data(withJSONObject: root, options: [.sortedKeys, .withoutEscapingSlashes])
    }

    public func push(
        backend: any CloudSyncBackend,
        deviceName: String,
        passphrase: String?,
        encrypt: Bool,
        appProfile: SyncAppProfileSnapshot?,
        coreConfigData: Data?,
        expectedBaseRevision: Int,
        forceOverwrite: Bool = false,
        preserveExistingRemoteCoreConfig: Bool = false
    ) async throws -> SyncManifest {
        if coreConfigData != nil && !encrypt {
            throw CloudSyncError.encryptionRequiredForCoreConfig
        }
        // Conflict check first
        var remoteRevision = 0
        var existingRemoteManifest: SyncManifest?
        if let data = try await backend.readFile(named: Self.manifestName) {
            do {
                let remote = try Self.manifestDecoder.decode(SyncManifest.self, from: data)
                if remote.schemaVersion > 1 { throw CloudSyncError.incompatibleVersion(remote.schemaVersion) }
                remoteRevision = remote.revision
                existingRemoteManifest = remote
                if !forceOverwrite && remote.revision > expectedBaseRevision {
                    throw CloudSyncError.conflictDetected(remoteDevice: remote.deviceName,
                                                           remoteUpdatedAt: remote.updatedAt,
                                                           remoteRevision: remote.revision)
                }
            } catch let e as CloudSyncError { throw e }
            catch { throw CloudSyncError.invalidManifest }
        }
        if encrypt {
            guard let pass = passphrase, !pass.isEmpty else { throw CloudSyncError.missingPassphrase }
        }

        var appFile: String?; var appHash: String?
        var coreFile: String?; var coreHash: String?; var coreNormalizedHash: String?

        // Write immutable payload files BEFORE manifest (atomic commit point).
        // Old payloads are cleaned only after the new manifest is committed.
        var obsoletePayloads: [String] = []
        if let existing = existingRemoteManifest {
            obsoletePayloads += [existing.appProfileFile, existing.coreConfigFile].compactMap { $0 }
        }
        if let appProfile {
            let plain = try Self.profileEncoder.encode(appProfile)
            appHash = SyncCrypto.sha256Hex(plain)
            if encrypt {
                appFile = Self.versionedPayloadName(base: Self.appProfileEncrypted, revision: max(remoteRevision, expectedBaseRevision) + 1)
                try await backend.writeFile(named: appFile!, data: try SyncCrypto.encrypt(plain, passphrase: passphrase ?? ""))
            } else {
                appFile = Self.versionedPayloadName(base: Self.appProfilePlain, revision: max(remoteRevision, expectedBaseRevision) + 1)
                try await backend.writeFile(named: appFile!, data: plain)
            }
        }
        if let coreConfigData {
            let sanitizedCoreConfigData = try Self.sanitizeCoreConfigForSync(coreConfigData)
            // Validate JSON object
            guard let obj = try? JSONSerialization.jsonObject(with: sanitizedCoreConfigData), obj is NSDictionary else {
                throw CloudSyncError.invalidData(L10n.t("sync_error.core_config_invalid_json"))
            }
            coreHash = SyncCrypto.sha256Hex(sanitizedCoreConfigData)
            coreNormalizedHash = Self.normalizedCoreConfigHash(from: sanitizedCoreConfigData)
            coreFile = Self.versionedPayloadName(base: Self.coreConfigEncrypted, revision: max(remoteRevision, expectedBaseRevision) + 1)
            try await backend.writeFile(named: coreFile!, data: try SyncCrypto.encrypt(sanitizedCoreConfigData, passphrase: passphrase ?? ""))
        } else if preserveExistingRemoteCoreConfig,
                  let existingRemote = existingRemoteManifest,
                  existingRemote.encrypted == encrypt {
            coreFile = existingRemote.coreConfigFile
            coreHash = existingRemote.coreConfigSHA256
            coreNormalizedHash = existingRemote.coreConfigNormalizedSHA256
        }

        let newRevision = max(remoteRevision, expectedBaseRevision) + 1
        let manifest = SyncManifest(revision: newRevision, updatedAt: Date(), deviceName: deviceName,
                                    encrypted: encrypt, appProfileFile: appFile, appProfileSHA256: appHash,
                                    coreConfigFile: coreFile, coreConfigSHA256: coreHash,
                                    coreConfigNormalizedSHA256: coreNormalizedHash)
        let mdata = try Self.manifestEncoder.encode(manifest)
        try await backend.commitManifest(data: mdata, expectedRevision: existingRemoteManifest?.revision)
        for oldFile in Set(obsoletePayloads).subtracting([appFile, coreFile].compactMap { $0 }) {
            try? await backend.deleteFile(named: oldFile)
        }
        // Remove pre-versioned legacy names only after a successful manifest commit.
        for legacy in [Self.appProfilePlain, Self.appProfileEncrypted, Self.coreConfigPlain, Self.coreConfigEncrypted] {
            if legacy != appFile && legacy != coreFile && legacy != existingRemoteManifest?.appProfileFile && legacy != existingRemoteManifest?.coreConfigFile {
                try? await backend.deleteFile(named: legacy)
            }
        }
        return manifest
    }

    public func pullAppProfile(backend: any CloudSyncBackend, manifest: SyncManifest, passphrase: String?) async throws -> SyncAppProfileSnapshot {
        guard let file = manifest.appProfileFile else { throw CloudSyncError.remoteFileMissing(Self.appProfilePlain) }
        guard let data = try await backend.readFile(named: file) else { throw CloudSyncError.remoteFileMissing(file) }
        let plain: Data
        if manifest.encrypted {
            guard let pass = passphrase, !pass.isEmpty else { throw CloudSyncError.missingPassphrase }
            plain = try SyncCrypto.decrypt(data, passphrase: pass)
        } else { plain = data }
        if let expected = manifest.appProfileSHA256, !expected.isEmpty {
            guard SyncCrypto.sha256Hex(plain) == expected else { throw CloudSyncError.hashMismatch(field: L10n.t("sync_error.field_app_profile")) }
        }
        return try JSONDecoder().decode(SyncAppProfileSnapshot.self, from: plain)
    }

    public func pullCoreConfig(backend: any CloudSyncBackend, manifest: SyncManifest, passphrase: String?) async throws -> Data {
        guard let file = manifest.coreConfigFile else { throw CloudSyncError.remoteFileMissing(Self.coreConfigPlain) }
        guard let data = try await backend.readFile(named: file) else { throw CloudSyncError.remoteFileMissing(file) }
        let plain: Data
        if manifest.encrypted {
            guard let pass = passphrase, !pass.isEmpty else { throw CloudSyncError.missingPassphrase }
            plain = try SyncCrypto.decrypt(data, passphrase: pass)
        } else { plain = data }
        if let expected = manifest.coreConfigSHA256, !expected.isEmpty {
            guard SyncCrypto.sha256Hex(plain) == expected else { throw CloudSyncError.hashMismatch(field: L10n.t("sync_error.field_core_config")) }
        }
        guard let obj = try? JSONSerialization.jsonObject(with: plain), obj is NSDictionary else {
            throw CloudSyncError.invalidData(L10n.t("sync_error.core_config_invalid_json"))
        }
        return plain
    }
}

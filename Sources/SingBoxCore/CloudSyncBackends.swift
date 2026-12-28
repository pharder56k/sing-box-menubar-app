import Foundation

public protocol CloudSyncBackend: Sendable {
    func testConnection() async throws -> String
    func readFile(named name: String) async throws -> Data?
    func writeFile(named name: String, data: Data) async throws
    func deleteFile(named name: String) async throws
}

enum SyncFilenameValidator {
    static func validate(_ name: String) throws {
        guard !name.isEmpty, !name.contains("/"), !name.contains("\\"), !name.contains("..") else {
            throw CloudSyncError.invalidFilename(name)
        }
    }
}

// MARK: - iCloud Drive

public struct ICloudDriveSyncBackend: CloudSyncBackend {
    public var directoryPath: String
    public init(directoryPath: String) { self.directoryPath = directoryPath }

    var expandedURL: URL {
        URL(fileURLWithPath: (directoryPath as NSString).expandingTildeInPath, isDirectory: true)
    }

    func fileURL(named name: String) throws -> URL {
        try SyncFilenameValidator.validate(name)
        return expandedURL.appendingPathComponent(name)
    }

    public func testConnection() async throws -> String {
        let dir = expandedURL
        let fm = FileManager.default
        // Default iCloud path: verify com~apple~CloudDocs parent exists (iCloud enabled).
        if directoryPath.contains("com~apple~CloudDocs") {
            let cloudDocs = dir.deletingLastPathComponent()
            guard fm.fileExists(atPath: cloudDocs.path) else { throw CloudSyncError.icloudUnavailable }
        }
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        } catch {
            throw CloudSyncError.directoryNotWritable(dir.path)
        }
        let probe = dir.appendingPathComponent(".sync-probe-\(UUID().uuidString)")
        do {
            try Data("ok".utf8).write(to: probe, options: [.atomic])
            _ = try Data(contentsOf: probe)
            try fm.removeItem(at: probe)
        } catch {
            try? fm.removeItem(at: probe)
            throw CloudSyncError.directoryNotWritable(dir.path)
        }
        return L10n.f("sync_backend.icloud_ready_path", dir.path)
    }

    public func readFile(named name: String) async throws -> Data? {
        let url = try fileURL(named: name)
        let fm = FileManager.default
        // Evicted placeholder: ".<name>.icloud"
        let placeholder = url.deletingLastPathComponent()
            .appendingPathComponent(".\(name).icloud")
        if !fm.fileExists(atPath: url.path), fm.fileExists(atPath: placeholder.path) {
            try? fm.startDownloadingUbiquitousItem(at: url)
            for _ in 0..<25 {
                if fm.fileExists(atPath: url.path) { break }
                try await Task.sleep(nanoseconds: 200_000_000)
            }
        }
        guard fm.fileExists(atPath: url.path) else { return nil }
        return try Data(contentsOf: url)
    }

    public func writeFile(named name: String, data: Data) async throws {
        let url = try fileURL(named: name)
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: [.atomic])
        } catch let e as CloudSyncError { throw e }
        catch { throw CloudSyncError.networkError(L10n.f("sync_error.local_write_failed", error.localizedDescription)) }
    }

    public func deleteFile(named name: String) async throws {
        let url = try fileURL(named: name)
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return }
        try fm.removeItem(at: url)
    }
}

// MARK: - WebDAV

public struct WebDAVSyncBackend: CloudSyncBackend {
    public var baseURL: URL
    public var username: String
    public var password: String
    public var session: URLSession

    public init(baseURL: URL, username: String, password: String, session: URLSession = .shared) throws {
        guard let scheme = baseURL.scheme?.lowercased(), !scheme.isEmpty else {
            throw CloudSyncError.invalidWebDAVURL
        }
        guard scheme == "http" || scheme == "https" else {
            throw CloudSyncError.unsupportedScheme(scheme)
        }
        guard baseURL.host != nil, !(baseURL.host?.isEmpty ?? true) else {
            throw CloudSyncError.invalidWebDAVURL
        }
        self.baseURL = baseURL; self.username = username; self.password = password; self.session = session
    }

    private func url(for name: String) throws -> URL {
        try SyncFilenameValidator.validate(name)
        var base = baseURL
        if !base.path.hasSuffix("/") { base = base.appendingPathExtension("") }
        // Ensure trailing slash semantics without mangling path
        var s = base.absoluteString
        if !s.hasSuffix("/") { s += "/" }
        guard let dirURL = URL(string: s) else { throw CloudSyncError.invalidWebDAVURL }
        return dirURL.appendingPathComponent(name)
    }

    private func makeRequest(url: URL, method: String) -> URLRequest {
        var req = URLRequest(url: url)
        req.httpMethod = method
        if !username.isEmpty || !password.isEmpty {
            let cred = "\(username):\(password)"
            if let d = cred.data(using: .utf8) {
                req.setValue("Basic \(d.base64EncodedString())", forHTTPHeaderField: "Authorization")
            }
        }
        return req
    }

    private func send(_ req: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, resp): (Data, URLResponse)
        do { (data, resp) = try await session.data(for: req) }
        catch { throw CloudSyncError.networkError(error.localizedDescription) }
        guard let http = resp as? HTTPURLResponse else { throw CloudSyncError.networkError(L10n.t("sync_error.invalid_server_response")) }
        return (data, http)
    }

    private func checkAuth(_ status: Int) throws {
        if status == 401 || status == 403 { throw CloudSyncError.authenticationFailed }
    }

    private func mkcol() async throws {
        let req = makeRequest(url: baseURL, method: "MKCOL")
        let (_, resp) = try await send(req)
        try checkAuth(resp.statusCode)
        // 201 created, 405/409 etc tolerated — caller re-checks
    }

    public func testConnection() async throws -> String {
        var req = makeRequest(url: baseURL, method: "PROPFIND")
        req.setValue("0", forHTTPHeaderField: "Depth")
        req.setValue("application/xml", forHTTPHeaderField: "Content-Type")
        let (_, resp) = try await send(req)
        try checkAuth(resp.statusCode)
        if resp.statusCode == 404 {
            try await mkcol()
            var req2 = makeRequest(url: baseURL, method: "PROPFIND")
            req2.setValue("0", forHTTPHeaderField: "Depth")
            let (_, resp2) = try await send(req2)
            try checkAuth(resp2.statusCode)
            guard (200...299).contains(resp2.statusCode) || resp2.statusCode == 207 || resp2.statusCode == 405 else {
                throw CloudSyncError.httpStatus(resp2.statusCode)
            }
            return L10n.t("sync_backend.webdav_connected_created")
        }
        guard (200...299).contains(resp.statusCode) || resp.statusCode == 207 else {
            throw CloudSyncError.httpStatus(resp.statusCode)
        }
        return L10n.t("sync_backend.webdav_connected")
    }

    public func readFile(named name: String) async throws -> Data? {
        let url = try self.url(for: name)
        let req = makeRequest(url: url, method: "GET")
        let (data, resp) = try await send(req)
        try checkAuth(resp.statusCode)
        if resp.statusCode == 404 { return nil }
        guard (200...299).contains(resp.statusCode) else { throw CloudSyncError.httpStatus(resp.statusCode) }
        return data
    }

    public func writeFile(named name: String, data: Data) async throws {
        let url = try self.url(for: name)
        func put() async throws -> HTTPURLResponse {
            var req = makeRequest(url: url, method: "PUT")
            req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
            req.httpBody = data
            let (_, resp) = try await send(req)
            return resp
        }
        var resp = try await put()
        try checkAuth(resp.statusCode)
        if resp.statusCode == 404 || resp.statusCode == 409 {
            try await mkcol()
            resp = try await put()
            try checkAuth(resp.statusCode)
        }
        guard (200...299).contains(resp.statusCode) else { throw CloudSyncError.httpStatus(resp.statusCode) }
    }

    public func deleteFile(named name: String) async throws {
        let url = try self.url(for: name)
        let req = makeRequest(url: url, method: "DELETE")
        let (_, resp) = try await send(req)
        try checkAuth(resp.statusCode)
        if resp.statusCode == 404 { return }
        guard (200...299).contains(resp.statusCode) else { throw CloudSyncError.httpStatus(resp.statusCode) }
    }
}

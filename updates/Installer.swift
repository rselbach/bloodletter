import Foundation

// One serial delegate queue per transfer. Refuse oversized responses before
// buffering them and allow GitHub's release asset redirects only.
final class Transfer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private var data = Data()
    private let limit: Int
    private let progress: (Int) -> Void
    private var result: CheckedContinuation<Data, Error>?
    private var percent = 0

    init(limit: Int, progress: @escaping (Int) -> Void = { _ in }) {
        self.limit = limit
        self.progress = progress
    }

    func fetch(_ url: URL) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            result = continuation
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForResource = 180
            config.requestCachePolicy = .reloadIgnoringLocalCacheData
            let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
            session.dataTask(with: url).resume()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        let hosts = ["github.com", "release-assets.githubusercontent.com", "objects.githubusercontent.com"]
        guard task.originalRequest?.url != Feed.url, let url = request.url,
              url.scheme == "https", hosts.contains(url.host ?? ""), url.port == nil
        else { return completionHandler(nil) }
        completionHandler(request)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
        guard chunk.count <= limit - data.count else { dataTask.cancel(); return }
        data.append(chunk)
        let next = data.count * 100 / limit
        if next != percent { percent = next; progress(next) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        defer { result = nil; session.finishTasksAndInvalidate() }
        if let error { result?.resume(throwing: error) }
        else if (task.response as? HTTPURLResponse)?.statusCode == 200 { result?.resume(returning: data) }
        else { result?.resume(throwing: URLError(.badServerResponse)) }
    }
}

private func run(_ command: String, _ args: [String]) throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: command)
    process.arguments = args
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { throw UpdateError.install }
}

final class StagedUpdate {
    private let directory: URL
    private let app: URL
    private let candidate: URL
    private let release: Release
    private let requirement: String

    static let developerID = """
    anchor apple generic and identifier "\(Release.id)" and \
    certificate 1[field.1.2.840.113635.100.6.2.6] exists and \
    certificate leaf[field.1.2.840.113635.100.6.1.13] exists and \
    certificate leaf[subject.OU] = "LS8YD2TR79" and notarized
    """

    static func writable(_ app: URL) -> Bool {
        let files = FileManager.default
        return !app.pathComponents.contains("AppTranslocation") &&
            files.isWritableFile(atPath: app.path) &&
            files.isWritableFile(atPath: app.deletingLastPathComponent().path)
    }

    init(app: URL, release: Release, archive: Data, requirement: String = developerID) throws {
        guard let zip = release.artifacts.first(where: { $0.kind == "app-zip" })
        else { throw UpdateError.invalid }
        try zip.verify(archive)
        self.app = app
        self.release = release
        self.requirement = requirement
        let files = FileManager.default
        directory = try files.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                  appropriateFor: app, create: true)
        let file = directory.appendingPathComponent("download.zip")
        candidate = directory.appendingPathComponent("Bloodletter.app")
        do {
            try archive.write(to: file)
            try run("/usr/bin/ditto", ["-x", "-k", file.path, directory.path])
            try files.removeItem(at: file)
            try verify()
        } catch {
            try? files.removeItem(at: directory)
            throw error
        }
    }

    deinit { try? FileManager.default.removeItem(at: directory) }

    private func verify() throws {
        let attributes = try candidate.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard attributes.isDirectory == true, attributes.isSymbolicLink == false
        else { throw UpdateError.invalid }
        try run("/usr/bin/codesign", ["--verify", "--deep", "--strict", "-R=" + requirement, candidate.path])
        let info = try NSDictionary(contentsOf: candidate.appendingPathComponent("Contents/Info.plist"),
                                    error: ())
        guard info["CFBundleIdentifier"] as? String == Release.id,
              info["CFBundleExecutable"] as? String == "Bloodletter",
              info["CFBundleVersion"] as? String == String(release.build),
              info["CFBundleShortVersionString"] as? String == release.version,
              let minimum = info["LSMinimumSystemVersion"] as? String,
              minimum == release.artifacts.first(where: { $0.kind == "app-zip" })?.minimum_os
        else { throw UpdateError.invalid }
        try run("/usr/bin/lipo", [candidate.appendingPathComponent("Contents/MacOS/Bloodletter").path,
                                 "-verify_arch", "arm64"])
    }

    // Never delete the running app first. The old bundle remains available
    // for rollback until Launch Services has accepted the replacement.
    func install(currentBuild: Int, reopen: [String]?) throws {
        try verify()
        let info = try NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"), error: ())
        guard info["CFBundleVersion"] as? String == String(currentBuild), currentBuild < release.build,
              info["CFBundleIdentifier"] as? String == Release.id else { throw UpdateError.invalid }
        func swap() throws {
            guard renamex_np(candidate.path, app.path, UInt32(RENAME_SWAP)) == 0
            else { throw UpdateError.install }
        }
        try swap()
        if let paths = reopen {
            do {
                try run("/usr/bin/open", ["-n", app.path, "--args"] + paths)
            } catch {
                try swap()
                throw error
            }
        }
    }
}

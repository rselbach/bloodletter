import CryptoKit
import Foundation

private func rejects(_ operation: () throws -> Void) {
    do { try operation(); fatalError("Unexpectedly accepted an invalid update") }
    catch {}
}

@main struct UpdateTests {
    static func main() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: root) }
        let installed = root.appendingPathComponent("Blood Letter.app")
        let next = root.appendingPathComponent("Bloodletter.app")
        let archive = root.appendingPathComponent("update.zip")
        let version = "0.0.2"

        func run(_ path: String, _ args: String...) throws {
            let task = Process()
            task.executableURL = URL(fileURLWithPath: path)
            task.arguments = args
            try task.run()
            task.waitUntilExit()
            precondition(task.terminationStatus == 0)
        }

        func app(_ path: URL, _ build: Int) throws {
            let contents = path.appendingPathComponent("Contents")
            let bin = contents.appendingPathComponent("MacOS/Bloodletter")
            try files.createDirectory(at: bin.deletingLastPathComponent(), withIntermediateDirectories: true)
            try files.copyItem(at: URL(fileURLWithPath: CommandLine.arguments[0]), to: bin)
            let plist = ["CFBundleIdentifier": Release.id, "CFBundleExecutable": "Bloodletter",
                         "CFBundleVersion": String(build), "CFBundleShortVersionString": version,
                         "CFBundlePackageType": "APPL", "LSMinimumSystemVersion": "15.0"]
            try PropertyListEncoder().encode(plist).write(to: contents.appendingPathComponent("Info.plist"))
            try run("/usr/bin/codesign", "--force", "--sign", "-", path.path)
        }

        try app(installed, 1)
        try app(next, 2)
        try run("/usr/bin/ditto", "-c", "-k", "--keepParent", next.path, archive.path)
        let data = try Data(contentsOf: archive)
        let items = ["zip", "dmg"].map { ext in
            Artifact(kind: ext == "zip" ? "app-zip" : "dmg", os: "macos", arch: "arm64",
                     minimum_os: "15.0", url: Release.download(version, ext),
                     size: data.count, sha256: Artifact.digest(data))
        }
        let release = Release(schema: 1, app: Release.id, channel: "stable", version: version, build: 2,
                              published_at: "2026-10-19T00:00:00Z",
                              notes_url: URL(string: "\(Release.repository)/tag/v\(version)")!, artifacts: items)
        let signer = Curve25519.Signing.PrivateKey()
        let key = signer.publicKey.rawRepresentation
        func signed(_ payload: Data) throws -> Data {
            let signature = try signer.signature(for: Feed.context + payload)
            return try JSONEncoder().encode(Feed(payload: payload, signature: signature))
        }
        let payload = try JSONEncoder().encode(release)
        let envelope = try signed(payload)
        let checked = try Feed.open(envelope, key: key)
        var combined = release
        combined.linux = LinuxArtifact.architectures.map { arch in
            LinuxArtifact(arch: arch, url: LinuxArtifact.download(version, arch),
                          size: data.count, sha256: Artifact.digest(data))
        }
        let crossPlatform = try Feed.open(signed(JSONEncoder().encode(combined)), key: key)
        precondition(crossPlatform.linux?.count == 2 && crossPlatform.artifacts.count == 2)
        combined.linux = Array(repeating: combined.linux![0], count: 2)
        rejects { _ = try Feed.open(signed(JSONEncoder().encode(combined)), key: key) }
        let zip = try checked.candidate(build: 1, os: "26.1", writable: true)
        let dmg = try checked.candidate(build: 1, os: "15.0", writable: false)
        let old = try checked.candidate(build: 3, os: "26.0", writable: true)
        precondition(zip?.kind == "app-zip" && dmg?.kind == "dmg" && old == nil)
        rejects { _ = try checked.candidate(build: 1, os: "14.9", writable: true) }
        rejects { _ = try Feed.open(envelope) }
        rejects { _ = try Feed.open(Data(count: Feed.limit + 1), key: key) }
        for original in [Release.id, "github.com"] {
            let changed = String(decoding: payload, as: UTF8.self).replacingOccurrences(of: original, with: "greendale.edu")
            rejects { _ = try Feed.open(signed(Data(changed.utf8)), key: key) }
        }
        rejects { try items[0].verify(Data(data.reversed())) }
        // Test with an ad-hoc identity, which the production policy must reject.
        rejects { _ = try StagedUpdate(app: installed, release: release, archive: data) }
        let staged = try StagedUpdate(app: installed, release: release, archive: data,
                                      requirement: "identifier \"\(Release.id)\"")
        func installedBuild() throws -> String? {
            try NSDictionary(contentsOf: installed.appendingPathComponent("Contents/Info.plist"),
                             error: ())["CFBundleVersion"] as? String
        }
        rejects { try staged.install(currentBuild: 3, reopen: nil) }
        let before = try installedBuild()
        precondition(before == "1")
        try staged.install(currentBuild: 1, reopen: nil)
        let after = try installedBuild()
        precondition(after == "2")
        print("Update feed, policy and atomic installation passed")
    }
}

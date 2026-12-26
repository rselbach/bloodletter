import CryptoKit
import Foundation

// TableBricks schema 1, with a separate signing context for Blood Letter.
struct Feed: Codable {
    static let url = URL(string: "https://rselbach.github.io/bloodletter/update.json")!
    static let key = Data(base64Encoded: "2obyIySbPw8xSuXQwzSw2sCbOixUww08jk95se82unc=")!
    static let context = Data("bloodletter-update-feed-v1\n".utf8)
    static let limit = 64 * 1024
    let payload: Data
    let signature: Data

    static func open(_ data: Data, key: Data = key) throws -> Release {
        guard data.count <= limit else { throw UpdateError.invalid }
        let envelope = try JSONDecoder().decode(Self.self, from: data)
        let verifier = try Curve25519.Signing.PublicKey(rawRepresentation: key)
        guard verifier.isValidSignature(envelope.signature, for: context + envelope.payload)
        else { throw UpdateError.invalid }
        let release = try JSONDecoder().decode(Release.self, from: envelope.payload)
        try release.validate()
        return release
    }
}

enum UpdateError: Error { case invalid, incompatible, install }

struct Artifact: Codable {
    let kind, os, arch, minimum_os: String
    let url: URL
    let size: Int
    let sha256: String

    func verify(_ data: Data) throws {
        guard data.count == size, Self.digest(data) == sha256 else { throw UpdateError.invalid }
    }

    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

// Older Mac clients validate the exact contents of artifacts. Keep Linux
// downloads in a separate, signed field so those clients can still upgrade.
struct LinuxArtifact: Codable {
    let arch: String
    let url: URL
    let size: Int
    let sha256: String

    static let architectures = ["aarch64", "x86_64"]
    static func download(_ version: String, _ arch: String) -> URL {
        URL(string: "\(Release.repository)/download/v\(version)/Bloodletter-\(version)-linux-\(arch).tar.gz")!
    }
}

struct Release: Codable {
    static let id = "local.bloodletter.editor"
    static let repository = "https://github.com/rselbach/bloodletter/releases"
    let schema: Int
    let app, channel, version: String
    let build: Int
    let published_at: String
    let notes_url: URL
    let artifacts: [Artifact]
    var linux: [LinuxArtifact]?

    static func download(_ version: String, _ ext: String) -> URL {
        URL(string: "\(repository)/download/v\(version)/Bloodletter-\(version)-macos-arm64.\(ext)")!
    }

    func validate() throws {
        guard schema == 1, app == Self.id, channel == "stable", build > 0,
              version.wholeMatch(of: #/[0-9]+\.[0-9]+\.[0-9]+/#) != nil,
              ISO8601DateFormatter().date(from: published_at) != nil,
              notes_url.absoluteString == "\(Self.repository)/tag/v\(version)",
              artifacts.map(\.kind).sorted() == ["app-zip", "dmg"]
        else { throw UpdateError.invalid }
        if let linux {
            guard linux.map(\.arch).sorted() == LinuxArtifact.architectures else { throw UpdateError.invalid }
            for item in linux {
                guard item.url == LinuxArtifact.download(version, item.arch),
                      (1...128*1024*1024).contains(item.size),
                      item.sha256.wholeMatch(of: #/[0-9a-f]{64}/#) != nil
                else { throw UpdateError.invalid }
            }
        }
        for item in artifacts {
            let ext = item.kind == "app-zip" ? "zip" : "dmg"
            guard item.os == "macos", item.arch == "arm64",
                  item.minimum_os.wholeMatch(of: #/[0-9]+\.[0-9]+(\.[0-9]+)?/#) != nil,
                  item.url == Self.download(version, ext),
                  (1...128*1024*1024).contains(item.size),
                  item.sha256.wholeMatch(of: #/[0-9a-f]{64}/#) != nil
            else { throw UpdateError.invalid }
        }
    }

    func candidate(build current: Int, os: String, writable: Bool) throws -> Artifact? {
        guard build > current else { return nil }
        guard let item = artifacts.first(where: { $0.kind == (writable ? "app-zip" : "dmg") }),
              os.compare(item.minimum_os, options: .numeric) != .orderedAscending
        else { throw UpdateError.incompatible }
        return item
    }
}

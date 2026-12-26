import CryptoKit
import Foundation

// Run inside the release environment. Only the public verifier ships with the app.
@main struct SignFeed {
    static func main() throws {
        let args = CommandLine.arguments
        guard args.count == 6, let build = Int(args[2]),
              let input = readLine(), let seed = Data(base64Encoded: input)
        else { throw UpdateError.invalid }
        let signer = try Curve25519.Signing.PrivateKey(rawRepresentation: seed)
        guard signer.publicKey.rawRepresentation == Feed.key else { throw UpdateError.invalid }
        let version = args[1]
        let artifacts = try ["zip", "dmg"].map { ext in
            let url = Release.download(version, ext)
            let file = URL(fileURLWithPath: args[4]).appendingPathComponent(url.lastPathComponent)
            let data = try Data(contentsOf: file)
            return Artifact(kind: ext == "zip" ? "app-zip" : "dmg", os: "macos", arch: "arm64",
                            minimum_os: args[3], url: url, size: data.count, sha256: Artifact.digest(data))
        }
        let linux = try LinuxArtifact.architectures.map { arch in
            let url = LinuxArtifact.download(version, arch)
            let file = URL(fileURLWithPath: args[5]).appendingPathComponent(url.lastPathComponent)
            let data = try Data(contentsOf: file)
            return LinuxArtifact(arch: arch, url: url, size: data.count, sha256: Artifact.digest(data))
        }
        let release = Release(schema: 1, app: Release.id, channel: "stable", version: version,
                              build: build, published_at: ISO8601DateFormatter().string(from: Date()),
                              notes_url: URL(string: "\(Release.repository)/tag/v\(version)")!,
                              artifacts: artifacts, linux: linux)
        let payload = try JSONEncoder().encode(release)
        let signature = try signer.signature(for: Feed.context + payload)
        let data = try JSONEncoder().encode(Feed(payload: payload, signature: signature))
        _ = try Feed.open(data)
        FileHandle.standardOutput.write(data)
    }
}

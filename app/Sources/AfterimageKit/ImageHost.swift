import AfterimageEngine
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Apple image services for the engine. `encode` only ever receives frames whose secrets are already frosted;
/// `stash` receives them as they were on screen and writes them sealed (see `Vault`).
public final class ImageHost: HostServices, @unchecked Sendable {
    public var onChange: (@Sendable () -> Void)?
    private let vault: Vault
    /// `vault`: what seals pictures that wait. The default lasts only as long as the process.
    public init(vault: Vault = .fresh()) { self.vault = vault }

    // AIDEV-NOTE: privacy-critical. Nothing of the picture or its text reaches the disk here except inside the seal.
    // AIDEV-NOTE: written under another name first, so a half-written file is never taken for a waiting picture.
    public func stash(rgba: Data, width: UInt32, height: UInt32, stride: UInt32, rest: Data, path: String) throws -> UInt64 {
        try autoreleasepool {
            guard let full = Pixels.image(Bitmap(data: rgba, width: Int(width), height: Int(height), stride: Int(stride))) else {
                throw HostError.Failed(reason: "bad frame")
            }
            let picture = NSMutableData()
            try write(full, into: CGImageDestinationCreateWithData(picture, UTType.heic.identifier as CFString, 1, nil), quality: 0.9)
            var plain = Data()
            withUnsafeBytes(of: UInt32(rest.count).littleEndian) { plain.append(contentsOf: $0) }
            plain.append(rest)
            plain.append(picture as Data)
            let sealed: Data
            do { sealed = try vault.seal(plain) } catch { throw HostError.Failed(reason: "couldn't seal: \(error)") }
            let part = path + ".part"
            guard FileManager.default.createFile(atPath: part, contents: sealed, attributes: [.posixPermissions: 0o600]) else {
                throw HostError.Failed(reason: "couldn't write the file")
            }
            do { try FileManager.default.moveItem(atPath: part, toPath: path) } catch {
                try? FileManager.default.removeItem(atPath: part)
                throw HostError.Failed(reason: "couldn't write the file")
            }
            return UInt64(sealed.count)
        }
    }

    public func unstash(path: String) throws -> Stashed {
        try autoreleasepool {
            guard let sealed = FileManager.default.contents(atPath: path) else { throw HostError.Failed(reason: "unreadable file") }
            let plain: Data
            do { plain = try vault.open(sealed) } catch { throw HostError.Failed(reason: "couldn't open: \(error)") }
            guard plain.count >= 4 else { throw HostError.Failed(reason: "too short") }
            let n = Int(plain.prefix(4).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }.littleEndian)
            guard plain.count >= 4 + n else { throw HostError.Failed(reason: "too short") }
            let rest = plain.subdata(in: plain.startIndex + 4 ..< plain.startIndex + 4 + n)
            let picture = plain.subdata(in: plain.startIndex + 4 + n ..< plain.endIndex)
            guard let src = CGImageSourceCreateWithData(picture as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
                  let image = CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
                  let b = Pixels.bitmap(image) else { throw HostError.Failed(reason: "unreadable picture") }
            return Stashed(rgba: b.data, width: UInt32(b.width), height: UInt32(b.height), stride: UInt32(b.stride), rest: rest)
        }
    }

    public func encode(rgba: Data, width: UInt32, height: UInt32, stride: UInt32, path: String, thumbPath: String) throws -> Encoded {
        try autoreleasepool {
            guard let full = Pixels.image(Bitmap(data: rgba, width: Int(width), height: Int(height), stride: Int(stride))) else {
                throw HostError.Failed(reason: "bad frame")
            }
            let main = Pixels.scaled(full, maxEdge: 2880)
            var bytes = try write(main, to: path, type: .heic, quality: 0.6)
            bytes += try write(Pixels.scaled(main, maxEdge: 720), to: thumbPath, type: .heic, quality: 0.55)
            return Encoded(width: UInt32(main.width), height: UInt32(main.height), bytes: bytes)
        }
    }

    public func modelImage(path: String, maxEdge: UInt32) throws -> Data {
        guard let i = Pixels.load(path, maxEdge: Int(maxEdge)) else { throw HostError.Failed(reason: "unreadable picture") }
        let d = NSMutableData()
        try write(i, into: CGImageDestinationCreateWithData(d, UTType.jpeg.identifier as CFString, 1, nil), quality: 0.8)
        return d as Data
    }

    public func libraryChanged() { onChange?() }

    private func write(_ image: CGImage, to path: String, type: UTType, quality: Double) throws -> UInt64 {
        let d = NSMutableData()
        try write(image, into: CGImageDestinationCreateWithData(d, type.identifier as CFString, 1, nil), quality: quality)
        // Created 0600 from the first byte rather than tightened afterwards.
        guard FileManager.default.createFile(atPath: path, contents: d as Data, attributes: [.posixPermissions: 0o600]) else {
            throw HostError.Failed(reason: "couldn't write the file")
        }
        return UInt64(d.length)
    }

    private func write(_ image: CGImage, into dest: CGImageDestination?, quality: Double) throws {
        guard let dest else { throw HostError.Failed(reason: "no encoder") }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw HostError.Failed(reason: "encoding failed") }
    }
}

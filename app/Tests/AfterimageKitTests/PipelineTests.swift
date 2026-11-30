import AfterimageEngine
import AppKit
import Foundation
import Testing
@testable import AfterimageKit

let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "../../../fixtures").standardizedFileURL

func rulesOnly() -> Config {
    Config(lmUrl: "http://127.0.0.1:9", model: "none", embedModel: "", requireAi: false, describe: .never, maxAgeDays: 0, maxBytes: 0, unloadAfterSecs: 0, developer: false, detail: .brief, customLong: false, customTokens: 900, customChars: 4000, customEdge: 1280)
}

/// Runs a fixture through the real pipeline and returns the saved shot plus what OCR can still read from the saved file.
func saveAndReread(_ name: String, config: Config = rulesOnly()) async throws -> (shot: Shot, seen: String, indexed: String) {
    let dir = FileManager.default.temporaryDirectory.appending(path: "afterimage-\(UUID())")
    defer { try? FileManager.default.removeItem(at: dir) }
    let engine = try Engine(root: dir.path, config: config, host: ImageHost())
    defer { engine.shutdown() }
    let image = try #require(Pixels.load(fixtures.appending(path: "\(name).png").path))
    let bmp = try #require(Pixels.bitmap(image))
    let lines = try Recognizer.lines(in: image)
    let moment = Moment(takenAt: 1_700_000_000_000, trigger: "manual", display: "Test", appName: "Fixture", bundleId: "test", windowTitle: name, url: "", userName: "u", fullName: "U", host: "h", sessions: [], runningApps: [])
    engine.ingest(frame: Frame(rgba: bmp.data, width: UInt32(bmp.width), height: UInt32(bmp.height), stride: UInt32(bmp.stride), lines: lines, moment: moment, displayKey: "t"))
    // A cold model load can take half a minute on a busy Mac.
    for _ in 0..<2400 where try engine.stats().count == 0 && engine.status().discarded == 0 { try await Task.sleep(for: .milliseconds(50)) }
    #expect(engine.status().discarded == 0, "\(engine.status().discardReason)")
    let shot = try #require(try engine.list(filter: Filter(text: "", bundleId: nil, from: nil, to: nil, onlyKept: false, onlyHidden: false), limit: 1, offset: 0).first)
    let saved = try #require(Pixels.load(shot.path))
    #expect(Pixels.load(shot.thumbPath) != nil)
    let seen = try Recognizer.lines(in: saved).map(\.text).joined(separator: "\n")
    let indexed = try engine.lines(id: shot.id).map(\.text).joined(separator: "\n")
    return (shot, seen, indexed)
}

@Suite(.serialized) struct PipelineTests {
    @Test func ocrReadsLinesWithTokens() throws {
        let image = try #require(Pixels.load(fixtures.appending(path: "terminal.png").path))
        let lines = try Recognizer.lines(in: image)
        let l = try #require(lines.first { $0.text.contains("DB_PASSWORD") })
        #expect(l.rect.x > 0.05 && l.rect.x < 0.12 && l.rect.y > 0.2 && l.rect.y < 0.5)
        #expect(!l.tokens.isEmpty)
        for t in l.tokens { #expect(Int(t.start + t.len) <= l.text.unicodeScalars.count) }
    }
    @Test func readingOrderIsRowsThenColumns() {
        func l(_ s: String, _ x: Double, _ y: Double) -> TextLine { TextLine(text: s, rect: Rect(x: x, y: y, w: 0.1, h: 0.02), tokens: []) }
        let out = Recognizer.readingOrder([l("d", 0.5, 0.2), l("b", 0.5, 0.101), l("a", 0.1, 0.104), l("c", 0.1, 0.2)]).map(\.text)
        #expect(out == ["a", "b", "c", "d"])
    }
    @Test(arguments: [
        ("onboarding", ["219-09-9999", "021000021", "9931", "2280"], "Dana Whitfield"),
        ("terminal", ["correct-horse", "battery", "AKIA", "IOSFODNN"], "git status"),
        ("checkout", ["4111", "1111", "737"], "Field notebook"),
    ]) func secretsAreGoneFromPixelsAndIndex(name: String, secrets: [String], keep: String) async throws {
        let r = try await saveAndReread(name)
        for s in secrets {
            #expect(!r.seen.contains(s), "\(s) is still readable in the saved picture")
            #expect(!r.indexed.contains(s), "\(s) is still in the index")
        }
        #expect(r.seen.contains(keep), "over-hidden: \(r.seen)")
        #expect(!r.shot.regions.isEmpty)
    }
    @Test func ordinaryScreensAreLeftAlone() async throws {
        let r = try await saveAndReread("clean")
        #expect(r.shot.regions.isEmpty)
        #expect(r.seen.contains("Password reset page redesign"))
    }
    @Test func twoFactorAndWifiCodesAreHidden() async throws {
        let r = try await saveAndReread("qr")
        #expect(r.shot.regions.count >= 2)
        for s in ["JBSWY3DPEHPK3PXP", "otpauth", "marmalade", "JBSW", "3PXP"] { #expect(!r.seen.contains(s)); #expect(!r.indexed.contains(s)) }
        #expect(r.seen.contains("Scan to set up")); #expect(r.indexed.contains("example.com/menu"))   // a harmless code stays
    }
    @Test func codesAreMarkedAndUndecodableOnesKeepTheirBox() throws {
        let image = try #require(Pixels.load(fixtures.appending(path: "qr.png").path))
        #expect(try Recognizer.lines(in: image).filter(\.code).count == 3)
        let blank = Recognizer.code(nil, CGRect(x: 0.1, y: 0.2, width: 0.3, height: 0.4))
        #expect(blank.code && blank.text.isEmpty && blank.rect.w == 0.3 && abs(blank.rect.y - 0.4) < 1e-9)
    }
    /// Bytes that aren't text: Vision finds the square but has no string for it.
    @Test func aBinaryCodeIsHidden() async throws {
        let r = try await saveAndReread("qr-binary")
        #expect(r.shot.regions.count == 1)
    }
    @Test func savedFilesArePrivate() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "afterimage-\(UUID())")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let img = try #require(Pixels.load(fixtures.appending(path: "clean.png").path))
        let b = try #require(Pixels.bitmap(img))
        let p = dir.appending(path: "a.heic").path, t = dir.appending(path: "a.t.heic").path
        let e = try ImageHost().encode(rgba: b.data, width: UInt32(b.width), height: UInt32(b.height), stride: UInt32(b.stride), path: p, thumbPath: t)
        #expect(e.bytes > 1000 && e.width == 1600)
        for f in [p, t] { #expect((try FileManager.default.attributesOfItem(atPath: f)[.posixPermissions] as? Int) == 0o600) }
        #expect(throws: (any Error).self) { try ImageHost().encode(rgba: Data(), width: 10, height: 10, stride: 40, path: p, thumbPath: t) }
    }
    @Test func aPictureSetAsideIsSealedAndOpensOnlyWithItsKey() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "afterimage-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let img = try #require(Pixels.load(fixtures.appending(path: "onboarding.png").path))
        let b = try #require(Pixels.bitmap(img))
        let rest = Data(#"{"lines":[{"text":"password: hunter22"}]}"#.utf8)
        let host = ImageHost(vault: .file(dir.appending(path: "waiting.key")))
        let p = dir.appending(path: "1-0-0.aimg").path
        let size = try host.stash(rgba: b.data, width: UInt32(b.width), height: UInt32(b.height), stride: UInt32(b.stride), rest: rest, path: p)
        let onDisk = try Data(contentsOf: URL(fileURLWithPath: p))
        #expect(UInt64(onDisk.count) == size && onDisk.starts(with: Data("AIMG1".utf8)))
        #expect((try FileManager.default.attributesOfItem(atPath: p)[.posixPermissions] as? Int) == 0o600)
        #expect(!FileManager.default.fileExists(atPath: p + ".part"))
        // Neither the words nor anything a picture file starts with can be found in it.
        for clear in [rest, Data("hunter22".utf8), Data("ftyp".utf8)] { #expect(onDisk.range(of: clear) == nil) }
        // The same key, read again from its file, opens it: as after a restart.
        let back = try ImageHost(vault: .file(dir.appending(path: "waiting.key"))).unstash(path: p)
        #expect(back.rest == rest && back.width == UInt32(b.width) && back.height == UInt32(b.height))
        let again = try #require(Pixels.image(Bitmap(data: back.rgba, width: Int(back.width), height: Int(back.height), stride: Int(back.stride))))
        #expect(try Recognizer.lines(in: again).map(\.text).joined(separator: " ").contains("Dana"))
        // Another key, or one byte changed, and it stays shut.
        #expect(throws: (any Error).self) { try ImageHost().unstash(path: p) }
        var bent = onDisk
        bent[bent.count / 2] ^= 1
        try bent.write(to: URL(fileURLWithPath: p))
        #expect(throws: (any Error).self) { try host.unstash(path: p) }
    }
    @Test func theKeyFileIsPrivate() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "afterimage-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let k = dir.appending(path: "waiting.key")
        let sealed = try Vault.file(k).seal(Data("x".utf8))
        #expect((try FileManager.default.attributesOfItem(atPath: k.path)[.posixPermissions] as? Int) == 0o600)
        #expect(try Vault.file(k).open(sealed) == Data("x".utf8))
        // Sealed twice, it never looks the same.
        #expect(try Vault.file(k).seal(Data("x".utf8)) != sealed)
    }
    @Test func thumbprintNoticesTypingButNotNothing() throws {
        func img(_ s: String) -> CGImage {
            let c = CGContext(data: nil, width: 1600, height: 1000, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            c.setFillColor(.white); c.fill(CGRect(x: 0, y: 0, width: 1600, height: 1000))
            NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
            (s as NSString).draw(at: NSPoint(x: 300, y: 500), withAttributes: [.font: NSFont.systemFont(ofSize: 22), .foregroundColor: NSColor.black])
            return c.makeImage()!
        }
        let e = try Engine(root: FileManager.default.temporaryDirectory.appending(path: "afterimage-\(UUID())").path, config: rulesOnly(), host: ImageHost())
        defer { e.shutdown() }
        #expect(e.isNew(displayKey: "d", luma: Pixels.thumbprint(img("hello"))))
        #expect(!e.isNew(displayKey: "d", luma: Pixels.thumbprint(img("hello"))))
        #expect(e.isNew(displayKey: "d", luma: Pixels.thumbprint(img("hello w"))))
    }
}

/// Needs LM Studio: AFTERIMAGE_LIVE=1 swift test --filter LiveModel
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["AFTERIMAGE_LIVE"] != nil)) struct LiveModelTests {
    let config = Config(lmUrl: "http://127.0.0.1:1234", model: ProcessInfo.processInfo.environment["AFTERIMAGE_MODEL"] ?? "gemma-4-26b-a4b-it-qat-mlx", embedModel: "text-embedding-nomic-embed-text-v1.5", requireAi: true, describe: .never, maxAgeDays: 0, maxBytes: 0, unloadAfterSecs: 0, developer: false, detail: .brief, customLong: false, customTokens: 900, customChars: 4000, customEdge: 1280)

    @Test func unlabelledSecretsAreHiddenByTheModel() async throws {
        let r = try await saveAndReread("notes", config: config)
        for s in ["marmalade", "tuba", "7725"] {
            #expect(!r.seen.contains(s), "\(s) still readable"); #expect(!r.indexed.contains(s))
        }
        #expect(r.seen.contains("Plumber")); #expect(r.shot.aiChecked)
    }
    @Test func theModelLeavesOrdinaryTextAlone() async throws {
        let r = try await saveAndReread("clean", config: config)
        #expect(r.shot.regions.isEmpty, "\(r.seen)"); #expect(r.shot.aiChecked)
    }
    @Test func describesAndFindsByMeaning() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "afterimage-\(UUID())")
        defer { try? FileManager.default.removeItem(at: dir) }
        var c = config; c.describe = .always
        let engine = try Engine(root: dir.path, config: c, host: ImageHost())
        defer { engine.shutdown() }
        for (i, n) in ["notes", "clean", "checkout"].enumerated() {
            let image = try #require(Pixels.load(fixtures.appending(path: "\(n).png").path))
            let b = try #require(Pixels.bitmap(image))
            engine.ingest(frame: Frame(rgba: b.data, width: UInt32(b.width), height: UInt32(b.height), stride: UInt32(b.stride), lines: try Recognizer.lines(in: image),
                moment: Moment(takenAt: 1_700_000_000_000 + Int64(i), trigger: "manual", display: "", appName: "App", bundleId: "b", windowTitle: n, url: "", userName: "", fullName: "", host: "", sessions: [], runningApps: []), displayKey: "t"))
        }
        for _ in 0..<1800 {
            let s = try engine.stats()
            if s.count == 3 && s.pending == 0 { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        let all = try engine.list(filter: Filter(text: "", bundleId: nil, from: nil, to: nil, onlyKept: false, onlyHidden: false), limit: 9, offset: 0)
        #expect(all.count == 3 && all.allSatisfy { $0.indexed && !$0.description.isEmpty })
        for s in all { print("CAPTION \(s.moment.windowTitle): \(s.description) \(s.tags)") }
        #expect(!all.map(\.description).joined().contains("marmalade"))
        // "shopping" appears nowhere as a word on the checkout screen's OCR.
        let hit = try engine.search(filter: Filter(text: "buying stationery online", bundleId: nil, from: nil, to: nil, onlyKept: false, onlyHidden: false), semantic: true, limit: 5)
        #expect(hit.first?.moment.windowTitle == "checkout", "\(hit.map(\.moment.windowTitle))")
    }
}

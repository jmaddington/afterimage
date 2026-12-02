import AppKit
import Testing
@testable import AfterimageKit

struct LibraryKeysTests {
    func act(_ k: UInt16, _ m: NSEvent.ModifierFlags = [], typing: Bool = false, busy: Bool = false, viewing: Bool = false) -> LibraryKeys.Action? {
        LibraryKeys.action(keyCode: k, modifiers: m, typing: typing, busy: busy, viewing: viewing)
    }
    @Test func arrowsMoveAndDeleteDeletesInTheGrid() {
        #expect(act(123) == .move(dx: -1, dy: 0)); #expect(act(124) == .move(dx: 1, dy: 0))
        #expect(act(126) == .move(dx: 0, dy: -1)); #expect(act(125) == .move(dx: 0, dy: 1))
        #expect(act(36) == .open); #expect(act(49) == .open)
        #expect(act(51) == .delete); #expect(act(117) == .delete)
        // Arrow keys always carry these two flags; they aren't modifiers the person pressed.
        #expect(act(123, [.numericPad, .function]) == .move(dx: -1, dy: 0))
    }
    @Test func withAPictureOpenSidewaysStepsAndSpaceCloses() {
        #expect(act(123, viewing: true) == .move(dx: -1, dy: 0)); #expect(act(124, viewing: true) == .move(dx: 1, dy: 0))
        #expect(act(126, viewing: true) == nil); #expect(act(49, viewing: true) == .close); #expect(act(51, viewing: true) == .delete)
    }
    @Test func gGoesBackToTheGalleryAndShiftDeleteDoesNotAsk() {
        #expect(act(5, viewing: true) == .close); #expect(act(5) == nil); #expect(act(5, typing: true, viewing: true) == nil)
        #expect(act(51, .shift) == .deleteNow); #expect(act(117, .shift, viewing: true) == .deleteNow)
        #expect(act(51, [.shift, .command]) == nil); #expect(act(51, .shift, typing: true) == nil); #expect(act(51, .shift, busy: true) == nil)
    }
    @Test func typingQuestionsAndShortcutsAreLeftAlone() {
        for k: UInt16 in [123, 124, 125, 126, 36, 49, 51] {
            #expect(act(k, typing: true) == nil); #expect(act(k, busy: true) == nil)
            #expect(act(k, .command) == nil); #expect(act(k, .option) == nil); #expect(act(k, .shift) == (k == 51 ? .deleteNow : nil))
        }
        #expect(act(0) == nil)
    }
    @Test func agentSettingsAreValidJSONWithTheAddressAndToken() throws {
        let j = try #require(JSONSerialization.jsonObject(with: Data(AppSettings.agentConfig(port: 4319, token: "tok-123").utf8)) as? [String: Any])
        let a = try #require((j["mcpServers"] as? [String: Any])?["afterimage"] as? [String: Any])
        #expect(a["url"] as? String == "http://127.0.0.1:4319/mcp")
        #expect((a["headers"] as? [String: String])?["Authorization"] == "Bearer tok-123")
    }
    @Test func theMenuSaysWhatIsStillToDo() {
        #expect(AppSettings.queueLine(waiting: 0, toDescribe: 0) == nil)
        #expect(AppSettings.queueLine(waiting: 1, toDescribe: 0) == "1 to check")
        #expect(AppSettings.queueLine(waiting: 0, toDescribe: 1) == "1 to describe")
        #expect(AppSettings.queueLine(waiting: 1234, toDescribe: 56) == "1,234 to check · 56 to describe")
    }
    @Test func agentSettingsForAnotherComputerNameTheOtherAddress() throws {
        let j = try #require(JSONSerialization.jsonObject(with: Data(AppSettings.agentConfig(host: "100.72.164.86", port: 4319, token: "tok-123").utf8)) as? [String: Any])
        let a = try #require((j["mcpServers"] as? [String: Any])?["afterimage"] as? [String: Any])
        #expect(a["url"] as? String == "http://100.72.164.86:4319/mcp")
    }

    @Test func aCallOrAVideoInFrontCountsAsBeingHere() {
        // Still for ten minutes with a two-minute limit: away, unless in a call or watching something.
        #expect(Presence.here(idleSeconds: 60, minutes: 2, call: false, videoInFront: false))
        #expect(!Presence.here(idleSeconds: 600, minutes: 2, call: false, videoInFront: false))
        #expect(Presence.here(idleSeconds: 600, minutes: 15, call: false, videoInFront: false))
        #expect(Presence.here(idleSeconds: 600, minutes: 2, call: true, videoInFront: false))
        #expect(Presence.here(idleSeconds: 600, minutes: 2, call: false, videoInFront: true))
        // A camera is a call. A microphone is, unless what holds it always listens, has no name, or was named by the person.
        #expect(Presence.inCall(camera: true, mic: [], ignoring: []))
        #expect(Presence.inCall(camera: false, mic: ["us.zoom.xos"], ignoring: []))
        #expect(!Presence.inCall(camera: false, mic: ["", "com.apple.corespeechd", "com.apple.siri.helper"], ignoring: []))
        #expect(!Presence.inCall(camera: false, mic: ["com.example.Notetaker"], ignoring: ["com.example.notetaker"]))
        #expect(Presence.inCall(camera: false, mic: ["com.example.Notetaker", "com.google.Chrome.helper"], ignoring: ["com.example.notetaker"]))
    }
}

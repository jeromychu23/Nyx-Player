#if !NYX_CORE_FALLBACK
import AppKit
import Combine
#endif
import CoreGraphics
import Foundation
import GameController
#if canImport(XCTest)
import XCTest
#endif
@testable import NyxPlayer

final class VideoAndCommandTests: XCTestCase {
    func testPlayLaunchWaitsForStableForegroundAndRetriesOnlyOnceFromHome() {
        let home = "mCurrentFocus=Window{01 u0 com.nyx.launcher/.HomeActivity}"
        let play = "mCurrentFocus=Window{02 u0 com.android.vending/.Main}"
        var monitor = PlayLaunchMonitor()
        for _ in 0..<3 { XCTAssertEqual(monitor.observe(home), .waiting) }
        XCTAssertEqual(monitor.observe(home), .retry)
        for _ in 0..<10 { XCTAssertEqual(monitor.observe(home), .waiting) }
        XCTAssertEqual(monitor.observe(play, now: 0), .waiting)
        XCTAssertEqual(monitor.observe(play, now: 0.4), .waiting)
        XCTAssertEqual(monitor.observe(play, now: 0.9), .waiting)
        XCTAssertEqual(monitor.observe(nil, now: 1), .waiting)
        XCTAssertEqual(monitor.observe(play, now: 2), .waiting)
        XCTAssertEqual(monitor.observe(play, now: 3), .waiting)
        XCTAssertEqual(monitor.observe(play, now: 3.99), .waiting)
        XCTAssertEqual(monitor.observe(play, now: 4), .ready)
    }

    func testPlayLaunchDoesNotRetryOverSignInOrUnknownWindows() {
        var monitor = PlayLaunchMonitor()
        for focus in ["mCurrentFocus=Window{03 u0 com.google.android.gms/.SignIn}",
                      "mCurrentFocus=Window{04 u0 com.android.vending.other/.Main}",
                      "mCurrentFocus=null"] {
            for _ in 0..<6 { XCTAssertEqual(monitor.observe(focus), .waiting) }
        }
    }

    func testSearchCommandIsOneSafelyEncodedShellArgument() throws {
        let dangerous = "a b&c';$(touch /tmp/never-run)貓"
        let command = Destination.search(dangerous).command
        XCTAssertEqual(command.prefix(5),
                       ["am", "start", "-a", "android.intent.action.VIEW", "-d"])
        let uri = try XCTUnwrap(command.dropFirst(5).first)
        XCTAssertTrue(uri.hasPrefix("'market://search?q="))
        XCTAssertTrue(uri.hasSuffix("'"))
        XCTAssertEqual(uri.filter { $0 == "'" }.count, 2,
                       "Encoded query must not escape the guest shell quotes")
        XCTAssertFalse(uri.contains(" "))
        XCTAssertFalse(uri.contains(";"))
        XCTAssertFalse(uri.contains("$("))
        XCTAssertEqual(command.suffix(2), ["-p", "com.android.vending"])
    }

    func testPlayProductLinksForwardOnlyTheApplicationID() {
        let url = "https://play.google.com/store/apps/details"
        let id = "com.bandainamcoent.gget_WW"
        let expected = ["am", "start", "-a", "android.intent.action.VIEW", "-d",
                        "'market://details?id=\(id)'", "-p", "com.android.vending"]
        XCTAssertEqual(Destination.search("\(url)?id=\(id)").command, expected)
        XCTAssertEqual(Destination.search("\(url)?hl=zh_TW&id=\(id)&referrer=abc#more").command, expected)
        for link in ["https://play.google.com.example.org/store/apps/details?id=a.b",
                     "https://user@play.google.com/store/apps/details?id=a.b",
                     "\(url)?id=a.b&id=c.d", "\(url)?id=a..b", "\(url)?id=a.b%27%3B",
                     "\(url)?id=a.b%0A", "\(url)?id", "\(url)/extra?id=a.b"] {
            XCTAssertTrue(Destination.search(link).command[5].hasPrefix("'market://search?q="))
        }
    }

    func testGundamEternalUsesNativeSearch() {
        for title in ["sd鋼彈g世代永恆", "SD鋼彈 G世代 永恆", "SD鋼彈 G世代 永恆 攻略"] {
            let uri = Destination.search(title).command[5]
            XCTAssertEqual(uri.removingPercentEncoding, "'market://search?q=\(title)'")
        }
    }

    func testSearchCommandBoundsLongInput() throws {
        let command = Destination.search(String(repeating: "a", count: 500)).command
        let uri = try XCTUnwrap(command.dropFirst(5).first)
        XCTAssertEqual(uri, "'market://search?q=" + String(repeating: "a", count: 180) + "'")
    }

    func testFrameDimensionsValidateHeaderAndBounds() {
        XCTAssertEqual(FrameCodec.dimensions(TestSupport.littleEndianHeader(width: 1, height: 1))?.width, 1)
        XCTAssertEqual(FrameCodec.dimensions(TestSupport.littleEndianHeader(
            width: UInt32(Profile.width), height: UInt32(Profile.height)))?.height, Profile.height)
        XCTAssertNil(FrameCodec.dimensions(Data(repeating: 0, count: 7)))
        XCTAssertNil(FrameCodec.dimensions(TestSupport.littleEndianHeader(width: 0, height: 1)))
        XCTAssertNil(FrameCodec.dimensions(TestSupport.littleEndianHeader(
            width: UInt32(Profile.width + 1), height: 1)))
        XCTAssertEqual(FrameCodec.dimensions(TestSupport.littleEndianHeader(width: 900, height: 1600),
                                             maxWidth: 1600, maxHeight: 900)?.height, 1600)
    }

    func testVideoCaptureUsesBoundedDefaultAndFullEnhancedResolution() {
        let screen = ScreenSpec(2560, 1440, 360)
        let standard = VideoLink.captureSize(screen: screen, enhancedGraphics: false)
        XCTAssertEqual(standard.width, 1600)
        XCTAssertEqual(standard.height, 900)
        let enhanced = VideoLink.captureSize(screen: screen, enhancedGraphics: true)
        XCTAssertEqual(enhanced.width, 2560)
        XCTAssertEqual(enhanced.height, 1440)
    }

    func testVideoCaptureDoesNotUpscaleSmallScreens() {
        let capture = VideoLink.captureSize(screen: ScreenSpec(1280, 720, 240), enhancedGraphics: false)
        XCTAssertEqual(capture.width, 1280)
        XCTAssertEqual(capture.height, 720)
    }

    func testGuestOrientationPreservesTabletAndPhoneBaseDirections() {
        let landscape = "mCurrentAppOrientation=SCREEN_ORIENTATION_LANDSCAPE\n  mCurrentRotation=ROTATION_90\n"
        XCTAssertEqual(DisplayGeometry.panelAcceleration(landscape), "9.77:0:0.81")
        XCTAssertEqual(DisplayGeometry.panelAcceleration(landscape.replacingOccurrences(of: "LANDSCAPE", with: "UNSPECIFIED")), "0:9.77:0.81")
        XCTAssertNil(DisplayGeometry.panelAcceleration(""))
        let tablet = ScreenSpec(2560, 1440, 360)
        XCTAssertEqual(DisplayGeometry.orientedGuestSize(screen: tablet, frameVertical: false).width, 2560)
        XCTAssertEqual(DisplayGeometry.orientedGuestSize(screen: tablet, frameVertical: true).width, 1440)
        let phone = ScreenSpec(1080, 1920, 420)
        XCTAssertEqual(DisplayGeometry.orientedGuestSize(screen: phone, frameVertical: true).width, 1080)
        XCTAssertEqual(DisplayGeometry.orientedGuestSize(screen: phone, frameVertical: false).width, 1920)
    }

    func testFrameReadsExactPayloadAndRejectsTruncation() throws {
        let validPipe = Pipe()
        var validData = TestSupport.littleEndianHeader(width: 2, height: 1)
        validData.append(Data([255, 0, 0, 0, 0, 255, 0, 0]))
        try validPipe.fileHandleForWriting.write(contentsOf: validData)
        try validPipe.fileHandleForWriting.close()
        let image = try XCTUnwrap(FrameCodec.frame(validPipe.fileHandleForReading))
        XCTAssertEqual(image.width, 2)
        XCTAssertEqual(image.height, 1)

        let shortPipe = Pipe()
        var shortData = TestSupport.littleEndianHeader(width: 2, height: 1)
        shortData.append(Data([0, 0, 0, 0]))
        try shortPipe.fileHandleForWriting.write(contentsOf: shortData)
        try shortPipe.fileHandleForWriting.close()
        XCTAssertNil(FrameCodec.frame(shortPipe.fileHandleForReading))
    }

    func testPointMappingHandlesLetterboxEdgesAndClamp() throws {
        let geometry = DisplayGeometry(surface: CGSize(width: 100, height: 100),
                                       guest: CGSize(width: 200, height: 100))
        XCTAssertNil(geometry.map(CGPoint(x: 50, y: 24.9)))
        XCTAssertEqual(try XCTUnwrap(geometry.map(CGPoint(x: 0, y: 25))).x, 0)
        let center = try XCTUnwrap(geometry.map(CGPoint(x: 50, y: 50)))
        XCTAssertEqual(center.x, 100)
        XCTAssertEqual(center.y, 50)
        XCTAssertNil(geometry.map(CGPoint(x: 100, y: 50)))

        let clampedTop = try XCTUnwrap(geometry.map(CGPoint(x: 50, y: 0), clamp: true))
        XCTAssertEqual(clampedTop.x, 100)
        XCTAssertEqual(clampedTop.y, 0)
        let clampedBottomRight = try XCTUnwrap(
            geometry.map(CGPoint(x: 500, y: 500), clamp: true))
        XCTAssertEqual(clampedBottomRight.x, 199)
        XCTAssertEqual(clampedBottomRight.y, 99)
    }

    func testScaledCaptureStillMapsTouchesToFullGuestCoordinates() throws {
        let geometry = DisplayGeometry(surface: CGSize(width: 1600, height: 900),
                                       guest: CGSize(width: 2560, height: 1440))
        let center = try XCTUnwrap(geometry.map(CGPoint(x: 800, y: 450)))
        XCTAssertEqual(center.x, 1280)
        XCTAssertEqual(center.y, 720)
        let bottomRight = try XCTUnwrap(geometry.map(CGPoint(x: 1599.9, y: 899.9)))
        XCTAssertEqual(bottomRight.x, 2559)
        XCTAssertEqual(bottomRight.y, 1439)
    }

    func testPointMappingRejectsNonPositiveGeometry() {
        XCTAssertNil(DisplayGeometry(surface: .zero, guest: CGSize(width: 1, height: 1)).map(.zero))
        XCTAssertNil(DisplayGeometry(surface: CGSize(width: 1, height: 1), guest: .zero).map(.zero))
    }

    func testFramePacketHeaderV2DecodesMMAPInlineAndRejectsCorruptData() {
        func makeHeader(magic: UInt32 = FramePacketHeader.magic, seq: UInt32 = 42,
                        width: UInt32 = 1600, height: UInt32 = 900,
                        stride: UInt32 = 6400, flags: UInt32 = FramePacketHeader.flagMMAP) -> Data {
            var data = Data()
            for v in [magic, seq, width, height, stride, flags] {
                var le = v.littleEndian
                withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
            }
            return data
        }

        let valid = makeHeader()
        let decoded = valid.withUnsafeBytes {
            FramePacketHeader.decode($0, maxWidth: 1600, maxHeight: 900)
        }
        XCTAssertEqual(decoded?.seq, 42)
        XCTAssertEqual(decoded?.width, 1600)
        XCTAssertEqual(decoded?.height, 900)
        XCTAssertEqual(decoded?.stride, 6400)
        XCTAssertEqual(decoded?.isMMAP, true)

        let rotated = makeHeader(width: 900, height: 1600, stride: 3600, flags: 3 << 1)
        let decodedRotated = rotated.withUnsafeBytes {
            FramePacketHeader.decode($0, maxWidth: 1600, maxHeight: 900)
        }
        XCTAssertEqual(decodedRotated?.width, 900)
        XCTAssertEqual(decodedRotated?.isMMAP, false)
        XCTAssertEqual(decodedRotated?.rotation, 3)

        let badMagic = makeHeader(magic: 0x12345678)
        XCTAssertNil(badMagic.withUnsafeBytes { FramePacketHeader.decode($0, maxWidth: 1600, maxHeight: 900) })
        let badStride = makeHeader(stride: 100)
        XCTAssertNil(badStride.withUnsafeBytes { FramePacketHeader.decode($0, maxWidth: 1600, maxHeight: 900) })
        let tooWide = makeHeader(width: 2560, height: 1440, stride: 2560 * 4)
        XCTAssertNil(tooWide.withUnsafeBytes { FramePacketHeader.decode($0, maxWidth: 1600, maxHeight: 900) })
    }

    func testWindowPowerPolicyThreeStageTransitions() {
        XCTAssertEqual(WindowPowerPolicy.mode(isKeyWindow: true, appActive: true, appHidden: false,
                                              miniaturized: false, visible: true, throttleInBackground: true), .active)
        XCTAssertEqual(WindowPowerPolicy.mode(isKeyWindow: false, appActive: true, appHidden: false,
                                              miniaturized: false, visible: true, throttleInBackground: true), .background)
        XCTAssertEqual(WindowPowerPolicy.mode(isKeyWindow: true, appActive: false, appHidden: false,
                                              miniaturized: false, visible: true, throttleInBackground: true), .background)
        XCTAssertEqual(WindowPowerPolicy.mode(isKeyWindow: false, appActive: false, appHidden: false,
                                              miniaturized: true, visible: true, throttleInBackground: true), .paused)
        XCTAssertEqual(WindowPowerPolicy.mode(isKeyWindow: false, appActive: false, appHidden: true,
                                              miniaturized: false, visible: true, throttleInBackground: true), .paused)
        XCTAssertEqual(WindowPowerPolicy.mode(isKeyWindow: false, appActive: false, appHidden: false,
                                              miniaturized: false, visible: false, throttleInBackground: true), .paused)
        XCTAssertEqual(WindowPowerPolicy.mode(isKeyWindow: false, appActive: false, appHidden: true,
                                              miniaturized: true, visible: false, throttleInBackground: false), .active)
    }

    func testMappedFrameBufferReadsRegularFileAndRejectsSymlinksOrUndersizedFiles() throws {
        let root = try TestSupport.temporaryDirectory(self)
        let shm = root.appendingPathComponent("frame.shm")
        let bytes = Data([11, 22, 33, 44, 55, 66, 77, 88])
        try PlayerFiles.privateWrite(bytes, to: shm)

        let mapped = try XCTUnwrap(MappedFrameBuffer(path: shm.path, minSize: 8))
        XCTAssertEqual(mapped.size, 8)
        let readBack = Data(bytes: mapped.baseAddress, count: 8)
        XCTAssertEqual(readBack, bytes)

        XCTAssertNil(MappedFrameBuffer(path: shm.path, minSize: 16))

        let link = root.appendingPathComponent("link.shm")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: shm)
        XCTAssertNil(MappedFrameBuffer(path: link.path, minSize: 8))
    }

    func testCustomDirectionsAndSimultaneousSkills() throws {
        var config = KeymapConfig.defaultConfig
        config.enabled = true
        for (direction, code) in [(StickDirection.up, UInt16(126)), (.down, 125), (.left, 123), (.right, 124)] {
            try config.rebind(.direction(direction), to: code)
        }
        let skill = KeymapTarget.button(config.buttons[0].id)
        XCTAssertThrowsError(try config.rebind(skill, to: 126))
        XCTAssertThrowsError(try config.rebind(.direction(.up), to: 49))
        XCTAssertThrowsError(try config.rebind(.direction(.up), to: 124))
        XCTAssertThrowsError(try config.rebind(skill, to: 53))
        XCTAssertThrowsError(try config.rebind(skill, to: UInt16.max))
        XCTAssertEqual(config.buttons[0].keyCode, 49)
        XCTAssertEqual(config.joystick?.upKey, 126)
        try config.rebind(skill, to: 15)
        XCTAssertEqual(config.buttons[0].label, "R")
        let added = try config.addButton()
        XCTAssertEqual(config.buttons.last?.id, added)
        XCTAssertNotEqual(config.buttons.last?.keyCode, 15)
        try config.validate()

        let engine = KeymapTouchEngine(config: config)
        let guest = CGSize(width: 1000, height: 500)
        func down(_ code: UInt16) -> [TouchCommand]? {
            engine.handleKeyDown(code, isRepeat: false, guestSize: guest)
        }
        XCTAssertNil(down(13))
        XCTAssertEqual(down(126)?.last, TouchCommand(id: 1, x: 160, y: 320, down: true))
        XCTAssertEqual(down(126), [])
        XCTAssertEqual(engine.handleKeyDown(126, isRepeat: true, guestSize: guest), [])
        XCTAssertEqual(down(125), [TouchCommand(id: 1, x: 160, y: 320, down: false)])
        XCTAssertEqual(engine.handleKeyUp(125, guestSize: guest)?.count, 2)
        XCTAssertEqual(down(124), [TouchCommand(id: 1, x: 195, y: 335, down: true)])
        XCTAssertEqual(down(15)?.first?.id, 2)
        XCTAssertEqual(down(38)?.first?.id, 3)
        XCTAssertEqual(engine.releaseAll().map(\.id), [1, 2, 3])
        XCTAssertNil(engine.handleKeyUp(126, guestSize: guest))
        XCTAssertTrue(engine.releaseAll().isEmpty)
    }

    func testKeymapDraftFailureRetryAndV1Reload() throws {
        let root = try TestSupport.temporaryDirectory(self)
        let files = PlayerFiles(root: root)
        let legacy = """
        {"version":1,"enabled":false,"showHints":false,
         "joystick":{"centerX":0.2,"centerY":0.8,"radius":0.12,"upKey":13,"downKey":1,"leftKey":0,"rightKey":2},
         "buttons":[{"id":"0AC28977-C903-4FC1-9331-5023B32F153E","keyCode":38,"label":"J","x":0.9,"y":0.8}]}
        """
        try Data(legacy.utf8).write(to: files.keymapURL)
        let old = files.loadKeymap()
        XCTAssertEqual(old.buttons.count, 1)
        XCTAssertEqual(old.joystick?.radius, 0.12)
        var editor = KeymapEditor(old)
        editor.begin()
        editor.selection = .direction(.up)
        editor.reset()
        XCTAssertNil(editor.selection)
        XCTAssertEqual(editor.draft?.buttons, KeymapConfig.defaultButtons)
        XCTAssertEqual(editor.saved, old)
        editor.cancel()
        XCTAssertNil(editor.draft)
        XCTAssertEqual(files.loadKeymap(), old)
        editor.begin()
        try editor.draft?.rebind(.direction(.up), to: 126)
        editor.draft?.joystick?.radius = 0.18
        try editor.setJoystickEnabled(false)
        XCTAssertNil(editor.draft?.joystick)
        try editor.setJoystickEnabled(true)
        XCTAssertEqual(editor.draft?.joystick?.upKey, 126)
        XCTAssertEqual(editor.draft?.joystick?.radius, 0.18)
        XCTAssertThrowsError(try editor.toggle(\.enabled, in: files))
        XCTAssertThrowsError(try editor.toggle(\.showHints, in: files))
        let draft = try XCTUnwrap(editor.draft)
        let backup = root.appendingPathComponent("old.json")
        try FileManager.default.moveItem(at: files.keymapURL, to: backup)
        try FileManager.default.createSymbolicLink(at: files.keymapURL, withDestinationURL: backup)
        XCTAssertThrowsError(try editor.commit(to: files))
        XCTAssertEqual(editor.saved, old)
        XCTAssertEqual(editor.draft, draft)
        XCTAssertEqual(try Data(contentsOf: backup), Data(legacy.utf8))
        try FileManager.default.removeItem(at: files.keymapURL)
        try FileManager.default.moveItem(at: backup, to: files.keymapURL)
        try editor.commit(to: files)
        XCTAssertNil(editor.draft)
        XCTAssertTrue(editor.saved.enabled)
        XCTAssertEqual(KeymapEditor(files.loadKeymap()).saved, draft)
        let permissions = try FileManager.default.attributesOfItem(atPath: files.keymapURL.path)
        XCTAssertEqual(permissions[.posixPermissions] as? Int, 0o600)
        editor.begin()
        editor.draft?.buttons[0].x = 1.1
        XCTAssertThrowsError(try editor.commit(to: files))
        XCTAssertEqual(files.loadKeymap(), draft)
        editor.cancel()
        try editor.toggle(\.showHints, in: files)
        XCTAssertTrue(files.loadKeymap().showHints)
        try editor.toggle(\.showHints, in: files)
        XCTAssertEqual(files.loadKeymap(), draft)
        try editor.toggle(\.enabled, in: files)
        XCTAssertFalse(files.loadKeymap().enabled)
        XCTAssertEqual(files.loadKeymap().joystick?.upKey, 126)
    }

    func testKeymapContentRectAndPanelRotation() throws {
        let wide = DisplayGeometry(surface: CGSize(width: 1000, height: 600),
                                   guest: CGSize(width: 1920, height: 1080))
        XCTAssertNil(wide.normalized(CGPoint(x: 500, y: 5)))
        let position = try XCTUnwrap(wide.normalized(CGPoint(x: 250, y: 300)))
        XCTAssertTrue(abs(position.x - 0.25) < 1e-9 && abs(position.y - 0.5) < 1e-9)
        let tall = DisplayGeometry(surface: CGSize(width: 900, height: 800),
                                   guest: CGSize(width: 1440, height: 2560))
        XCTAssertNil(tall.normalized(CGPoint(x: 50, y: 300)))
        XCTAssertEqual(tall.normalized(CGPoint(x: 337.5, y: 400)), CGPoint(x: 0.25, y: 0.5))
        XCTAssertEqual(tall.normalized(CGPoint(x: 226, y: 2), inset: 24), CGPoint(x: 24.0/450, y: 24.0/800))
        let screen = ScreenSpec(2560, 1440, 360)
        for (index, expected) in [[100, 200], [2359, 100], [2459, 1239], [200, 1339]].enumerated() {
            let p = DisplayGeometry.panelPoint(x: 100, y: 200, screen: screen, rotation: UInt32(index))
            XCTAssertEqual([p.x, p.y], expected)
            let command: [String: Any] = ["type": "touch", "touches": [
                ["id": 0, "x": 100, "y": 200, "down": true],
                ["id": 1, "x": 150, "y": 200, "down": false]
            ]]
            let rotated = DisplayGeometry.panelInput(command, screen: screen, rotation: UInt32(index))
            let touches = try XCTUnwrap(rotated["touches"] as? [[String: Any]])
            XCTAssertEqual(touches.compactMap { $0["id"] as? Int }, [0, 1])
            XCTAssertEqual(touches.compactMap { $0["down"] as? Bool }, [true, false])
            XCTAssertEqual(touches[0]["x"] as? Int, expected[0])
            XCTAssertEqual(touches[0]["y"] as? Int, expected[1])
            let second = DisplayGeometry.panelPoint(x: 150, y: 200, screen: screen, rotation: UInt32(index))
            XCTAssertEqual(touches[1]["x"] as? Int, second.x)
            XCTAssertEqual(touches[1]["y"] as? Int, second.y)
        }
    }

    func testPinchContactsAndJoystickOwnership() throws {
        let size = CGSize(width: 1600, height: 900)
        var gesture = try XCTUnwrap(PinchGesture(source: .trackpad, anchor: (800, 450), guest: size))
        let initial = gesture.contacts(down: true)
        XCTAssertEqual(initial.map(\.id), [0, 1])
        XCTAssertEqual(initial.map(\.x), [692, 908])
        XCTAssertEqual(gesture.magnify(by: 0.5).map(\.x), [638, 962])
        XCTAssertEqual(gesture.magnify(by: -1).map(\.x), [746, 854])
        let lifted = gesture.contacts(down: false)
        XCTAssertEqual(lifted.map(\.x), [746, 854])
        XCTAssertTrue(lifted.allSatisfy { !$0.down })
        var drag = try XCTUnwrap(PinchGesture(source: .optionDrag(origin: .zero),
                                             anchor: (0, 0), guest: CGSize(width: 900, height: 1600)))
        XCTAssertEqual(drag.drag(to: CGPoint(x: 999, y: 0)).map(\.x), [0, 432])
        XCTAssertEqual(drag.drag(to: CGPoint(x: 0, y: -999)).map(\.x), [215, 217])
        XCTAssertNil(PinchGesture(source: .trackpad, anchor: (0, 0), guest: .zero))

        let engine = KeymapTouchEngine(config: KeymapConfig(enabled: true))
        _ = engine.handleKeyDown(13, isRepeat: false, guestSize: size)
        let pause = engine.setPinching(true, guestSize: size)
        XCTAssertEqual(pause.map(\.id), [1])
        XCTAssertFalse(pause[0].down)
        XCTAssertEqual(engine.handleKeyUp(13, guestSize: size), [])
        XCTAssertEqual(engine.handleKeyDown(2, isRepeat: false, guestSize: size), [])
        XCTAssertEqual(engine.handleKeyDown(49, isRepeat: false, guestSize: size)?.first?.id, 2)
        let resume = engine.setPinching(false, guestSize: size)
        XCTAssertEqual(resume.map(\.id), [1, 1])
        XCTAssertTrue(resume[1].x > resume[0].x)
        _ = engine.setPinching(true, guestSize: size)
        XCTAssertEqual(engine.releaseAll().map(\.id), [2])
        XCTAssertTrue(engine.setPinching(false, guestSize: size).isEmpty)
    }

    func testGamepadSubscriptionSurvivesAnotherWindowClosing() throws {
        let controller = GCController.withExtendedGamepad()
        let pad = try XCTUnwrap(controller.extendedGamepad)
        let monitor = GamepadMonitor(controllers: { [controller] })
        let first = KeymapTouchEngine(config: KeymapConfig(enabled: true))
        let second = KeymapTouchEngine(config: KeymapConfig(enabled: true))
        var firstEvents = [TouchCommand](), secondEvents = [TouchCommand]()
        let size = CGSize(width: 1600, height: 900)
        var firstFocused = true
        let a = monitor.observe { state in
            firstEvents += first.updateGamepad(state, focused: firstFocused, guestSize: size)
        }
        let b = monitor.observe { state in
            secondEvents += second.updateGamepad(state, focused: !firstFocused, guestSize: size)
        }
        defer { b.cancel() }
        func press(_ value: Float) {
            pad.buttonA.setValue(value)
            pad.valueChangedHandler?(pad, pad.buttonA)
        }
        press(1)
        XCTAssertEqual(firstEvents.map(\.down), [true])
        XCTAssertTrue(secondEvents.isEmpty)
        firstEvents += first.releaseAll()
        firstFocused = false
        a.cancel()
        press(1)
        XCTAssertTrue(secondEvents.isEmpty, "A held button must stay suppressed across a focus change")
        press(0)
        press(1)
        press(0)
        XCTAssertEqual(firstEvents.map(\.down), [true, false])
        XCTAssertEqual(secondEvents.map(\.down), [true, false])
    }

    func testGamepadMappingFocusAndSharedKeys() throws {
        let size = CGSize(width: 1600, height: 900)
        let controller = GCController.withExtendedGamepad()
        let pad = try XCTUnwrap(controller.extendedGamepad)
        var config = KeymapConfig(enabled: true)
        try config.rebind(.direction(.up), to: 126)
        try config.rebind(.button(config.buttons[0].id), to: 3)
        pad.leftThumbstick.setValueForXAxis(0.15, yAxis: 0.1)
        XCTAssertTrue(GamepadState.read(pad).mappedKeys(in: config).isEmpty)
        pad.leftThumbstick.setValueForXAxis(0.9, yAxis: -0.9)
        XCTAssertEqual(GamepadState.read(pad).mappedKeys(in: config), Set([2, 1]))
        pad.dpad.setValueForXAxis(0, yAxis: 1)
        pad.buttonA.setValue(1)
        let upAndSkill = GamepadState.read(pad)
        XCTAssertEqual(upAndSkill.mappedKeys(in: config), Set([126, 3]))
        XCTAssertTrue(upAndSkill.mappedKeys(in: .defaultConfig).isEmpty)

        let engine = KeymapTouchEngine(config: config)
        func update(_ state: GamepadState, focused: Bool = true) -> [TouchCommand] {
            engine.updateGamepad(state, focused: focused, guestSize: size)
        }
        XCTAssertEqual(update(upAndSkill).map(\.id).sorted(), [1, 1, 2])
        XCTAssertTrue(update(upAndSkill).isEmpty)
        XCTAssertEqual(engine.handleKeyDown(3, isRepeat: false, guestSize: size), [])
        XCTAssertEqual(update(GamepadState()).map(\.id), [1])
        XCTAssertEqual(engine.handleKeyUp(3, guestSize: size)?.first?.down, false)
        _ = update(upAndSkill)
        XCTAssertEqual(engine.releaseAll().map(\.id), [1, 2])
        XCTAssertTrue(update(upAndSkill, focused: false).isEmpty)
        XCTAssertTrue(update(upAndSkill).isEmpty)
        XCTAssertTrue(update(GamepadState()).isEmpty)
        XCTAssertEqual(update(upAndSkill).count, 3)
        XCTAssertTrue(update(GamepadState()).allSatisfy { !$0.down })
        XCTAssertTrue(engine.releaseAll().isEmpty)
    }

    func testPhysicalKeyMapAndKeymapTouchEngineMultiTouchLifecycle() throws {
        XCTAssertEqual(PhysicalKeyMap.entry(for: 13)?.w3cKey, "w")
        XCTAssertEqual(PhysicalKeyMap.entry(for: 49)?.w3cKey, " ")
        XCTAssertEqual(PhysicalKeyMap.entry(for: 36)?.w3cKey, "Enter")
        XCTAssertEqual(PhysicalKeyMap.entry(for: 126)?.w3cKey, "ArrowUp")

        var config = KeymapConfig.defaultConfig
        config.enabled = false
        let engine = KeymapTouchEngine(config: config)
        let guest = CGSize(width: 2560, height: 1440)
        XCTAssertNil(engine.handleKeyDown(13, isRepeat: false, guestSize: guest))

        engine.config.enabled = true
        let wDown = try XCTUnwrap(engine.handleKeyDown(13, isRepeat: false, guestSize: guest))
        XCTAssertEqual(wDown.count, 2)
        XCTAssertEqual(wDown[0].id, 1)
        XCTAssertTrue(wDown[0].down)
        XCTAssertTrue(wDown[1].y < wDown[0].y)

        let dDown = try XCTUnwrap(engine.handleKeyDown(2, isRepeat: false, guestSize: guest))
        XCTAssertEqual(dDown.count, 1)
        XCTAssertEqual(dDown[0].id, 1)
        XCTAssertTrue(dDown[0].x > wDown[0].x)
        XCTAssertTrue(dDown[0].y < wDown[0].y)

        let spaceDown = try XCTUnwrap(engine.handleKeyDown(49, isRepeat: false, guestSize: guest))
        XCTAssertEqual(spaceDown.count, 1)
        XCTAssertEqual(spaceDown[0].id, 2)
        XCTAssertTrue(spaceDown[0].down)

        XCTAssertEqual(engine.handleKeyDown(49, isRepeat: true, guestSize: guest), [])

        let lifted = engine.releaseAll()
        XCTAssertEqual(lifted.map(\.id), [1, 2])
        XCTAssertTrue(lifted.allSatisfy { !$0.down })
        XCTAssertTrue(engine.releaseAll().isEmpty)

        let root = try TestSupport.temporaryDirectory(self)
        let files = PlayerFiles(root: root)
        var saved = KeymapConfig.defaultConfig
        saved.enabled = true
        try files.saveKeymap(saved)
        XCTAssertEqual(files.loadKeymap(), saved)
    }

    #if !NYX_CORE_FALLBACK
    func testEffectiveDrawableSizeCapsStandardModeAndPreservesEnhancedRetina() {
        let retinaTablet = AndroidDisplay.effectiveDrawableSize(
            bounds: CGSize(width: 1280, height: 720),
            backingScale: 2,
            enhancedGraphics: false
        )
        XCTAssertEqual(retinaTablet, CGSize(width: 1600, height: 900))

        let retinaPhone = AndroidDisplay.effectiveDrawableSize(
            bounds: CGSize(width: 540, height: 960),
            backingScale: 2,
            enhancedGraphics: false
        )
        XCTAssertEqual(retinaPhone, CGSize(width: 900, height: 1600))

        let letterboxed = AndroidDisplay.effectiveDrawableSize(
            bounds: CGSize(width: 1000, height: 800),
            backingScale: 2,
            enhancedGraphics: false
        )
        XCTAssertEqual(letterboxed, CGSize(width: 1600, height: 1280))

        let smallWindow = AndroidDisplay.effectiveDrawableSize(
            bounds: CGSize(width: 700, height: 400),
            backingScale: 2,
            enhancedGraphics: false
        )
        XCTAssertEqual(smallWindow, CGSize(width: 1400, height: 800))

        let zeroWindow = AndroidDisplay.effectiveDrawableSize(
            bounds: .zero,
            backingScale: 2,
            enhancedGraphics: false
        )
        XCTAssertEqual(zeroWindow, CGSize(width: 1, height: 1))

        let enhanced = AndroidDisplay.effectiveDrawableSize(
            bounds: CGSize(width: 1280, height: 720),
            backingScale: 2,
            enhancedGraphics: true
        )
        XCTAssertEqual(enhanced, CGSize(width: 2560, height: 1440))
    }

    func testHeadlessPlayerControllerForwardsDeviceChangesWithoutManagerWindow() throws {
        let root = try TestSupport.temporaryDirectory(self)
        let files = PlayerFiles(root: root.appendingPathComponent("Nyx Player", isDirectory: true))
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let player = PlayerController(files: files, pasteboard: pasteboard)
        XCTAssertNil(player.managerWindow)
        var broadcasts = 0
        let cancellable = player.objectWillChange.sink { _ in broadcasts += 1 }
        defer { cancellable.cancel() }
        player.primary.status = "啟動中"
        XCTAssertEqual(broadcasts, 1)
        player.hideManagerIfIdle()
        XCTAssertNil(player.managerWindow)
    }
    #endif
}

import AppKit
import Carbon.HIToolbox

@main struct InputChecks {
    @MainActor static func main() async throws {
        _ = NSApplication.shared
        var calls = [0, 0]
        guard let first = HotKeyManager(keyCode: 79, modifiers: UInt32(controlKey | optionKey | shiftKey), id: 101, callback: { calls[0] += 1 }),
              let second = HotKeyManager(keyCode: 80, modifiers: UInt32(controlKey | optionKey | shiftKey), id: 102, callback: { calls[1] += 1 }) else { fatalError("check shortcuts unavailable") }
        for id in [UInt32(101), 102] {
            var event: EventRef?
            precondition(CreateEvent(nil, OSType(kEventClassKeyboard), UInt32(kEventHotKeyPressed), GetCurrentEventTime(), EventAttributes(kEventAttributeUserEvent), &event) == noErr)
            var key = EventHotKeyID(signature: 0x53535949, id: id)
            precondition(SetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), MemoryLayout<EventHotKeyID>.size, &key) == noErr)
            precondition(SendEventToEventTarget(event, GetApplicationEventTarget()) == noErr)
            ReleaseEvent(event)
        }
        withExtendedLifetime([first, second]) { precondition(calls == [1, 1], "hotkey IDs dispatched to wrong action") }
        let image = NSImage(size: NSSize(width: 900, height: 120))
        image.lockFocus()
        NSColor.white.setFill(); NSRect(x: 0, y: 0, width: 900, height: 120).fill()
        ("Correlation does not imply causation." as NSString).draw(at: NSPoint(x: 24, y: 45), withAttributes: [.font: NSFont.systemFont(ofSize: 32), .foregroundColor: NSColor.black])
        image.unlockFocus()
        let text = try await ScreenOCR.recognizeText(in: image.cgImage(forProposedRect: nil, context: nil, hints: nil)!)
        precondition(text.contains("Correlation") && text.contains("causation"), "OCR did not retain the source")

        // 两行不同位置英文的坐标识别回归用例（左上 "View Diff" vs 右下 "Open Settings"）
        let positioned = NSImage(size: NSSize(width: 900, height: 320))
        positioned.lockFocus()
        NSColor(calibratedWhite: 0.14, alpha: 1).setFill()
        NSRect(x: 0, y: 0, width: 900, height: 320).fill()
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 32, weight: .medium),
            .foregroundColor: NSColor.white
        ]
        ("View Diff" as NSString).draw(at: NSPoint(x: 40, y: 240), withAttributes: attrs)
        ("Open Settings" as NSString).draw(at: NSPoint(x: 520, y: 40), withAttributes: attrs)
        positioned.unlockFocus()

        let blocks = try await ScreenOCR.recognizeTextBlocks(
            in: positioned.cgImage(forProposedRect: nil, context: nil, hints: nil)!,
            level: .fast
        )
        guard let topBlock = blocks.first(where: { $0.text.contains("View Diff") }),
              let bottomBlock = blocks.first(where: { $0.text.contains("Open Settings") }) else {
            fatalError("OCR blocks did not preserve both positioned lines: \(blocks.map(\.text))")
        }
        // Vision 归一化坐标系原点在左下角：上方文字 minY 更大，右侧文字 minX 更大
        precondition(topBlock.boundingBox.minY > bottomBlock.boundingBox.maxY, "top line should be above bottom line")
        precondition(bottomBlock.boundingBox.minX > topBlock.boundingBox.maxX, "bottom line should be to the right of top line")

        // 屏幕坐标换算、固定译法匹配、迟到代次丢弃与应用休眠名单回归断言
        let captureRect = CGRect(x: 100, y: 200, width: 400, height: 240)
        let mapped = LiveGeometry.screenRect(fromNormalized: CGRect(x: 0.25, y: 0.5, width: 0.5, height: 0.25), inCaptureRect: captureRect)
        precondition(mapped == CGRect(x: 200, y: 320, width: 200, height: 60), "screenRect conversion mismatch: \(mapped)")
        let scRect = LiveGeometry.scSourceRect(forAppKitRect: CGRect(x: 100, y: 200, width: 400, height: 240), onScreen: CGRect(x: 0, y: 0, width: 1440, height: 900))
        precondition(scRect == CGRect(x: 100, y: 460, width: 400, height: 240), "scSourceRect conversion mismatch: \(scRect)")

        precondition(LivePhraseBook.lookup("View Diff") == "查看改动", "fixed phrase lookup failed")
        precondition(LivePhraseBook.lookup("View Diff (⌘D)") == "查看改动", "shortcut suffix strip failed")
        precondition(LivePhraseBook.lookup("Allow Once") == "仅允许一次", "allow once lookup failed")
        precondition(LivePhraseBook.lookup("Always Allow") == "始终允许", "always allow lookup failed")

        let overlay = LiveOverlayController()
        overlay.clear(generation: 5)
        precondition(!overlay.shouldAccept(generation: 4), "stale frame generation must be rejected")
        precondition(overlay.shouldAccept(generation: 5), "current generation should be accepted")
        precondition(overlay.shouldAccept(generation: 6), "newer generation should be accepted")

        precondition(LiveAppAllowlist.isDefaultAllowed(bundleID: "com.google.antigravity", appName: "Antigravity"), "Antigravity should be enabled by default")
        precondition(LiveAppAllowlist.isDefaultAllowed(bundleID: "com.apple.Safari", appName: "Safari"), "Safari should be enabled by default")
        precondition(!LiveAppAllowlist.isDefaultAllowed(bundleID: "com.tencent.xinWeChat", appName: "WeChat"), "WeChat should sleep by default")

        print("PASS: two native hotkey IDs route separately; screenshot OCR retains English source, positioned blocks, live geometry, phrase lookup, generation guard and allowlist")
    }
}

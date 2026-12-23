import AppKit
import CoreGraphics
import Foundation
import ScreenCaptureKit
import Vision

enum RegionParagraphBuilder {
    /// 将区域内 OCR 识别块按视觉从上到下排序，并根据明显行距自动保留段落空行（如 HUT / CONTINUITY / LOOK / AUDIO）
    static func assembleParagraphs(from blocks: [RecognizedTextBlock]) -> String {
        guard !blocks.isEmpty else { return "" }
        // Vision 归一化坐标系原点在左下角：maxY 越大越靠上
        let sorted = blocks.sorted {
            if abs($0.boundingBox.maxY - $1.boundingBox.maxY) > 0.008 {
                return $0.boundingBox.maxY > $1.boundingBox.maxY
            }
            return $0.boundingBox.minX < $1.boundingBox.minX
        }

        // 估算典型单行高度
        let heights = sorted.map(\.boundingBox.height).sorted()
        let medianHeight = max(heights[heights.count / 2], 0.01)

        var paragraphs: [String] = []
        var currentLines: [String] = []
        var prevMinY = sorted[0].boundingBox.minY

        for (idx, block) in sorted.enumerated() {
            let text = block.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            if idx == 0 {
                currentLines.append(text)
                prevMinY = block.boundingBox.minY
                continue
            }
            let gap = prevMinY - block.boundingBox.maxY
            // 行距超过 0.95 倍典型行高，视为新段落
            if gap > medianHeight * 0.95 {
                paragraphs.append(currentLines.joined(separator: " "))
                currentLines = [text]
            } else {
                currentLines.append(text)
            }
            prevMinY = min(prevMinY, block.boundingBox.minY)
        }
        if !currentLines.isEmpty {
            paragraphs.append(currentLines.joined(separator: " "))
        }
        return paragraphs.joined(separator: "\n\n")
    }

    /// 采样整块区域的背景色、前景色与推荐字号
    static func estimateRegionStyle(image: CGImage, blocks: [RecognizedTextBlock], regionRect: CGRect) -> (bg: RGBAColor, fg: RGBAColor, fontSize: CGFloat) {
        let style = LiveGeometry.sampleStyle(in: image, normalizedBox: CGRect(x: 0.05, y: 0.05, width: 0.90, height: 0.90))
        var fontSize: CGFloat = 14.5
        if !blocks.isEmpty {
            let ptHeights = blocks.map { $0.boundingBox.height * regionRect.height }.sorted()
            let medPt = ptHeights[ptHeights.count / 2]
            fontSize = min(max(medPt * 0.96, 13.0), 20.0)
        }
        return (style.bg, style.fg, fontSize)
    }
}

private final class RegionSelectionView: NSView {
    var onComplete: ((CGRect?) -> Void)?
    private var startPoint: CGPoint?
    private var currentPoint: CGPoint?

    override var acceptsFirstResponder: Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
    }

    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        startPoint = pt
        currentPoint = pt
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        currentPoint = convert(event.locationInWindow, from: nil)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard let start = startPoint, let window else {
            onComplete?(nil)
            return
        }
        let end = convert(event.locationInWindow, from: nil)
        let localRect = CGRect(
            x: min(start.x, end.x),
            y: min(start.y, end.y),
            width: abs(end.x - start.x),
            height: abs(end.y - start.y)
        )
        startPoint = nil
        currentPoint = nil
        guard localRect.width >= 24, localRect.height >= 16 else {
            onComplete?(nil)
            return
        }
        let screenRect = window.convertToScreen(localRect)
        onComplete?(screenRect)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // Esc
            onComplete?(nil)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.16).setFill()
        bounds.fill()

        // 顶部柔和提示条
        let hint = "拖动框选要原位翻译的区域 · 松手即译 · Esc 取消" as NSString
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13, weight: .medium),
            .foregroundColor: NSColor.white
        ]
        let hintSize = hint.size(withAttributes: attrs)
        let pillRect = NSRect(
            x: (bounds.width - hintSize.width - 28) * 0.5,
            y: bounds.height - 64,
            width: hintSize.width + 28,
            height: 30
        )
        let pill = NSBezierPath(roundedRect: pillRect, xRadius: 15, yRadius: 15)
        NSColor.black.withAlphaComponent(0.72).setFill()
        pill.fill()
        hint.draw(at: NSPoint(x: pillRect.minX + 14, y: pillRect.minY + 6), withAttributes: attrs)

        guard let start = startPoint, let end = currentPoint else { return }
        let selection = NSRect(
            x: min(start.x, end.x),
            y: min(start.y, end.y),
            width: abs(end.x - start.x),
            height: abs(end.y - start.y)
        )
        // 选区内部保持清澈透明，方便看清要翻译的段落
        NSGraphicsContext.current?.cgContext.setBlendMode(.clear)
        selection.fill()
        NSGraphicsContext.current?.cgContext.setBlendMode(.normal)

        NSColor.systemBlue.withAlphaComponent(0.10).setFill()
        selection.fill()
        NSColor.systemBlue.withAlphaComponent(0.90).setStroke()
        let border = NSBezierPath(roundedRect: selection, xRadius: 4, yRadius: 4)
        border.lineWidth = 1.5
        border.stroke()
    }
}

@MainActor final class RegionSelectionController {
    private var windows: [NSWindow] = []
    private var continuation: CheckedContinuation<CGRect?, Never>?
    private var escMonitor: Any?

    func selectRegion() async -> CGRect? {
        cleanup()
        return await withCheckedContinuation { cont in
            self.continuation = cont
            for screen in NSScreen.screens {
                let win = NSPanel(
                    contentRect: screen.frame,
                    styleMask: [.borderless, .nonactivatingPanel],
                    backing: .buffered,
                    defer: false
                )
                win.level = .screenSaver
                win.isOpaque = false
                win.backgroundColor = .clear
                win.hasShadow = false
                win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
                let view = RegionSelectionView(frame: NSRect(origin: .zero, size: screen.frame.size))
                view.onComplete = { [weak self] rect in
                    self?.finish(with: rect)
                }
                win.contentView = view
                win.makeKeyAndOrderFront(nil)
                win.invalidateCursorRects(for: view)
                windows.append(win)
            }
            NSApp.activate(ignoringOtherApps: true)
            NSCursor.crosshair.push()
            escMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                if event.keyCode == 53 {
                    self?.finish(with: nil)
                    return nil
                }
                return event
            }
        }
    }

    private func finish(with rect: CGRect?) {
        let cont = continuation
        continuation = nil
        cleanup()
        cont?.resume(returning: rect)
    }

    private func cleanup() {
        if let escMonitor { NSEvent.removeMonitor(escMonitor) }
        escMonitor = nil
        for win in windows { win.orderOut(nil) }
        windows.removeAll()
        NSCursor.pop()
    }
}

/// 手动区域原位覆盖控制器：在框选原位置用同底色、同字色展示译文，支持按住 Option 看原文、Esc/× 关闭、切应用自动隐显
@MainActor final class RegionOverlayController {
    private var panel: NSPanel?
    private var scrollView: NSScrollView?
    private var textView: NSTextView?
    private var copyButton: NSButton?
    private var ownerBundleID: String?
    private var currentTranslation: String = ""
    private var activeTask: Task<Void, Never>?
    private var eventMonitors: [Any] = []
    private var accumulatedPageScroll: CGFloat = 0
    private(set) var isPeekingOriginal = false
    private var hiddenByAppSwitch = false
    private let selector = RegionSelectionController()

    var isVisible: Bool { panel?.isVisible == true }

    func startInteractiveRegionTranslation(sourceApp: NSRunningApplication?, onPermissionNeeded: @escaping () -> Void) {
        guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
            onPermissionNeeded()
            return
        }

        // 先收起旧的区域覆盖层，避免遮挡新框选
        dismiss()

        let targetApp = sourceApp ?? NSWorkspace.shared.frontmostApplication
        let targetBundleID = targetApp?.bundleIdentifier

        activeTask = Task { [weak self] in
            guard let self else { return }
            guard let screenRect = await self.selector.selectRegion() else { return }
            guard !Task.isCancelled else { return }

            // 稍等 40ms 确保选框完全从画面消失后再截屏
            try? await Task.sleep(nanoseconds: 40_000_000)
            guard !Task.isCancelled else { return }

            do {
                let image = try await self.captureRegion(screenRect)
                guard !Task.isCancelled else { return }

                let blocks = try await ScreenOCR.recognizeTextBlocks(
                    in: image,
                    level: .accurate,
                    languages: ["zh-Hans", "en-US"],
                    minimumConfidence: 0.45
                )
                guard !Task.isCancelled else { return }

                let sourceText = RegionParagraphBuilder.assembleParagraphs(from: blocks)
                guard !sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    return
                }

                let style = RegionParagraphBuilder.estimateRegionStyle(image: image, blocks: blocks, regionRect: screenRect)
                self.ownerBundleID = targetBundleID
                self.hiddenByAppSwitch = false
                self.isPeekingOriginal = false

                // 先在原位用同底色盖上“正在翻译…”柔和提示
                self.presentOverlay(
                    rect: screenRect,
                    text: "正在使用 \(AppSettings.shared.isDoubaoReady ? "豆包极速" : "AI") 翻译该区域…",
                    bg: style.bg,
                    fg: style.fg,
                    fontSize: style.fontSize,
                    isLoading: true
                )

                // 调用统一翻译引擎（豆包 API 直连 / CodeBuddy 备用 / 本机兜底）
                let result = try await Translator.shared.process(
                    sourceText,
                    mode: .translation,
                    modelId: AppSettings.shared.activeModelId
                )
                guard !Task.isCancelled else { return }

                self.currentTranslation = result.body
                self.presentOverlay(
                    rect: screenRect,
                    text: result.body,
                    bg: style.bg,
                    fg: style.fg,
                    fontSize: style.fontSize,
                    isLoading: false
                )
            } catch is CancellationError {
                self.dismiss()
            } catch {
                self.presentOverlay(
                    rect: screenRect,
                    text: "翻译未完成：\(error.localizedDescription)\n（按 Esc 或点右上角 × 关闭）",
                    bg: .darkTooltip,
                    fg: .white,
                    fontSize: 14,
                    isLoading: false
                )
            }
        }
    }

    func handleFrontmostAppChanged(to app: NSRunningApplication?) {
        guard let panel, let owner = ownerBundleID else { return }
        let current = app?.bundleIdentifier
        // 如果切去别的软件，暂时隐藏区域贴片；切回原浏览器/软件时自动恢复
        if current == owner || app?.processIdentifier == ProcessInfo.processInfo.processIdentifier {
            hiddenByAppSwitch = false
            if !isPeekingOriginal {
                panel.orderFrontRegardless()
            }
        } else {
            hiddenByAppSwitch = true
            panel.orderOut(nil)
        }
    }

    func setPeekingOriginal(_ peeking: Bool) {
        guard isPeekingOriginal != peeking else { return }
        isPeekingOriginal = peeking
        guard let panel, !hiddenByAppSwitch else { return }
        if peeking {
            panel.orderOut(nil)
        } else {
            panel.orderFrontRegardless()
        }
    }

    func dismiss() {
        activeTask?.cancel()
        activeTask = nil
        removeMonitors()
        panel?.orderOut(nil)
        panel = nil
        scrollView = nil
        textView = nil
        copyButton = nil
        ownerBundleID = nil
        currentTranslation = ""
        accumulatedPageScroll = 0
        isPeekingOriginal = false
        hiddenByAppSwitch = false
    }

    private func captureRegion(_ screenRect: CGRect) async throws -> CGImage {
        guard let screen = NSScreen.screens.first(where: { $0.frame.intersects(screenRect) }) ?? NSScreen.main else {
            throw InputError.recognitionFailed
        }
        let clipped = screenRect.intersection(screen.frame)
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let displayID = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
        guard let display = content.displays.first(where: { displayID == nil || $0.displayID == displayID }) ?? content.displays.first else {
            throw InputError.recognitionFailed
        }
        let selfPID = ProcessInfo.processInfo.processIdentifier
        let excludedApps = content.applications.filter { $0.processID == selfPID }
        let filter = SCContentFilter(display: display, excludingApplications: excludedApps, exceptingWindows: [])

        let config = SCStreamConfiguration()
        config.sourceRect = LiveGeometry.scSourceRect(forAppKitRect: clipped, onScreen: screen.frame)
        let scale = screen.backingScaleFactor
        config.width = max(1, Int(clipped.width * scale))
        config.height = max(1, Int(clipped.height * scale))
        config.showsCursor = false

        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }

    private func presentOverlay(rect: CGRect, text: String, bg: RGBAColor, fg: RGBAColor, fontSize: CGFloat, isLoading: Bool) {
        let p: NSPanel
        if let existing = panel {
            p = existing
        } else {
            let created = NSPanel(
                contentRect: rect,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            created.isOpaque = false
            created.backgroundColor = .clear
            created.hasShadow = false
            created.level = .floating
            created.hidesOnDeactivate = false
            created.isFloatingPanel = true
            created.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
            panel = created
            p = created
        }

        let solidBg = RGBAColor(r: bg.r, g: bg.g, b: bg.b, a: 1.0)
        p.setFrame(rect, display: false)

        let container = NSView(frame: NSRect(origin: .zero, size: rect.size))
        container.wantsLayer = true
        container.layer?.backgroundColor = solidBg.nsColor.cgColor
        container.layer?.cornerRadius = 4

        let scroll = NSScrollView(frame: NSRect(x: 4, y: 4, width: max(20, rect.width - 8), height: max(20, rect.height - 28)))
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder

        let tv = NSTextView(frame: NSRect(origin: .zero, size: scroll.frame.size))
        tv.isEditable = false
        tv.isSelectable = true
        tv.drawsBackground = false
        tv.isRichText = false
        tv.textContainerInset = NSSize(width: 6, height: 4)
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.textContainer?.widthTracksTextView = true

        let para = NSMutableParagraphStyle()
        para.lineHeightMultiple = 1.42
        para.paragraphSpacing = fontSize * 0.65
        let textColor = isLoading ? fg.nsColor.withAlphaComponent(0.55) : fg.nsColor
        let attributed = NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: fontSize, weight: .regular),
            .foregroundColor: textColor,
            .paragraphStyle: para
        ])
        tv.textStorage?.setAttributedString(attributed)
        scroll.documentView = tv
        container.addSubview(scroll)
        scrollView = scroll
        textView = tv
        accumulatedPageScroll = 0

        // 右上角极轻操作条（复制 + 关闭），融入背景不抢眼
        let btnBg = (solidBg.luminance < 0.5 ? NSColor.white : NSColor.black).withAlphaComponent(0.08)
        let btnFg = fg.nsColor.withAlphaComponent(0.75)

        let closeBtn = NSButton(title: "×", target: self, action: #selector(closeClicked))
        closeBtn.isBordered = false
        closeBtn.wantsLayer = true
        closeBtn.layer?.backgroundColor = btnBg.cgColor
        closeBtn.layer?.cornerRadius = 6
        closeBtn.attributedTitle = NSAttributedString(string: "×", attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: btnFg])
        closeBtn.frame = NSRect(x: rect.width - 28, y: rect.height - 26, width: 22, height: 20)
        closeBtn.toolTip = "关闭原位翻译（也可按 Esc）"
        container.addSubview(closeBtn)

        if !isLoading {
            let copyBtn = NSButton(title: "复制", target: self, action: #selector(copyClicked))
            copyBtn.isBordered = false
            copyBtn.wantsLayer = true
            copyBtn.layer?.backgroundColor = btnBg.cgColor
            copyBtn.layer?.cornerRadius = 6
            copyBtn.attributedTitle = NSAttributedString(string: "复制", attributes: [.font: NSFont.systemFont(ofSize: 11, weight: .regular), .foregroundColor: btnFg])
            copyBtn.frame = NSRect(x: rect.width - 72, y: rect.height - 26, width: 40, height: 20)
            copyBtn.toolTip = "复制译文（按住 Option 可看原英文）"
            container.addSubview(copyBtn)
            copyButton = copyBtn
        }

        p.contentView = container
        installMonitors()
        if !hiddenByAppSwitch && !isPeekingOriginal {
            p.orderFrontRegardless()
        }
    }

    @objc private func closeClicked() {
        dismiss()
    }

    @objc private func copyClicked() {
        guard !currentTranslation.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(currentTranslation, forType: .string)
        if let btn = copyButton {
            let color = btn.attributedTitle.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor ?? .secondaryLabelColor
            btn.attributedTitle = NSAttributedString(string: "已复制", attributes: [.font: NSFont.systemFont(ofSize: 11, weight: .regular), .foregroundColor: color])
        }
    }

    private func installMonitors() {
        guard eventMonitors.isEmpty else { return }
        // 1. 按住 Option 键看原英文，松开立刻变回中文
        if let flagMon = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged, handler: { [weak self] event in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.setPeekingOriginal(self.isPeekKeyPressed(event.modifierFlags))
            }
        }) {
            eventMonitors.append(flagMon)
        }
        if let localFlagMon = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged, handler: { [weak self] event in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.setPeekingOriginal(self.isPeekKeyPressed(event.modifierFlags))
            }
            return event
        }) {
            eventMonitors.append(localFlagMon)
        }
        // 2. 按 Esc 随时关闭原位覆盖层
        if let keyMon = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            if event.keyCode == 53 {
                Task { @MainActor [weak self] in self?.dismiss() }
            }
        }) {
            eventMonitors.append(keyMon)
        }
        if let localKeyMon = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            if event.keyCode == 53 {
                Task { @MainActor [weak self] in self?.dismiss() }
                return nil
            }
            return event
        }) {
            eventMonitors.append(localKeyMon)
        }
        // 3. 底层页面明显滚动时自动收起区域贴片，避免留在原地遮挡新滑上来的内容
        if let scrollMon = NSEvent.addGlobalMonitorForEvents(matching: .scrollWheel, handler: { [weak self] event in
            let dy = abs(event.scrollingDeltaY) + abs(event.scrollingDeltaX)
            Task { @MainActor [weak self] in
                self?.handleScroll(delta: dy)
            }
        }) {
            eventMonitors.append(scrollMon)
        }
        if let localScrollMon = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel, handler: { [weak self] event in
            let dy = abs(event.scrollingDeltaY) + abs(event.scrollingDeltaX)
            Task { @MainActor [weak self] in
                self?.handleScroll(delta: dy)
            }
            return event
        }) {
            eventMonitors.append(localScrollMon)
        }
    }

    private func handleScroll(delta: CGFloat) {
        guard let panel, panel.isVisible, !hiddenByAppSwitch else { return }
        // 如果鼠标正在贴片内部，且译文超长需要框内滚动阅读，则保留贴片不误关
        let mouse = NSEvent.mouseLocation
        if panel.frame.contains(mouse),
           let sv = scrollView,
           let doc = sv.documentView,
           doc.frame.height > sv.contentSize.height + 6 {
            return
        }
        accumulatedPageScroll += max(delta, 4)
        if accumulatedPageScroll >= 24 {
            dismiss()
        }
    }

    private func isPeekKeyPressed(_ flags: NSEvent.ModifierFlags) -> Bool {
        let clean = flags.intersection(.deviceIndependentFlagsMask)
        switch AppSettings.shared.peekOriginalKey {
        case .option:
            return clean.contains(.option) && !clean.contains(.command) && !clean.contains(.control)
        case .control:
            return clean.contains(.control) && !clean.contains(.command) && !clean.contains(.option)
        }
    }

    private func removeMonitors() {
        for m in eventMonitors { NSEvent.removeMonitor(m) }
        eventMonitors.removeAll()
    }
}

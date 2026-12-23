import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import ScreenCaptureKit
import Vision

struct RGBAColor: Sendable, Equatable {
    let r: CGFloat
    let g: CGFloat
    let b: CGFloat
    let a: CGFloat

    var nsColor: NSColor {
        NSColor(srgbRed: r, green: g, blue: b, alpha: a)
    }

    var luminance: CGFloat {
        0.2126 * r + 0.7152 * g + 0.0722 * b
    }

    static let darkTooltip = RGBAColor(r: 0.16, g: 0.16, b: 0.18, a: 0.98)
    static let lightTooltip = RGBAColor(r: 0.96, g: 0.96, b: 0.97, a: 0.98)
    static let white = RGBAColor(r: 0.97, g: 0.97, b: 0.98, a: 1.0)
    static let nearBlack = RGBAColor(r: 0.10, g: 0.10, b: 0.12, a: 1.0)
}

struct LiveTextObservation: Sendable, Equatable {
    let text: String
    let screenRect: CGRect
    let confidence: Float
    let backgroundColor: RGBAColor
    let foregroundColor: RGBAColor
    let isComplexBackground: Bool
    let isMultiLine: Bool

    init(
        text: String,
        screenRect: CGRect,
        confidence: Float,
        backgroundColor: RGBAColor,
        foregroundColor: RGBAColor,
        isComplexBackground: Bool,
        isMultiLine: Bool = false
    ) {
        self.text = text
        self.screenRect = screenRect
        self.confidence = confidence
        self.backgroundColor = backgroundColor
        self.foregroundColor = foregroundColor
        self.isComplexBackground = isComplexBackground
        self.isMultiLine = isMultiLine
    }
}

struct LiveFrameResult: Sendable {
    let generation: UInt64
    let appBundleID: String
    let appName: String
    let windowID: CGWindowID
    let windowLayer: Int
    let captureLatencyMs: Double
    let ocrLatencyMs: Double
    let observations: [LiveTextObservation]
}

enum LiveTemporaryHideReason: Hashable {
    case scrolling
    case selecting
    case peekOriginal
}

enum LiveRuntimeState: Equatable {
    case off
    case active(appName: String)
    case sleeping(appName: String)
}

enum LiveGeometry {
    /// 将 Vision 归一化矩形（左下原点）换算为 AppKit 全局屏幕坐标（左下原点）
    static func screenRect(fromNormalized box: CGRect, inCaptureRect captureRect: CGRect) -> CGRect {
        CGRect(
            x: captureRect.origin.x + box.origin.x * captureRect.width,
            y: captureRect.origin.y + box.origin.y * captureRect.height,
            width: box.width * captureRect.width,
            height: box.height * captureRect.height
        )
    }

    /// 将 AppKit 屏幕坐标（左下原点）换算为 ScreenCaptureKit 显示器内源矩形（左上原点）
    static func scSourceRect(forAppKitRect rect: CGRect, onScreen screenFrame: CGRect) -> CGRect {
        CGRect(
            x: rect.origin.x - screenFrame.origin.x,
            y: screenFrame.maxY - rect.maxY,
            width: rect.width,
            height: rect.height
        )
    }

    /// 将 CGWindowList 顶左坐标系矩形转换为 AppKit 全局左下坐标系矩形
    static func appKitRect(fromCGWindowBounds cgRect: CGRect, primaryScreenHeight: CGFloat) -> CGRect {
        CGRect(
            x: cgRect.origin.x,
            y: primaryScreenHeight - cgRect.origin.y - cgRect.height,
            width: cgRect.width,
            height: cgRect.height
        )
    }

    /// 以鼠标点为中心裁剪指定大小的局部扫描框，不超出当前屏幕边界
    static func clampedROIRect(around point: CGPoint, size: CGSize, in screenFrame: CGRect) -> CGRect {
        let w = min(size.width, screenFrame.width)
        let h = min(size.height, screenFrame.height)
        let rawX = point.x - w * 0.5
        let rawY = point.y - h * 0.5
        let clampedX = min(max(rawX, screenFrame.minX), screenFrame.maxX - w)
        let clampedY = min(max(rawY, screenFrame.minY), screenFrame.maxY - h)
        return CGRect(x: floor(clampedX), y: floor(clampedY), width: floor(w), height: floor(h))
    }

    /// 从截图中采样文字块外沿背景色与文字前景色，并判断背景是否复杂（渐变/毛玻璃/图片）
    static func sampleStyle(in cgImage: CGImage, normalizedBox: CGRect) -> (bg: RGBAColor, fg: RGBAColor, isComplex: Bool) {
        let w = cgImage.width
        let h = cgImage.height
        guard w > 4, h > 4 else { return (.darkTooltip, .white, false) }

        let pxX = max(0, min(w - 1, Int(normalizedBox.origin.x * CGFloat(w))))
        let pxW = max(1, min(w - pxX, Int(normalizedBox.width * CGFloat(w))))
        let pxTop = max(0, min(h - 1, Int((1.0 - normalizedBox.maxY) * CGFloat(h))))
        let pxH = max(1, min(h - pxTop, Int(normalizedBox.height * CGFloat(h))))

        let pad = 6
        let cropX = max(0, pxX - pad)
        let cropY = max(0, pxTop - pad)
        let cropW = min(w - cropX, pxW + pad * 2)
        let cropH = min(h - cropY, pxH + pad * 2)
        guard cropW > 2, cropH > 2,
              let cropped = cgImage.cropping(to: CGRect(x: cropX, y: cropY, width: cropW, height: cropH)) else {
            return (.darkTooltip, .white, false)
        }

        var pixels = [UInt8](repeating: 0, count: cropW * cropH * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &pixels,
            width: cropW,
            height: cropH,
            bitsPerComponent: 8,
            bytesPerRow: cropW * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return (.darkTooltip, .white, false)
        }
        ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: cropW, height: cropH))

        var rs: [CGFloat] = []
        var gs: [CGFloat] = []
        var bs: [CGFloat] = []
        var innerLuminances: [(lum: CGFloat, r: CGFloat, g: CGFloat, b: CGFloat)] = []

        for y in 0..<cropH {
            for x in 0..<cropW {
                let onBorder = (x < 2 || x >= cropW - 2 || y < 2 || y >= cropH - 2)
                let idx = (y * cropW + x) * 4
                let r = CGFloat(pixels[idx]) / 255.0
                let g = CGFloat(pixels[idx + 1]) / 255.0
                let b = CGFloat(pixels[idx + 2]) / 255.0
                if onBorder {
                    rs.append(r); gs.append(g); bs.append(b)
                } else {
                    let lum = 0.2126 * r + 0.7152 * g + 0.0722 * b
                    innerLuminances.append((lum, r, g, b))
                }
            }
        }
        guard !rs.isEmpty else { return (.darkTooltip, .white, false) }

        // 使用中位数（Median）采样背景色：即使外圈蹭到相邻白字或图标，也能精准还原纯黑/纯白原底色
        rs.sort(); gs.sort(); bs.sort()
        let mid = rs.count / 2
        let medR = rs[mid], medG = gs[mid], medB = bs[mid]

        var varianceSum: CGFloat = 0
        for i in 0..<rs.count {
            let dr = rs[i] - medR
            let dg = gs[i] - medG
            let db = bs[i] - medB
            varianceSum += dr * dr + dg * dg + db * db
        }
        let variance = varianceSum / CGFloat(rs.count)
        let isComplex = variance > 0.035

        // 不透明度 1.0 完全盖死原英文，绝不透底露残影
        let bg = RGBAColor(r: medR, g: medG, b: medB, a: 1.0)

        // 从文字区域内部估算真实前景色（暗底取较亮 95% 分位，亮底取较暗 5% 分位），还原原界面灰字/白字质感
        var fg: RGBAColor = bg.luminance < 0.5 ? .white : .nearBlack
        if !innerLuminances.isEmpty {
            innerLuminances.sort { $0.lum < $1.lum }
            let pickIdx = bg.luminance < 0.5
                ? min(innerLuminances.count - 1, Int(Double(innerLuminances.count) * 0.95))
                : max(0, Int(Double(innerLuminances.count) * 0.05))
            let picked = innerLuminances[pickIdx]
            let contrast = abs(picked.lum - bg.luminance)
            if contrast >= 0.30 {
                fg = RGBAColor(r: picked.r, g: picked.g, b: picked.b, a: 1.0)
            }
        }
        return (bg, fg, isComplex)
    }

    /// 极轻量灰阶网格指纹（默认 16x12），用于快速判断画面是否发生可见变化
    static func quickFingerprint(of cgImage: CGImage, cols: Int = 16, rows: Int = 12) -> [UInt8] {
        var buf = [UInt8](repeating: 0, count: cols * rows)
        guard let ctx = CGContext(
            data: &buf,
            width: cols,
            height: rows,
            bitsPerComponent: 8,
            bytesPerRow: cols,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else { return buf }
        ctx.interpolationQuality = .low
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: cols, height: rows))
        return buf
    }

    static func fingerprintDiff(_ a: [UInt8], _ b: [UInt8]) -> Int {
        guard a.count == b.count, !a.isEmpty else { return Int.max }
        var sum = 0
        for i in 0..<a.count {
            sum += abs(Int(a[i]) - Int(b[i]))
        }
        return sum / a.count
    }

    /// 将同一卡片内左对齐、字高接近、上下紧挨着的多行英文说明合并成一整句，避免拆行误译
    static func groupParagraphLines(_ items: [LiveTextObservation]) -> [LiveTextObservation] {
        guard items.count > 1 else { return items }
        // 按视觉顺序从上到下（screenRect.maxY 降序）、从左到右排序
        let sorted = items.sorted {
            if abs($0.screenRect.maxY - $1.screenRect.maxY) > 6 {
                return $0.screenRect.maxY > $1.screenRect.maxY
            }
            return $0.screenRect.minX < $1.screenRect.minX
        }

        var result: [LiveTextObservation] = []
        var used = [Bool](repeating: false, count: sorted.count)

        for i in 0..<sorted.count {
            if used[i] { continue }
            var current = sorted[i]
            used[i] = true
            var lineCount = 1

            var extended = true
            while extended {
                extended = false
                for j in (i + 1)..<sorted.count {
                    if used[j] { continue }
                    let next = sorted[j]
                    let lineH = max(current.screenRect.height / CGFloat(lineCount), 10)
                    let nextH = max(next.screenRect.height, 10)
                    // 仅合并：左边缘基本对齐（误差 <= 14pt）、字号接近、行间距紧凑（<= 0.9 倍行高）、且不是极短的独立按钮
                    let leftAligned = abs(current.screenRect.minX - next.screenRect.minX) <= 10
                    let similarHeight = abs(lineH - nextH) <= max(lineH, nextH) * 0.25
                    let verticalGap = current.screenRect.minY - next.screenRect.maxY
                    // 仅合并极紧凑的多行段落介绍（行距 <= 0.55 倍行高、行宽 >= 210pt、且不是带省略号的独立列表项）
                    let tightVertical = verticalGap >= -2 && verticalGap <= lineH * 0.55
                    let notEllipsisItem = !current.text.hasSuffix("...") && !current.text.hasSuffix("…")
                    let looksLikeParagraph = current.text.contains(" ") && current.text.count >= 24 && current.screenRect.width >= 210 && notEllipsisItem

                    if leftAligned && similarHeight && tightVertical && looksLikeParagraph {
                        let unionRect = current.screenRect.union(next.screenRect)
                        let joinedText = current.text + " " + next.text
                        current = LiveTextObservation(
                            text: joinedText,
                            screenRect: unionRect,
                            confidence: min(current.confidence, next.confidence),
                            backgroundColor: current.backgroundColor,
                            foregroundColor: current.foregroundColor,
                            isComplexBackground: current.isComplexBackground || next.isComplexBackground,
                            isMultiLine: true
                        )
                        used[j] = true
                        lineCount += 1
                        extended = true
                        break
                    }
                }
            }
            result.append(current)
        }
        return result
    }

    /// 合并整窗与鼠标局部识别块：空间重叠的保留局部最新结果，避免双份重影
    static func mergeObservations(windowObs: [LiveTextObservation], hoverObs: [LiveTextObservation]) -> [LiveTextObservation] {
        guard !hoverObs.isEmpty else { return windowObs }
        var merged = hoverObs
        for item in windowObs {
            let overlaps = hoverObs.contains { existing in
                let dx = abs(existing.screenRect.midX - item.screenRect.midX)
                let dy = abs(existing.screenRect.midY - item.screenRect.midY)
                return (dx < 24 && dy < 16) || existing.screenRect.intersects(item.screenRect.insetBy(dx: 2, dy: 2))
            }
            if !overlaps {
                merged.append(item)
            }
        }
        return merged
    }
}

/// 轻量定点辅助功能查询（<5ms，不遍历整棵 AX 树；无权限时自动降级返回 nil）
enum LiveAXHelper {
    private static let editableRoles: Set<String> = [
        kAXTextFieldRole as String,
        kAXTextAreaRole as String,
        kAXComboBoxRole as String,
        "AXSearchField",
        "AXSecureTextField"
    ]

    /// 查询当前聚焦的可编辑输入框或密码框在 AppKit 屏幕坐标系中的位置，用于自动避让
    static func focusedEditableScreenRect() -> CGRect? {
        guard AXIsProcessTrusted() else { return nil }
        var focusedRef: CFTypeRef?
        let sys = AXUIElementCreateSystemWide()
        guard AXUIElementCopyAttributeValue(sys, kAXFocusedUIElementAttribute as CFString, &focusedRef) == .success,
              let focused = focusedRef else { return nil }
        let element = focused as! AXUIElement

        var roleRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &roleRef) == .success,
              let role = roleRef as? String,
              editableRoles.contains(role) else {
            return nil
        }

        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let posVal = posRef, let sizeVal = sizeRef else {
            return nil
        }

        var pos = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(posVal as! AXValue, .cgPoint, &pos),
              AXValueGetValue(sizeVal as! AXValue, .cgSize, &size),
              size.width > 1, size.height > 1 else {
            return nil
        }

        let primaryHeight = NSScreen.screens.first?.frame.height ?? (NSScreen.main?.frame.height ?? 900)
        return LiveGeometry.appKitRect(
            fromCGWindowBounds: CGRect(origin: pos, size: size),
            primaryScreenHeight: primaryHeight
        ).insetBy(dx: -6, dy: -4)
    }
}

@MainActor final class LiveCaptureEngine {
    var onFrame: ((LiveFrameResult) -> Void)?
    var onClear: ((UInt64) -> Void)?
    var onStateChange: ((LiveRuntimeState) -> Void)?
    var onTemporaryHideChanged: ((Bool) -> Void)?
    var onPermissionNeeded: (() -> Void)?

    private(set) var isRunning = false
    private(set) var generation: UInt64 = 0
    private(set) var runtimeState: LiveRuntimeState = .off

    private let settings: AppSettings
    private var pollTask: Task<Void, Never>?
    private var lastMousePoint: CGPoint = .zero
    private var mouseSettledAt: CFAbsoluteTime = 0
    private var lastWindowChangeAt: CFAbsoluteTime = 0
    private var lastWindowFingerprint: [UInt8] = []
    private var lastHoverFingerprint: [UInt8] = []
    private var cachedWindowObservations: [LiveTextObservation] = []
    private var cachedHoverObservations: [LiveTextObservation] = []
    private var lastActiveBundleID: String = ""
    private var inFlightCapture = false
    private var cachedShareableContent: SCShareableContent?
    private var lastContentRefreshAt: CFAbsoluteTime = 0

    // 交互手感状态：滚动淡出 / 拖选露底 / 长按单修饰键看原文
    private var activeHideReasons: Set<LiveTemporaryHideReason> = []
    private var scrollResumeTask: Task<Void, Never>?
    private var eventMonitors: [Any] = []

    private let hoverROISize = CGSize(width: 400, height: 240)
    private let mouseMoveResetThreshold: CGFloat = 14
    private let hoverSettleSeconds: TimeInterval = 0.12

    init(settings: AppSettings = .shared) {
        self.settings = settings
    }

    func start() {
        guard !isRunning else { return }
        guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
            onPermissionNeeded?()
            return
        }
        isRunning = true
        generation &+= 1
        let now = CFAbsoluteTimeGetCurrent()
        lastMousePoint = NSEvent.mouseLocation
        mouseSettledAt = now
        lastWindowChangeAt = now
        lastWindowFingerprint = []
        lastHoverFingerprint = []
        cachedWindowObservations = []
        cachedHoverObservations = []
        lastActiveBundleID = ""
        cachedShareableContent = nil
        activeHideReasons.removeAll()
        onTemporaryHideChanged?(false)

        installInteractionMonitors()
        updateFrontmostState(forceClear: true)

        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.isRunning else { break }
                let now = CFAbsoluteTimeGetCurrent()
                // 画面连续静止超过 1.2 秒自动降频省电
                let idle = (now - self.lastWindowChangeAt > 1.2) && (now - self.mouseSettledAt > 1.2)
                let sleepNs: UInt64 = idle ? 350_000_000 : 110_000_000
                try? await Task.sleep(nanoseconds: sleepNs)
                guard self.isRunning, !Task.isCancelled else { break }
                await self.tick()
            }
        }
        NSLog("[随手译·实时] 已启动整窗 + 鼠标小框双轨实时采集引擎")
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        pollTask?.cancel()
        pollTask = nil
        scrollResumeTask?.cancel()
        scrollResumeTask = nil
        removeInteractionMonitors()
        inFlightCapture = false
        cachedShareableContent = nil
        lastWindowFingerprint = []
        lastHoverFingerprint = []
        cachedWindowObservations = []
        cachedHoverObservations = []
        activeHideReasons.removeAll()
        onTemporaryHideChanged?(false)
        generation &+= 1
        onClear?(generation)
        setState(.off)
        NSLog("[随手译·实时] 已停止实时采集引擎")
    }

    func handleFrontmostAppChanged() {
        guard isRunning else { return }
        syncPeekKeyStateFromSystem()
        updateFrontmostState(forceClear: true)
    }

    // MARK: - 全局手感监听（滚动淡出 / 拖选自动露底 / 长按单修饰键看原文）

    private func installInteractionMonitors() {
        removeInteractionMonitors()

        // 1. 滚轮/触控板滚动：立刻淡出，停滚 160ms 后复现并刷新画面
        if let scrollMon = NSEvent.addGlobalMonitorForEvents(matching: .scrollWheel, handler: { [weak self] _ in
            Task { @MainActor [weak self] in self?.handleScrollEvent() }
        }) {
            eventMonitors.append(scrollMon)
        }

        // 2. 鼠标左键拖拽选字：拖选期间临时隐藏覆盖层露出底层选区，松开自动恢复
        if let dragMon = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDragged, handler: { [weak self] _ in
            Task { @MainActor [weak self] in self?.setHideReason(.selecting, active: true) }
        }) {
            eventMonitors.append(dragMon)
        }
        if let upMon = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp, handler: { [weak self] _ in
            Task { @MainActor [weak self] in self?.setHideReason(.selecting, active: false) }
        }) {
            eventMonitors.append(upMon)
        }

        // 3. 单修饰键按住看原文（默认左 Option，可改 Control）：零快捷键冲突、切窗绝不卡死
        if let flagMon = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged, handler: { [weak self] event in
            Task { @MainActor [weak self] in self?.handleModifierFlagsChanged(event.modifierFlags) }
        }) {
            eventMonitors.append(flagMon)
        }
    }

    private func removeInteractionMonitors() {
        for monitor in eventMonitors {
            NSEvent.removeMonitor(monitor)
        }
        eventMonitors.removeAll()
    }

    private func handleScrollEvent() {
        guard isRunning else { return }
        setHideReason(.scrolling, active: true)
        scrollResumeTask?.cancel()
        scrollResumeTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 160_000_000)
            guard let self, !Task.isCancelled, self.isRunning else { return }
            // 停滚后清空指纹，立刻触发最新画面重绘
            self.lastWindowFingerprint = []
            self.lastHoverFingerprint = []
            self.lastWindowChangeAt = CFAbsoluteTimeGetCurrent()
            self.setHideReason(.scrolling, active: false)
        }
    }

    private func handleModifierFlagsChanged(_ flags: NSEvent.ModifierFlags) {
        guard isRunning else { return }
        let pressed = isPeekKeyPressed(in: flags)
        setHideReason(.peekOriginal, active: pressed)
    }

    private func syncPeekKeyStateFromSystem() {
        let pressed = isPeekKeyPressed(in: NSEvent.modifierFlags)
        setHideReason(.peekOriginal, active: pressed)
    }

    private func isPeekKeyPressed(in flags: NSEvent.ModifierFlags) -> Bool {
        let clean = flags.intersection(.deviceIndependentFlagsMask)
        switch settings.peekOriginalKey {
        case .option:
            // 只在单独按住 Option（未同时按 Command/Control）时触发看原文，避免与组合快捷键冲突
            return clean.contains(.option) && !clean.contains(.command) && !clean.contains(.control)
        case .control:
            return clean.contains(.control) && !clean.contains(.command) && !clean.contains(.option)
        }
    }

    private func setHideReason(_ reason: LiveTemporaryHideReason, active: Bool) {
        let wasHidden = !activeHideReasons.isEmpty
        if active {
            activeHideReasons.insert(reason)
        } else {
            activeHideReasons.remove(reason)
        }
        let isHidden = !activeHideReasons.isEmpty
        if wasHidden != isHidden {
            onTemporaryHideChanged?(isHidden)
        }
    }

    private func setState(_ newState: LiveRuntimeState) {
        guard runtimeState != newState else { return }
        runtimeState = newState
        onStateChange?(newState)
    }

    private func frontmostTargetApp() -> NSRunningApplication? {
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier else {
            return nil
        }
        return app
    }

    private func isAppEnabled(_ app: NSRunningApplication) -> Bool {
        settings.isLiveAppEnabled(bundleID: app.bundleIdentifier, appName: app.localizedName)
    }

    private func updateFrontmostState(forceClear: Bool) {
        guard let app = frontmostTargetApp() else {
            if forceClear {
                generation &+= 1
                resetCaptureCaches()
                onClear?(generation)
            }
            return
        }
        let bid = app.bundleIdentifier ?? app.localizedName ?? "unknown"
        let name = app.localizedName ?? bid
        if bid != lastActiveBundleID || forceClear {
            lastActiveBundleID = bid
            generation &+= 1
            resetCaptureCaches()
            onClear?(generation)
        }

        if isAppEnabled(app) {
            setState(.active(appName: name))
        } else {
            setState(.sleeping(appName: name))
        }
    }

    private func resetCaptureCaches() {
        lastWindowFingerprint = []
        lastHoverFingerprint = []
        cachedWindowObservations = []
        cachedHoverObservations = []
        lastWindowChangeAt = CFAbsoluteTimeGetCurrent()
    }

    private func tick() async {
        // 兜底复核看原文修饰键状态，100% 防切窗丢松开事件
        syncPeekKeyStateFromSystem()
        guard activeHideReasons.isEmpty else { return }

        guard let app = frontmostTargetApp() else { return }
        let bid = app.bundleIdentifier ?? app.localizedName ?? "unknown"
        let name = app.localizedName ?? bid
        if bid != lastActiveBundleID {
            updateFrontmostState(forceClear: true)
        }
        guard isAppEnabled(app) else {
            setState(.sleeping(appName: name))
            return
        }
        setState(.active(appName: name))

        let mouse = NSEvent.mouseLocation
        let dist = hypot(mouse.x - lastMousePoint.x, mouse.y - lastMousePoint.y)
        let now = CFAbsoluteTimeGetCurrent()
        if dist > mouseMoveResetThreshold {
            lastMousePoint = mouse
            mouseSettledAt = now
            lastHoverFingerprint = []
            // 鼠标移动只清理超出主窗口的独立悬停气泡，绝不重刷已稳定的整窗贴片
            if !cachedHoverObservations.isEmpty {
                cachedHoverObservations = []
            }
        }

        guard !inFlightCapture else { return }
        inFlightCapture = true
        defer { inFlightCapture = false }

        let currentGen = generation
        await captureWindowAndHover(mousePoint: mouse, mouseSettled: (now - mouseSettledAt) >= hoverSettleSeconds, app: app, generation: currentGen)
    }

    private func captureWindowAndHover(mousePoint: CGPoint, mouseSettled: Bool, app: NSRunningApplication, generation currentGen: UInt64) async {
        do {
            let now = CFAbsoluteTimeGetCurrent()
            let content: SCShareableContent
            if let cached = cachedShareableContent, now - lastContentRefreshAt < 2.0 {
                content = cached
            } else {
                content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                cachedShareableContent = content
                lastContentRefreshAt = now
            }
            guard generation == currentGen, isRunning, activeHideReasons.isEmpty else { return }

            let selfPID = ProcessInfo.processInfo.processIdentifier
            let excludedApps = content.applications.filter { $0.processID == selfPID }
            let editableExclusion = LiveAXHelper.focusedEditableScreenRect()

            var changed = false
            var totalCapMs: Double = 0
            var totalOcrMs: Double = 0
            let targetWin = frontmostWindowInfo(for: app.processIdentifier)

            // 通道 1：整窗分块增量扫描（捕获整个软件界面按钮、菜单与面板）
            if let winRect = targetWin.appKitBounds,
               let winScreen = NSScreen.screens.first(where: { $0.frame.intersects(winRect) }) ?? NSScreen.main {
                let clipped = winRect.intersection(winScreen.frame)
                if clipped.width >= 120, clipped.height >= 80,
                   let display = scDisplay(for: winScreen, in: content) {
                    let tCap = CFAbsoluteTimeGetCurrent()
                    let filter = SCContentFilter(display: display, excludingApplications: excludedApps, exceptingWindows: [])
                    let config = SCStreamConfiguration()
                    config.sourceRect = LiveGeometry.scSourceRect(forAppKitRect: clipped, onScreen: winScreen.frame)
                    // 使用原生整数倍分辨率（如 2x Retina）无损抓帧，避免模糊缩放导致小字漏识别和帧间抖动
                    let renderScale = winScreen.backingScaleFactor
                    config.width = max(1, Int(clipped.width * renderScale))
                    config.height = max(1, Int(clipped.height * renderScale))
                    config.showsCursor = false

                    let winImage = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
                    let capMs = (CFAbsoluteTimeGetCurrent() - tCap) * 1000
                    totalCapMs += capMs
                    guard generation == currentGen, isRunning, activeHideReasons.isEmpty else { return }

                    let fp = LiveGeometry.quickFingerprint(of: winImage)
                    // 提高像素变化门槛至 4，忽略光标闪烁/微动画噪点，保持静止画面稳如磐石
                    if lastWindowFingerprint.isEmpty || LiveGeometry.fingerprintDiff(lastWindowFingerprint, fp) >= 4 {
                        lastWindowFingerprint = fp
                        lastWindowChangeAt = CFAbsoluteTimeGetCurrent()
                        let tOcr = CFAbsoluteTimeGetCurrent()
                        // 使用中英双语精准识别，确保屏幕原有中文被正确认成汉字后直接放过，绝不误认成拉丁乱码
                        let blocks = try await ScreenOCR.recognizeTextBlocks(in: winImage, level: .accurate, languages: ["zh-Hans", "en-US"], minimumConfidence: 0.45)
                        totalOcrMs += (CFAbsoluteTimeGetCurrent() - tOcr) * 1000
                        guard generation == currentGen, isRunning, activeHideReasons.isEmpty else { return }

                        cachedWindowObservations = buildObservations(
                            from: blocks,
                            in: winImage,
                            captureRect: clipped,
                            excludingRect: editableExclusion
                        )
                        changed = true
                    }
                }
            }

            // 通道 2：鼠标小框极速通道（捕捉刚冒出的悬停气泡与独立弹出提示）
            if mouseSettled,
               let mouseScreen = NSScreen.screens.first(where: { $0.frame.contains(mousePoint) }) ?? NSScreen.main,
               let display = scDisplay(for: mouseScreen, in: content) {
                let roiAppKit = LiveGeometry.clampedROIRect(around: mousePoint, size: hoverROISize, in: mouseScreen.frame)
                let tCap = CFAbsoluteTimeGetCurrent()
                let filter = SCContentFilter(display: display, excludingApplications: excludedApps, exceptingWindows: [])
                let config = SCStreamConfiguration()
                config.sourceRect = LiveGeometry.scSourceRect(forAppKitRect: roiAppKit, onScreen: mouseScreen.frame)
                let scale = mouseScreen.backingScaleFactor
                config.width = max(1, Int(roiAppKit.width * scale))
                config.height = max(1, Int(roiAppKit.height * scale))
                config.showsCursor = false

                let roiImage = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
                totalCapMs += (CFAbsoluteTimeGetCurrent() - tCap) * 1000
                guard generation == currentGen, isRunning, activeHideReasons.isEmpty else { return }

                let fp = LiveGeometry.quickFingerprint(of: roiImage)
                if lastHoverFingerprint.isEmpty || LiveGeometry.fingerprintDiff(lastHoverFingerprint, fp) >= 4 {
                    lastHoverFingerprint = fp
                    let tOcr = CFAbsoluteTimeGetCurrent()
                    let blocks = try await ScreenOCR.recognizeTextBlocks(in: roiImage, level: .accurate, languages: ["zh-Hans", "en-US"], minimumConfidence: 0.45)
                    totalOcrMs += (CFAbsoluteTimeGetCurrent() - tOcr) * 1000
                    guard generation == currentGen, isRunning, activeHideReasons.isEmpty else { return }

                    let newHover = buildObservations(
                        from: blocks,
                        in: roiImage,
                        captureRect: roiAppKit,
                        excludingRect: editableExclusion
                    )
                    // 仅当鼠标局部框发现了整窗尚未覆盖的新文字（如新弹出的悬停气泡）时才触发更新，防止重复刷新整窗
                    let novelHover = newHover.filter { h in
                        !cachedWindowObservations.contains { w in
                            abs(w.screenRect.midX - h.screenRect.midX) < 28 && abs(w.screenRect.midY - h.screenRect.midY) < 18
                        }
                    }
                    if novelHover != cachedHoverObservations {
                        cachedHoverObservations = novelHover
                        changed = true
                    }
                }
            }

            if changed {
                emitMergedFrame(
                    app: app,
                    windowID: targetWin.windowID,
                    windowLayer: targetWin.layer,
                    capMs: totalCapMs,
                    ocrMs: totalOcrMs
                )
            }
        } catch {
            NSLog("[随手译·实时] 采集失败: %@", error.localizedDescription)
        }
    }

    private func buildObservations(
        from blocks: [RecognizedTextBlock],
        in image: CGImage,
        captureRect: CGRect,
        excludingRect: CGRect?
    ) -> [LiveTextObservation] {
        var obs: [LiveTextObservation] = []
        obs.reserveCapacity(blocks.count)
        for block in blocks {
            let cleanedText = LiveTextFilter.cleanRecognizedText(block.text)
            if LiveTextFilter.shouldSkip(cleanedText) { continue }
            let screenRect = LiveGeometry.screenRect(fromNormalized: block.boundingBox, inCaptureRect: captureRect)
            if let excluded = excludingRect, excluded.intersects(screenRect) { continue }
            let style = LiveGeometry.sampleStyle(in: image, normalizedBox: block.boundingBox)
            obs.append(LiveTextObservation(
                text: cleanedText,
                screenRect: screenRect,
                confidence: block.confidence,
                backgroundColor: style.bg,
                foregroundColor: style.fg,
                isComplexBackground: style.isComplex
            ))
        }
        return LiveGeometry.groupParagraphLines(obs)
    }

    private func emitMergedFrame(app: NSRunningApplication, windowID: CGWindowID, windowLayer: Int, capMs: Double, ocrMs: Double) {
        let merged = LiveGeometry.mergeObservations(windowObs: cachedWindowObservations, hoverObs: cachedHoverObservations)
        let result = LiveFrameResult(
            generation: generation,
            appBundleID: app.bundleIdentifier ?? "",
            appName: app.localizedName ?? "",
            windowID: windowID,
            windowLayer: windowLayer,
            captureLatencyMs: capMs,
            ocrLatencyMs: ocrMs,
            observations: merged
        )
        onFrame?(result)
    }

    private func scDisplay(for screen: NSScreen, in content: SCShareableContent) -> SCDisplay? {
        let displayID = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
        return content.displays.first(where: { displayID == nil || $0.displayID == displayID }) ?? content.displays.first
    }

    private func frontmostWindowInfo(for pid: pid_t) -> (windowID: CGWindowID, layer: Int, appKitBounds: CGRect?) {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return (0, 0, nil)
        }
        let primaryHeight = NSScreen.screens.first?.frame.height ?? (NSScreen.main?.frame.height ?? 900)
        var bestID: CGWindowID = 0
        var maxLayer = 0
        var bestArea: CGFloat = 0
        var bestBounds: CGRect?

        for info in list {
            guard let ownerPID = info[kCGWindowOwnerPID as String] as? pid_t, ownerPID == pid else { continue }
            let layer = (info[kCGWindowLayer as String] as? Int) ?? 0
            let wid = (info[kCGWindowNumber as String] as? CGWindowID) ?? 0
            if layer > maxLayer { maxLayer = layer }

            if layer == 0,
               let boundsDict = info[kCGWindowBounds as String] as? [String: Any],
               let cgRect = CGRect(dictionaryRepresentation: boundsDict as CFDictionary) {
                let area = cgRect.width * cgRect.height
                if area > bestArea {
                    bestArea = area
                    bestID = wid
                    bestBounds = LiveGeometry.appKitRect(fromCGWindowBounds: cgRect, primaryScreenHeight: primaryHeight)
                }
            }
        }
        return (bestID, maxLayer, bestBounds)
    }
}

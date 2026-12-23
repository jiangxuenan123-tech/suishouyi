import AppKit
import Foundation

/// 兼容阶段 1 测试与调用入口：转发至统一的高频种子词典
enum LivePhraseBook {
    static func lookup(_ rawText: String) -> String? {
        LiveSeedDictionary.lookup(rawText)
    }
}

struct OverlayBadgeItem: Equatable {
    let sourceText: String
    let translatedText: String
    let frame: CGRect
    let fontSize: CGFloat
    let backgroundColor: RGBAColor
    let foregroundColor: RGBAColor
    let isComplexBackground: Bool
    let isMultiLine: Bool
    let isCentered: Bool
}

enum LiveOverlayLayout {
    /// 计算覆盖贴片位置、字号与对齐方式：
    /// - 列表项/短语/多行说明一律左对齐，起点与原英文左边缘精确对齐，字号贴近原界面常规字重
    /// - 仅极短的单单词按钮（如 Run、Copy、Save）居中对齐
    /// - 贴片外扩少量像素以 100% 实色盖死原英文锯齿，不留边不透底
    static func badgeItem(for obs: LiveTextObservation, translatedText: String) -> OverlayBadgeItem {
        let multiLine = obs.isMultiLine || obs.text.count >= 34
        if multiLine {
            let padX: CGFloat = 4
            let padY: CGFloat = 3
            let approxLineHeight = obs.isMultiLine ? (obs.screenRect.height * 0.48) : obs.screenRect.height
            let fontSize = min(max(approxLineHeight * 0.90, 12.5), 19.0)
            let width = max(obs.screenRect.width + padX * 2, 120)
            let height = max(obs.screenRect.height + padY * 2, ceil(fontSize * 1.45) + padY * 2)
            return OverlayBadgeItem(
                sourceText: obs.text,
                translatedText: translatedText,
                frame: CGRect(
                    x: floor(obs.screenRect.minX - padX),
                    y: floor(obs.screenRect.minY - padY),
                    width: ceil(width),
                    height: ceil(height)
                ),
                fontSize: fontSize,
                backgroundColor: obs.backgroundColor,
                foregroundColor: obs.foregroundColor,
                isComplexBackground: obs.isComplexBackground,
                isMultiLine: true,
                isCentered: false
            )
        }

        // 仅极短的单单词按钮居中；凡包含空格的短语或宽于 68pt 的列表项一律左对齐
        let isShortSingleButton = !obs.text.contains(" ") && obs.screenRect.width <= 68
        let padX: CGFloat = isShortSingleButton ? 5 : 3
        let padY: CGFloat = 2
        // Vision 返回的英文高度接近字身高度，乘 0.92 与原界面常规中文字号基本一致
        var fontSize = min(max(obs.screenRect.height * 0.92, 12.5), 22.0)
        let weight: NSFont.Weight = isShortSingleButton ? .medium : .regular
        let maxAllowedWidth = max(obs.screenRect.width + padX * 2 + 16, obs.screenRect.width * 1.35)

        var measuredWidth = ceil((translatedText as NSString).size(withAttributes: [
            .font: NSFont.systemFont(ofSize: fontSize, weight: weight)
        ]).width)

        while measuredWidth + padX * 2 > maxAllowedWidth && fontSize > 11.0 {
            fontSize -= 0.5
            measuredWidth = ceil((translatedText as NSString).size(withAttributes: [
                .font: NSFont.systemFont(ofSize: fontSize, weight: weight)
            ]).width)
        }

        let width = min(max(obs.screenRect.width + padX * 2, measuredWidth + padX * 2), maxAllowedWidth)
        let height = max(obs.screenRect.height + padY * 2, ceil(fontSize * 1.35) + padY * 2)
        let originX = isShortSingleButton
            ? (obs.screenRect.midX - width * 0.5)
            : (obs.screenRect.minX - padX)
        let originY = obs.screenRect.midY - height * 0.5

        return OverlayBadgeItem(
            sourceText: obs.text,
            translatedText: translatedText,
            frame: CGRect(x: floor(originX), y: floor(originY), width: ceil(width), height: ceil(height)),
            fontSize: fontSize,
            backgroundColor: obs.backgroundColor,
            foregroundColor: obs.foregroundColor,
            isComplexBackground: obs.isComplexBackground,
            isMultiLine: false,
            isCentered: isShortSingleButton
        )
    }
}

private final class ActiveOverlaySlot {
    let panel: NSPanel
    var badge: OverlayBadgeItem
    var missedFrames: Int = 0

    init(panel: NSPanel, badge: OverlayBadgeItem) {
        self.panel = panel
        self.badge = badge
    }
}

@MainActor final class LiveOverlayController {
    var onOfflinePackMissingChanged: ((Bool) -> Void)?

    private(set) var activeGeneration: UInt64 = 0
    private(set) var isTemporarilyHidden = false
    var visibleBadgeCount: Int { activeSlots.count }

    private var activeSlots: [ActiveOverlaySlot] = []
    private var idlePanels: [NSPanel] = []
    private var translateTask: Task<Void, Never>?
    private var onlineRefineTask: Task<Void, Never>?
    private var lastOfflinePackMissing = false
    private let maxVisiblePanels = 64

    /// 校验代次：严格丢弃迟到的旧画面结果，防止画到新窗口
    func shouldAccept(generation: UInt64) -> Bool {
        generation >= activeGeneration
    }

    func setTemporarilyHidden(_ hidden: Bool) {
        guard isTemporarilyHidden != hidden else { return }
        isTemporarilyHidden = hidden
        for slot in activeSlots {
            if hidden {
                slot.panel.orderOut(nil)
            } else {
                slot.panel.orderFrontRegardless()
            }
        }
    }

    func clear(generation: UInt64? = nil) {
        translateTask?.cancel()
        translateTask = nil
        onlineRefineTask?.cancel()
        onlineRefineTask = nil
        if let generation, generation > activeGeneration {
            activeGeneration = generation
        }
        for slot in activeSlots {
            slot.panel.orderOut(nil)
            idlePanels.append(slot.panel)
        }
        activeSlots.removeAll()
    }

    func cancelOnlineRefinement() {
        onlineRefineTask?.cancel()
        onlineRefineTask = nil
    }

    func apply(frame: LiveFrameResult) {
        guard shouldAccept(generation: frame.generation) else { return }
        activeGeneration = frame.generation

        translateTask?.cancel()
        onlineRefineTask?.cancel()
        guard !frame.observations.isEmpty else {
            return
        }

        let targetGen = frame.generation
        let texts = frame.observations.map(\.text)
        let onlineEnabled = AppSettings.shared.liveOnlineAIEnabled
        let modelId = AppSettings.shared.modelId

        translateTask = Task { [weak self] in
            let batch = await LiveTranslationService.shared.translateBatch(
                texts,
                appBundleID: frame.appBundleID
            )
            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                guard let self, self.shouldAccept(generation: targetGen) else { return }
                if self.lastOfflinePackMissing != batch.missingOfflinePack {
                    self.lastOfflinePackMissing = batch.missingOfflinePack
                    self.onOfflinePackMissingChanged?(batch.missingOfflinePack)
                }
                self.reconcile(frame: frame, translations: batch.translations)

                // 若开启了在线 AI 精译且本页仍有未译出的陌生标题/说明，防抖 350ms 后合批一次精译
                if onlineEnabled && !batch.unresolved.isEmpty {
                    var currentMap = batch.translations
                    self.onlineRefineTask = Task { [weak self] in
                        try? await Task.sleep(nanoseconds: 350_000_000)
                        guard !Task.isCancelled else { return }
                        let stillEnabled = await MainActor.run { AppSettings.shared.liveOnlineAIEnabled }
                        guard stillEnabled else { return }
                        let refined = await LiveTranslationService.shared.translateOnlineBatch(
                            batch.unresolved,
                            appBundleID: frame.appBundleID,
                            appName: frame.appName,
                            onlineEnabled: stillEnabled,
                            modelId: modelId
                        )
                        guard !Task.isCancelled, !refined.isEmpty else { return }
                        await MainActor.run { [weak self] in
                            guard let self,
                                  AppSettings.shared.liveOnlineAIEnabled,
                                  self.shouldAccept(generation: targetGen) else { return }
                            for (k, v) in refined { currentMap[k] = v }
                            self.reconcile(frame: frame, translations: currentMap)
                        }
                    }
                }
            }
        }
    }

    /// 增量锚定更新（Sticky Diff）：
    /// - 位置与译文未变的贴片纹丝不动（不重建视图、不闪烁）
    /// - 偶发单帧漏检给 2 帧宽容期，彻底消除“一闪一闪”
    private func reconcile(frame: LiveFrameResult, translations: [String: String]) {
        var incoming: [OverlayBadgeItem] = []
        incoming.reserveCapacity(min(frame.observations.count, maxVisiblePanels))

        for obs in frame.observations {
            guard incoming.count < maxVisiblePanels else { break }
            guard let translated = translations[obs.text], !translated.isEmpty else { continue }
            incoming.append(LiveOverlayLayout.badgeItem(for: obs, translatedText: translated))
        }

        let targetLevel = NSWindow.Level(rawValue: max(Int(NSWindow.Level.popUpMenu.rawValue), frame.windowLayer + 1))
        var matchedSlotIndices = Set<Int>()

        for item in incoming {
            if let existingIdx = findMatchingSlot(for: item, excluding: matchedSlotIndices) {
                matchedSlotIndices.insert(existingIdx)
                let slot = activeSlots[existingIdx]
                slot.missedFrames = 0
                // 仅当文字改变或位置偏移超过 8pt 时才更新，否则完全不动，杜绝闪烁
                let moved = hypot(slot.badge.frame.midX - item.frame.midX, slot.badge.frame.midY - item.frame.midY) > 8
                    || abs(slot.badge.frame.width - item.frame.width) > 14
                if slot.badge.translatedText != item.translatedText || moved {
                    slot.badge = item
                    slot.panel.level = targetLevel
                    slot.panel.setFrame(item.frame, display: false)
                    configure(panel: slot.panel, with: item)
                }
                if !isTemporarilyHidden && !slot.panel.isVisible {
                    slot.panel.orderFrontRegardless()
                }
            } else if activeSlots.count < maxVisiblePanels {
                let panel = borrowPanel()
                panel.level = targetLevel
                panel.setFrame(item.frame, display: false)
                configure(panel: panel, with: item)
                if !isTemporarilyHidden {
                    panel.orderFrontRegardless()
                }
                let slot = ActiveOverlaySlot(panel: panel, badge: item)
                activeSlots.append(slot)
                matchedSlotIndices.insert(activeSlots.count - 1)
            }
        }

        // 未在本帧命中的旧槽位累计漏检次数，连续 2 帧消失才回收，防止 OCR 单帧抖动闪灭
        var kept: [ActiveOverlaySlot] = []
        for (idx, slot) in activeSlots.enumerated() {
            if matchedSlotIndices.contains(idx) {
                kept.append(slot)
            } else {
                slot.missedFrames += 1
                if slot.missedFrames < 2 {
                    kept.append(slot)
                } else {
                    slot.panel.orderOut(nil)
                    idlePanels.append(slot.panel)
                }
            }
        }
        activeSlots = kept
    }

    private func findMatchingSlot(for item: OverlayBadgeItem, excluding used: Set<Int>) -> Int? {
        for (idx, slot) in activeSlots.enumerated() {
            if used.contains(idx) { continue }
            let dx = abs(slot.badge.frame.minX - item.frame.minX)
            let dy = abs(slot.badge.frame.midY - item.frame.midY)
            if dx <= 16 && dy <= 12 {
                return idx
            }
        }
        return nil
    }

    private func borrowPanel() -> NSPanel {
        if let recycled = idlePanels.popLast() { return recycled }
        let panel = NSPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isFloatingPanel = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        return panel
    }

    private func configure(panel: NSPanel, with item: OverlayBadgeItem) {
        let container = NSView(frame: NSRect(origin: .zero, size: item.frame.size))
        container.wantsLayer = true
        container.layer?.backgroundColor = item.backgroundColor.nsColor.cgColor
        // 纯色底几乎无圆角直接融入原背景；复杂底（渐变/图片）用精致微圆角胶囊
        container.layer?.cornerRadius = item.isComplexBackground ? 6.0 : 2.0
        if item.isComplexBackground {
            container.layer?.borderWidth = 0.75
            container.layer?.borderColor = item.foregroundColor.nsColor.withAlphaComponent(0.18).cgColor
        } else {
            container.layer?.borderWidth = 0
        }

        let label = NSTextField(wrappingLabelWithString: item.translatedText)
        let weight: NSFont.Weight = item.isCentered ? .medium : .regular
        label.font = NSFont.systemFont(ofSize: item.fontSize, weight: weight)
        label.textColor = item.foregroundColor.nsColor
        label.alignment = item.isCentered ? .center : .left

        if item.isMultiLine {
            label.lineBreakMode = .byWordWrapping
            label.maximumNumberOfLines = 0
            label.frame = NSRect(
                x: 4,
                y: 2,
                width: max(0, item.frame.width - 8),
                height: max(0, item.frame.height - 4)
            )
        } else {
            label.lineBreakMode = .byTruncatingTail
            label.maximumNumberOfLines = 1
            label.sizeToFit()
            let textHeight = label.frame.height
            let leftInset: CGFloat = item.isCentered ? 3 : 3
            label.frame = NSRect(
                x: leftInset,
                y: floor((item.frame.height - textHeight) * 0.5),
                width: max(0, item.frame.width - leftInset * 2),
                height: textHeight
            )
        }
        container.addSubview(label)
        panel.contentView = container
    }
}

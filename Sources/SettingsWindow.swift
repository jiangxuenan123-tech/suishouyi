import AppKit
import Carbon.HIToolbox

final class ShortcutRecorder: NSButton {
    var recorded: ((UInt32, UInt32, String) -> Bool)?
    private var recording = false
    override var acceptsFirstResponder: Bool { true }
    @objc func begin() { recording = true; title = "请按组合键，Esc 取消"; window?.makeFirstResponder(self) }
    override func keyDown(with event: NSEvent) {
        guard recording else { super.keyDown(with: event); return }
        if event.keyCode == 53 { recording = false; title = "点击重新设置"; return }
        var mods: UInt32 = 0
        let flags = event.modifierFlags
        if flags.contains(.command) { mods |= UInt32(cmdKey) }
        if flags.contains(.option) { mods |= UInt32(optionKey) }
        if flags.contains(.control) { mods |= UInt32(controlKey) }
        if flags.contains(.shift) { mods |= UInt32(shiftKey) }
        guard mods != 0 else { title = "请搭配 ⌥ / ⌘ / ⇧ / ⌃"; return }
        let label = (flags.contains(.control) ? "⌃" : "") + (flags.contains(.option) ? "⌥" : "") + (flags.contains(.shift) ? "⇧" : "") + (flags.contains(.command) ? "⌘" : "") + (event.charactersIgnoringModifiers?.uppercased() ?? "键")
        recording = false
        title = recorded?(UInt32(event.keyCode), mods, label) == true ? label : "组合键冲突，原快捷键仍有效"
    }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if recording { keyDown(with: event); return true }
        return super.performKeyEquivalent(with: event)
    }
}

@MainActor final class SettingsWindow: NSObject {
    private let settings = AppSettings.shared
    private var window: NSWindow?
    private let provider = NSPopUpButton()
    private let doubaoKeyField = NSSecureTextField()
    private let doubaoModelBox = NSComboBox()
    private let doubaoStatus = NSTextField(wrappingLabelWithString: "填入火山方舟 API Key 后点「保存并测速」，即可启用豆包直连翻译。")
    private let model = NSPopUpButton()
    private let theme = NSPopUpButton()
    private let parallel = NSButton(checkboxWithTitle: "同时生成翻译和解释（增加模型用量）", target: nil, action: nil)
    private let status = NSTextField(wrappingLabelWithString: "模型能否使用以当前账号权限和额度为准。")
    var onShortcut: ((TaskMode, UInt32, UInt32) -> Bool)?
    var onSetup: (() -> Void)?

    func show() {
        if window == nil { makeWindow() }
        update(); window?.center(); window?.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
    }

    func update() {
        guard window != nil else { return }
        let palette = settings.theme
        window?.appearance = palette.appearance; window?.backgroundColor = palette.background

        provider.selectItem(at: settings.aiProvider == .doubao ? 0 : 1)
        if doubaoKeyField.stringValue != settings.doubaoAPIKey {
            doubaoKeyField.stringValue = settings.doubaoAPIKey
        }
        if doubaoModelBox.stringValue != settings.doubaoModelId {
            doubaoModelBox.stringValue = settings.doubaoModelId
        }

        model.removeAllItems()
        var ids = settings.models
        if !ids.contains(settings.modelId) { ids.insert(settings.modelId, at: 0) }
        model.addItems(withTitles: ids); model.selectItem(withTitle: settings.modelId)
        theme.selectItem(at: settings.theme == .refinedLight ? 0 : 1)
        parallel.state = settings.parallelGeneration ? .on : .off
    }

    @objc private func changeProvider() {
        settings.aiProvider = provider.indexOfSelectedItem == 0 ? .doubao : .codebuddy
        if settings.aiProvider == .doubao && settings.effectiveDoubaoAPIKey.isEmpty {
            doubaoStatus.stringValue = "已选择豆包直连；请粘贴火山方舟 API Key 后点「保存并测速」。"
        }
    }

    @objc private func saveAndTestDoubao() {
        let key = doubaoKeyField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let modelId = doubaoModelBox.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        settings.doubaoAPIKey = key
        if !modelId.isEmpty { settings.doubaoModelId = modelId }

        guard !settings.effectiveDoubaoAPIKey.isEmpty else {
            doubaoStatus.stringValue = "请先粘贴豆包 API Key（点击右侧按钮可直接打开火山方舟官网申请）。"
            return
        }

        // 保存 Key 后自动切为豆包直连并开启实时在线精译，省去手动多点一步
        settings.aiProvider = .doubao
        settings.liveOnlineAIEnabled = true
        doubaoStatus.stringValue = "正在连接豆包 API 并测速…"

        let testKey = settings.effectiveDoubaoAPIKey
        let testModel = settings.doubaoModelId
        let testURL = settings.doubaoBaseURL

        Task {
            let res = await DoubaoClient.testConnection(apiKey: testKey, modelId: testModel, baseURL: testURL)
            await MainActor.run {
                switch res {
                case .success(let info):
                    self.doubaoStatus.stringValue = "连接成功！实测耗时 \(info.latencyMs) 毫秒（View Diff → \(info.translation)）。已自动启用豆包极速翻译。"
                case .failure(let err):
                    if let aiErr = err as? AIError {
                        switch aiErr {
                        case .loginRequired:
                            self.doubaoStatus.stringValue = "API Key 无效或未填对，请去火山方舟「API Key 管理」重新复制粘贴。"
                        case .modelUnavailable:
                            self.doubaoStatus.stringValue = "模型未开通或 ID 有误：请在火山方舟控制台开通该模型，或直接粘贴你的 ep- 接入点 ID。"
                        case .timeout:
                            self.doubaoStatus.stringValue = "请求超时，请检查网络连接后重试。"
                        default:
                            self.doubaoStatus.stringValue = "连接失败：\(aiErr.localizedDescription)"
                        }
                    } else {
                        self.doubaoStatus.stringValue = "连接失败：\(err.localizedDescription)"
                    }
                }
            }
        }
    }

    @objc private func pasteDoubaoKeyFromClipboard() {
        let text = (NSPasteboard.general.string(forType: .string) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            doubaoStatus.stringValue = "剪贴板里目前没有文字，请先复制火山方舟的 API Key。"
            return
        }
        doubaoKeyField.stringValue = text
        doubaoStatus.stringValue = "已从剪贴板粘贴（共 \(text.count) 个字符），点击「保存并测速」即可验证。"
    }

    @objc private func openGuide() {
        if let url = Bundle.main.url(forResource: "豆包接入教程", withExtension: "html") { NSWorkspace.shared.open(url) }
    }
    @objc private func openDoubaoConsole() {
        if let url = URL(string: "https://console.volcengine.com/ark/region:ark+cn-beijing/apiKey") {
            _ = NSWorkspace.shared.open(url)
        }
    }

    @objc private func changeModel() { if let id = model.titleOfSelectedItem { settings.modelId = id } }
    @objc private func changeParallel() { settings.parallelGeneration = parallel.state == .on }
    @objc private func changeTheme() { settings.theme = theme.indexOfSelectedItem == 0 ? .refinedLight : .techDark }

    @objc func refreshModels() {
        status.stringValue = "正在读取 CodeBuddy 支持的模型…"
        Task {
            do {
                let data = try await CodeBuddyClient.run(executable: CodeBuddyClient.executable(), arguments: ["--help"], timeout: 10)
                let ids = AIContract.models(String(data: data, encoding: .utf8) ?? "")
                guard !ids.isEmpty else { throw AIError.malformedResponse }
                settings.models = ids
                status.stringValue = ids.contains(settings.modelId) ? "列表已更新。实际可用性以当前账号为准。" : "列表已更新；保存的模型不在当前列表中，请确认选择。"
                update()
            } catch { status.stringValue = "刷新失败，已保留原列表和选择。请检查组件后重试。" }
        }
    }

    @objc private func restoreModel() { settings.modelId = "hy3" }
    @objc private func setup() { onSetup?() }

    private func makeWindow() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 580, height: 660), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        self.window = window; window.title = "随手译 · 设置"; window.isReleasedWhenClosed = false
        let stack = NSStackView(); stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        window.contentView?.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: window.contentView!.leadingAnchor, constant: 26),
            stack.trailingAnchor.constraint(equalTo: window.contentView!.trailingAnchor, constant: -26),
            stack.topAnchor.constraint(equalTo: window.contentView!.topAnchor, constant: 22)
        ])

        // 1. 翻译引擎与豆包 API 直连区
        provider.addItems(withTitles: [AIProvider.doubao.title, AIProvider.codebuddy.title])
        provider.target = self; provider.action = #selector(changeProvider)
        doubaoKeyField.placeholderString = "粘贴火山方舟 API Key（仅存在本机）"
        doubaoModelBox.usesDataSource = false
        doubaoModelBox.completes = true
        doubaoModelBox.addItems(withObjectValues: DoubaoClient.recommendedModels)
        doubaoModelBox.placeholderString = "填模型名或 ep- 接入点 ID"

        for (label, control) in [("翻译引擎", provider as NSView), ("豆包 Key", doubaoKeyField), ("豆包模型", doubaoModelBox)] {
            let lbl = NSTextField(labelWithString: label)
            lbl.widthAnchor.constraint(equalToConstant: 82).isActive = true
            if label == "豆包 Key" {
                let pasteBtn = NSButton(title: "粘贴", target: self, action: #selector(pasteDoubaoKeyFromClipboard))
                let row = NSStackView(views: [lbl, control, pasteBtn]); row.spacing = 10; stack.addArrangedSubview(row)
                control.widthAnchor.constraint(equalToConstant: 310).isActive = true
            } else {
                let row = NSStackView(views: [lbl, control]); row.spacing = 14; stack.addArrangedSubview(row)
                control.widthAnchor.constraint(equalToConstant: 380).isActive = true
            }
        }

        let testBtn = NSButton(title: "保存并测速", target: self, action: #selector(saveAndTestDoubao))
        testBtn.bezelStyle = .rounded
        let consoleBtn = NSButton(title: "打开火山方舟官网获取 Key", target: self, action: #selector(openDoubaoConsole))
        stack.addArrangedSubview(NSStackView(views: [testBtn, consoleBtn]))
        doubaoStatus.maximumNumberOfLines = 3
        doubaoStatus.widthAnchor.constraint(equalToConstant: 520).isActive = true
        stack.addArrangedSubview(doubaoStatus)

        let sep = NSBox(); sep.boxType = .separator
        sep.widthAnchor.constraint(equalToConstant: 520).isActive = true
        stack.addArrangedSubview(sep)

        // 2. 外观、备用模型与快捷键
        model.target = self; model.action = #selector(changeModel)
        theme.addItems(withTitles: ["简洁精致", "深色科技"]); theme.target = self; theme.action = #selector(changeTheme)
        for (label, control) in [("备用模型", model as NSView), ("外观", theme)] {
            let lbl = NSTextField(labelWithString: label)
            lbl.widthAnchor.constraint(equalToConstant: 82).isActive = true
            let row = NSStackView(views: [lbl, control]); row.spacing = 14; stack.addArrangedSubview(row)
            control.widthAnchor.constraint(equalToConstant: 280).isActive = true
        }
        parallel.target = self; parallel.action = #selector(changeParallel); stack.addArrangedSubview(parallel)
        stack.addArrangedSubview(NSButton(title: "查看豆包接入教程", target: self, action: #selector(openGuide)))
        let refresh = NSButton(title: "刷新备用模型", target: self, action: #selector(refreshModels))
        let restore = NSButton(title: "恢复 HY3", target: self, action: #selector(restoreModel))
        stack.addArrangedSubview(NSStackView(views: [refresh, restore])); stack.addArrangedSubview(status)
        for mode in [TaskMode.translation, .explanation] {
            let label = NSTextField(labelWithString: mode == .translation ? "翻译快捷键" : "解释快捷键")
            let recorder = ShortcutRecorder(title: "点击设置（默认 ⌥" + (mode == .translation ? "D" : "E") + "）", target: nil, action: nil)
            recorder.target = recorder; recorder.action = #selector(ShortcutRecorder.begin)
            recorder.recorded = { [weak self] key, mods, _ in self?.onShortcut?(mode, key, mods) ?? false }
            stack.addArrangedSubview(NSStackView(views: [label, recorder]))
        }
        stack.addArrangedSubview(NSButton(title: "登录、组件与权限设置", target: self, action: #selector(setup)))
    }
}

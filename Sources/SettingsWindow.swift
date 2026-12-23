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
    private let connection = NSTextField(labelWithString: "")
    private let other = NSStackView()
    private let disclosure = NSButton()
    private let model = NSPopUpButton()
    private let theme = NSPopUpButton()
    private let parallel = NSButton(checkboxWithTitle: "同时生成翻译和解释（增加模型用量）", target: nil, action: nil)
    private let status = NSTextField(wrappingLabelWithString: "模型能否使用以当前账号权限和额度为准。")
    var onShortcut: ((TaskMode, UInt32, UInt32) -> Bool)?
    var onSetup: (() -> Void)?
    var onDoubao: (() -> Void)?
    var onPermissions: (() -> Void)?

    func show() {
        if window == nil { makeWindow() }
        update(); window?.center(); window?.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
    }

    func update() {
        guard window != nil else { return }
        let palette = settings.theme
        window?.appearance = palette.appearance; window?.backgroundColor = palette.background

        connection.stringValue = settings.aiProvider == .codebuddy ? "当前使用 CodeBuddy" : (settings.isDoubaoReady ? "当前使用豆包 · 已填写 Key" : "豆包 · 等待配置")

        model.removeAllItems()
        var ids = settings.models
        if !ids.contains(settings.modelId) { ids.insert(settings.modelId, at: 0) }
        model.addItems(withTitles: ids); model.selectItem(withTitle: settings.modelId)
        theme.selectItem(at: settings.theme == .refinedLight ? 0 : 1)
        parallel.state = settings.parallelGeneration ? .on : .off
    }

    @objc private func openDoubao() { window?.orderOut(nil); onDoubao?() }
    @objc private func toggleOther() {
        other.isHidden.toggle()
        disclosure.title = other.isHidden ? "▸ 其他接入方式" : "▾ 其他接入方式"
    }
    @objc private func chooseCodeBuddy() {
        onSetup?()
    }
    @objc private func permissions() { onPermissions?() }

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

    private func makeWindow() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 580, height: 650), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        self.window = window; window.title = "随手译 · 设置"; window.isReleasedWhenClosed = false
        let stack = NSStackView(); stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        window.contentView?.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: window.contentView!.leadingAnchor, constant: 26),
            stack.trailingAnchor.constraint(equalTo: window.contentView!.trailingAnchor, constant: -26),
            stack.topAnchor.constraint(equalTo: window.contentView!.topAnchor, constant: 22)
        ])

        let heading = NSTextField(labelWithString: "翻译服务")
        heading.font = .boldSystemFont(ofSize: 20)
        stack.addArrangedSubview(heading)
        stack.addArrangedSubview(connection)
        stack.addArrangedSubview(NSButton(title: "配置自己的豆包 API…", target: self, action: #selector(openDoubao)))
        let note = NSTextField(wrappingLabelWithString: "使用本人火山方舟账户与额度。")
        note.textColor = .secondaryLabelColor
        stack.addArrangedSubview(note)
        disclosure.title = "▸ 其他接入方式"; disclosure.bezelStyle = .inline
        disclosure.target = self; disclosure.action = #selector(toggleOther)
        stack.addArrangedSubview(disclosure)
        other.orientation = .vertical; other.alignment = .leading; other.spacing = 8
        model.target = self; model.action = #selector(changeModel)
        model.widthAnchor.constraint(equalToConstant: 280).isActive = true
        other.addArrangedSubview(NSButton(title: "选择 CodeBuddy 并登录", target: self, action: #selector(chooseCodeBuddy)))
        other.addArrangedSubview(NSStackView(views: [NSTextField(labelWithString: "CodeBuddy 模型"), model]))
        let refresh = NSButton(title: "刷新备用模型", target: self, action: #selector(refreshModels))
        let restore = NSButton(title: "恢复 HY3", target: self, action: #selector(restoreModel))
        other.addArrangedSubview(NSStackView(views: [refresh, restore]))
        status.widthAnchor.constraint(equalToConstant: 520).isActive = true
        other.addArrangedSubview(status)
        stack.addArrangedSubview(other); other.isHidden = true
        let sep = NSBox(); sep.boxType = .separator
        sep.widthAnchor.constraint(equalToConstant: 520).isActive = true
        stack.addArrangedSubview(sep)

        theme.addItems(withTitles: ["简洁精致", "深色科技"]); theme.target = self; theme.action = #selector(changeTheme)
        for (label, control) in [("外观", theme as NSView)] {
            let lbl = NSTextField(labelWithString: label)
            lbl.widthAnchor.constraint(equalToConstant: 82).isActive = true
            let row = NSStackView(views: [lbl, control]); row.spacing = 14; stack.addArrangedSubview(row)
            control.widthAnchor.constraint(equalToConstant: 280).isActive = true
        }
        parallel.target = self; parallel.action = #selector(changeParallel); stack.addArrangedSubview(parallel)
        for mode in [TaskMode.translation, .explanation] {
            let label = NSTextField(labelWithString: mode == .translation ? "翻译快捷键" : "解释快捷键")
            let recorder = ShortcutRecorder(title: "点击设置（默认 ⌥" + (mode == .translation ? "D" : "E") + "）", target: nil, action: nil)
            recorder.target = recorder; recorder.action = #selector(ShortcutRecorder.begin)
            recorder.recorded = { [weak self] key, mods, _ in self?.onShortcut?(mode, key, mods) ?? false }
            stack.addArrangedSubview(NSStackView(views: [label, recorder]))
        }
        stack.addArrangedSubview(NSButton(title: "Mac 权限设置", target: self, action: #selector(permissions)))
    }
}

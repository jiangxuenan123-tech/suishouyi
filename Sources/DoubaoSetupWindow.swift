import AppKit
import ApplicationServices

@MainActor final class DoubaoSetupWindow: NSObject, NSWindowDelegate {
    private let settings = AppSettings.shared
    private var window: NSWindow?
    private let content = NSStackView()
    private let progress = NSTextField(labelWithString: "")
    private let heading = NSTextField(labelWithString: "")
    private let key = NSSecureTextField()
    private let visibleKey = NSTextField()
    private let model = NSTextField()
    private let reveal = NSButton(checkboxWithTitle: "显示 Key", target: nil, action: nil)
    private let message = NSTextField(wrappingLabelWithString: "")
    private let screen = NSTextField(labelWithString: "")
    private let accessibility = NSTextField(labelWithString: "")
    private var step = 1
    private var checking = false
    var isVerifying: Bool { checking }
    private var verified = false
    private var result = ""
    private var activeKey: NSTextField { reveal.state == .on ? visibleKey : key }

    func show(edit: Bool = false, permissions: Bool = false) {
        if window == nil { makeWindow() }
        if !checking {
            if permissions && settings.isDoubaoReady {
                verified = true; result = "当前豆包配置已保存。"; step = 3
            } else if edit || (verified && !window!.isVisible) {
                verified = false; step = 2
            }
            render()
        }
        window?.center(); window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool { !checking }

    private func makeWindow() {
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 590, height: 510), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        win.title = "随手译 · 豆包接入"; win.isReleasedWhenClosed = false; win.delegate = self
        window = win
        key.stringValue = settings.effectiveDoubaoAPIKey
        key.widthAnchor.constraint(equalToConstant: 430).isActive = true
        visibleKey.widthAnchor.constraint(equalToConstant: 430).isActive = true
        key.placeholderString = "从火山方舟复制的 API Key"
        visibleKey.placeholderString = key.placeholderString
        model.stringValue = settings.doubaoModelId
        model.placeholderString = "模型 ID 或 ep- 接入点 ID"
        model.widthAnchor.constraint(equalToConstant: 534).isActive = true
        message.widthAnchor.constraint(equalToConstant: 534).isActive = true
        reveal.target = self; reveal.action = #selector(toggleKey)
        progress.font = .systemFont(ofSize: 13, weight: .medium); progress.textColor = .secondaryLabelColor
        heading.font = .boldSystemFont(ofSize: 25)
        let layout = NSStackView(views: [progress, heading, content]); layout.orientation = .vertical; layout.alignment = .leading; layout.spacing = 18
        content.orientation = .vertical; content.alignment = .leading; content.spacing = 13
        layout.translatesAutoresizingMaskIntoConstraints = false
        win.contentView!.addSubview(layout)
        NSLayoutConstraint.activate([
            layout.leadingAnchor.constraint(equalTo: win.contentView!.leadingAnchor, constant: 28),
            layout.trailingAnchor.constraint(equalTo: win.contentView!.trailingAnchor, constant: -28),
            layout.topAnchor.constraint(equalTo: win.contentView!.topAnchor, constant: 28),
            content.widthAnchor.constraint(equalTo: layout.widthAnchor)
        ])
        NotificationCenter.default.addObserver(self, selector: #selector(updatePermissions), name: NSApplication.didBecomeActiveNotification, object: nil)
    }

    private func label(_ text: String) -> NSTextField {
        let field = NSTextField(wrappingLabelWithString: text)
        field.font = .systemFont(ofSize: 14)
        field.widthAnchor.constraint(equalToConstant: 534).isActive = true
        return field
    }
    private func button(_ title: String, _ action: Selector, primary: Bool = false) -> NSButton {
        let control = NSButton(title: title, target: self, action: action)
        control.bezelStyle = .rounded
        if primary { control.keyEquivalent = "\r" }
        control.isEnabled = !checking
        return control
    }
    private func actions(_ buttons: [NSButton]) { content.addArrangedSubview(NSStackView(views: buttons)) }
    private func render() {
        window?.makeFirstResponder(nil)
        for view in content.arrangedSubviews { content.removeArrangedSubview(view); view.removeFromSuperview() }
        progress.stringValue = "第 \(step) 步 / 3     准备账号  →  填写凭据  →  验证并使用"
        switch step {
        case 1:
            heading.stringValue = "准备自己的火山方舟账号"
            content.addArrangedSubview(label("随手译通过豆包提供翻译。每位使用者使用自己的账号，调用费用由本人的火山方舟账户承担。"))
            content.addArrangedSubview(label("① 登录火山方舟，按官方要求完成实名和服务开通。\n② 开通要使用的豆包文本模型，复制模型 ID 或推理接入点 ID。\n③ 在 API Key 管理中创建并复制自己的 API Key。"))
            actions([button("打开火山方舟", #selector(openConsole)), button("查看随包教程", #selector(openGuide))])
            actions([button("下一步", #selector(next), primary: true), button("稍后设置", #selector(later))])
        case 2:
            heading.stringValue = "填写两个信息"
            content.addArrangedSubview(label("API Key · 在火山方舟的 API Key 管理中复制，用于验证你的账号。"))
            let paste = button("粘贴", #selector(pasteKey))
            let inputs = NSStackView(views: [key, visibleKey]); inputs.orientation = .vertical; inputs.spacing = 0
            key.isHidden = reveal.state == .on; visibleKey.isHidden = reveal.state != .on
            inputs.widthAnchor.constraint(equalToConstant: 430).isActive = true
            content.addArrangedSubview(NSStackView(views: [inputs, paste])); content.addArrangedSubview(reveal)
            content.addArrangedSubview(label("模型 ID · 从已开通模型或推理接入点复制；预填值需要与你的账号权限一致。"))
            content.addArrangedSubview(model)
            actions([button("上一步", #selector(back)), button("下一步", #selector(next), primary: true), button("稍后设置", #selector(later))])
        default:
            heading.stringValue = verified ? "可以开始使用了" : "验证豆包连接"
            if verified {
                content.addArrangedSubview(label(result))
                content.addArrangedSubview(label("选中文字后按 Option+D 翻译，Option+E 解释；没有选中文字时可框选截图。以上为默认快捷键，可在设置中修改。"))
                content.addArrangedSubview(label("完成下面两项 Mac 授权，即可使用框选和选中文字功能。"))
                content.addArrangedSubview(screen); actions([button("允许屏幕录制", #selector(allowScreen))])
                content.addArrangedSubview(accessibility); actions([button("允许辅助功能", #selector(allowAccessibility))])
                content.addArrangedSubview(label("授权后返回本窗口查看状态。如系统提示重新启动应用，请退出后再打开随手译。在线 AI 精译可在菜单中单独开启，使用本人额度。"))
                actions([button("刷新权限状态", #selector(updatePermissions)), button("完成", #selector(later), primary: true)])
                updatePermissions()
            } else {
                content.addArrangedSubview(label("确认模型 ID：\(model.stringValue)"))
                content.addArrangedSubview(label("验证会向豆包发送一次简短的翻译请求，使用你的账户额度。成功后保存并切换到豆包。"))
                message.stringValue = result
                content.addArrangedSubview(message)
                actions([button("返回修改", #selector(back)), button(checking ? "正在验证…" : "验证并保存", #selector(verify), primary: true), button("稍后设置", #selector(later))])
            }
        }
    }
    @objc private func next() {
        window?.makeFirstResponder(nil)
        if step == 2 && (activeKey.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
            let alert = NSAlert(); alert.messageText = "请填写 API Key 和模型 ID"; alert.runModal(); return
        }
        step += 1; result = ""; render()
    }
    @objc private func back() { step -= 1; render() }
    @objc private func later() { window?.makeFirstResponder(nil); window?.orderOut(nil) }
    @objc private func toggleKey() {
        window?.makeFirstResponder(nil)
        if reveal.state == .on { visibleKey.stringValue = key.stringValue; key.isHidden = true; visibleKey.isHidden = false }
        else { key.stringValue = visibleKey.stringValue; visibleKey.stringValue = ""; visibleKey.isHidden = true; key.isHidden = false }
    }
    @objc private func pasteKey() {
        window?.makeFirstResponder(nil)
        if let text = NSPasteboard.general.string(forType: .string), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { activeKey.stringValue = text.trimmingCharacters(in: .whitespacesAndNewlines) }
    }
    @objc private func openGuide() {
        if let url = Bundle.main.url(forResource: "豆包接入教程", withExtension: "html") { NSWorkspace.shared.open(url) }
    }
    @objc private func openConsole() { NSWorkspace.shared.open(URL(string: "https://console.volcengine.com/ark/")!) }
    @objc private func verify() {
        guard !checking else { return }
        let candidateKey = activeKey.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidateModel = model.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        checking = true; result = "正在连接火山方舟，请稍候…"; render()
        Task {
            let response = await DoubaoClient.testConnection(apiKey: candidateKey, modelId: candidateModel, baseURL: settings.doubaoBaseURL)
            checking = false
            switch response {
            case .success(let info):
                settings.saveVerifiedDoubao(key: candidateKey, model: candidateModel)
                verified = true; result = "连接成功 · \(info.latencyMs) 毫秒。豆包配置已保存。"
            case .failure(let error):
                switch error as? AIError {
                case .loginRequired: result = "API Key 验证失败。请在火山方舟重新复制有效 Key，返回修改。"
                case .modelUnavailable: result = "模型或额度不可用。请在火山方舟确认模型已开通、ID 正确且额度充足，再返回修改或重试。"
                case .timeout, .network: result = "连接失败或超时。请确认本机可以访问火山方舟后重试。"
                default: result = "验证失败。请确认模型返回正常，稍后重试。"
                }
                result += "\n原有配置已保留。"
            }
            render()
        }
    }
    @objc private func updatePermissions() {
        screen.stringValue = "屏幕录制 · " + (CGPreflightScreenCaptureAccess() ? "已授权" : "待授权，用于截图与实时翻译")
        accessibility.stringValue = "辅助功能 · " + (AXIsProcessTrusted() ? "已授权" : "待授权，用于读取选中文字")
    }
    @objc private func allowScreen() {
        _ = CGRequestScreenCaptureAccess()
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
    }
    @objc private func allowAccessibility() {
        _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }
}

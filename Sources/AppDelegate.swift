import AppKit
import ApplicationServices

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private var hotKeys: [String: HotKeyManager] = [:]
    private var liveToggleHotKey: HotKeyManager?
    private let panel = ResultPanel()
    private let settingsWindow = SettingsWindow()
    private let setup = SetupCoordinator()
    private let doubaoSetup = DoubaoSetupWindow()
    private let settings = AppSettings.shared
    private let liveCapture = LiveCaptureEngine()
    private let liveOverlay = LiveOverlayController()
    private let regionOverlay = RegionOverlayController()
    private var offlinePackMissing = false
    private var activeTask: Task<Void, Never>?
    private var generations: [String: Task<Void, Never>] = [:]
    private var failures: [String: Error] = [:]
    private var requestModels: [String: String] = [:]
    private var revision = 0
    private var displayedResult = false
    private var selectedMode = false
    private var currentMode: TaskMode = .translation
    private var original = ""
    private var results: [String: AIResult] = [:]
    private var sourceApp: NSRunningApplication?
    private var activationObserver: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.title = "译"
        statusItem.button?.toolTip = "随手译 · 翻译与解释"
        installStandardEditMenu()
        sourceApp = NSWorkspace.shared.frontmostApplication
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication, app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
            Task { @MainActor [weak self] in
                self?.sourceApp = app
                self?.liveCapture.handleFrontmostAppChanged()
                self?.regionOverlay.handleFrontmostAppChanged(to: app)
                self?.updateMenu()
            }
        }
        liveCapture.onFrame = { [weak self] frame in self?.liveOverlay.apply(frame: frame) }
        liveCapture.onClear = { [weak self] gen in self?.liveOverlay.clear(generation: gen) }
        liveCapture.onStateChange = { [weak self] state in self?.updateLiveStatusIndicator(state) }
        liveCapture.onTemporaryHideChanged = { [weak self] hidden in self?.liveOverlay.setTemporarilyHidden(hidden) }
        liveCapture.onPermissionNeeded = { [weak self] in self?.openPermissions() }
        liveOverlay.onOfflinePackMissingChanged = { [weak self] missing in
            self?.offlinePackMissing = missing
            self?.updateMenu()
        }
        // 全局一键开关实时翻译：Control + Option + L（keyCode 37, modifiers 0x1800）
        liveToggleHotKey = HotKeyManager(keyCode: 37, modifiers: 0x1800, id: 3, callback: { [weak self] in
            self?.toggleLiveTranslation()
        })
        panel.onMode = { [weak self] mode in self?.switchMode(mode) }
        panel.onClose = { [weak self] in self?.cancelGeneration() }
        panel.onCancel = { [weak self] in self?.cancelGeneration(); self?.panel.hidePanel() }
        settingsWindow.onSetup = { [weak self] in
            guard let self else { return }
            if self.doubaoSetup.isVerifying { self.doubaoSetup.show(); return }
            self.settings.aiProvider = .codebuddy
            self.setup.show()
        }
        settingsWindow.onDoubao = { [weak self] in self?.doubaoSetup.show(edit: self?.settings.isDoubaoReady == true) }
        settingsWindow.onPermissions = { [weak self] in self?.openPermissions() }
        settingsWindow.onShortcut = { [weak self] mode, key, modifiers in self?.changeShortcut(mode, key: key, modifiers: modifiers) ?? false }
        settings.changed = { [weak self] in self?.panel.updateSettings(); self?.settingsWindow.update(); self?.updateMenu() }
        for mode in [TaskMode.translation, .explanation] {
            let shortcut = settings.shortcut(mode)
            if !changeShortcut(mode, key: shortcut.key, modifiers: shortcut.modifiers) {
                panel.showError("快捷键被其他软件占用。菜单入口仍可使用，请在设置中更换快捷键。", actionTitle: "设置快捷键")
                panel.onAction = { [weak self] in self?.settingsWindow.show() }
            }
        }
        updateMenu()
        if settings.aiProvider == .codebuddy { settingsWindow.refreshModels() }
        ScreenOCR.warmUpAccurateModelInBackground()
        if settings.aiProvider == .doubao && !settings.isDoubaoReady {
            doubaoSetup.show()
        } else if settings.aiProvider == .codebuddy && !UserDefaults.standard.bool(forKey: "setupShownV110") {
            UserDefaults.standard.set(true, forKey: "setupShownV110")
            setup.show()
        }
    }
    private func changeShortcut(_ mode: TaskMode, key: UInt32, modifiers: UInt32) -> Bool {
        let old = settings.shortcut(mode)
        if hotKeys[mode.rawValue] != nil, old.key == key, old.modifiers == modifiers { return true }
        guard let registered = HotKeyManager(keyCode: key, modifiers: modifiers, id: mode == .translation ? 1 : 2, callback: { [weak self] in self?.start(mode) }) else { return false }
        hotKeys[mode.rawValue] = registered
        settings.saveShortcut(mode, key: key, modifiers: modifiers)
        return true
    }
    private func updateMenu() {
        let menu = NSMenu()
        func add(_ title: String, _ action: Selector) { let item = NSMenuItem(title: title, action: action, keyEquivalent: ""); item.target = self; menu.addItem(item) }

        // 实时界面翻译独立区块
        let liveToggleTitle = liveCapture.isRunning ? "实时界面翻译：已开启（⌃⌥L）" : "开启实时界面翻译（⌃⌥L）"
        let liveToggleItem = NSMenuItem(title: liveToggleTitle, action: #selector(toggleLiveTranslation), keyEquivalent: "")
        liveToggleItem.target = self
        liveToggleItem.state = liveCapture.isRunning ? .on : .off
        menu.addItem(liveToggleItem)

        switch liveCapture.runtimeState {
        case .active(let appName):
            let aiEngineName = settings.isDoubaoReady ? "豆包直连" : "在线AI"
            let modeDesc: String
            switch (offlinePackMissing, settings.liveOnlineAIEnabled) {
            case (false, true): modeDesc = "本机离线+\(aiEngineName)"
            case (true, true): modeDesc = "高频词典+\(aiEngineName)"
            case (false, false): modeDesc = "词典+本机离线"
            case (true, false): modeDesc = "仅高频词典"
            }
            let status = NSMenuItem(title: "  状态：正在翻译 \(appName)（\(modeDesc)）", action: nil, keyEquivalent: "")
            status.isEnabled = false
            menu.addItem(status)
        case .sleeping(let appName):
            let status = NSMenuItem(title: "  状态：\(appName) 已自动休眠（省电）", action: nil, keyEquivalent: "")
            status.isEnabled = false
            menu.addItem(status)
        case .off:
            break
        }

        let onlineToggle = NSMenuItem(title: "在线 AI 精译（消耗本人额度）", action: #selector(toggleLiveOnlineAI), keyEquivalent: "")
        onlineToggle.target = self
        onlineToggle.state = settings.liveOnlineAIEnabled ? .on : .off
        menu.addItem(onlineToggle)

        if offlinePackMissing {
            add("下载本机离线语言包（英文→中文）…", #selector(openTranslationLanguageSettings))
        }

        if let currentApp = sourceApp, let appName = currentApp.localizedName {
            let enabled = settings.isLiveAppEnabled(bundleID: currentApp.bundleIdentifier, appName: appName)
            let appToggle = NSMenuItem(title: "在「\(appName)」启用实时翻译", action: #selector(toggleLiveForCurrentApp), keyEquivalent: "")
            appToggle.target = self
            appToggle.state = enabled ? .on : .off
            menu.addItem(appToggle)
        }

        let peekEntry = NSMenuItem(title: "按住看原文键（当前：\(settings.peekOriginalKey.title)）", action: nil, keyEquivalent: "")
        let peekMenu = NSMenu()
        for key in [PeekOriginalKey.option, .control] {
            let item = NSMenuItem(title: key.title, action: #selector(selectPeekKey(_:)), keyEquivalent: "")
            item.representedObject = key.rawValue
            item.target = self
            item.state = settings.peekOriginalKey == key ? .on : .off
            peekMenu.addItem(item)
        }
        peekEntry.submenu = peekMenu
        menu.addItem(peekEntry)
        add("编辑自定义词典与忽略词…", #selector(openLiveDictionaryFile))

        menu.addItem(.separator())
        add("框选区域原位翻译（⌥D 无选区时自动触发）", #selector(regionTranslateAction))
        add("翻译选中文字或框选截图", #selector(translateAction))
        add("解释选中文字或框选截图", #selector(explainAction))
        menu.addItem(.separator())
        if settings.aiProvider == .codebuddy || settings.isDoubaoReady {
            let engineLabel = settings.isDoubaoReady ? "豆包模型" : "CodeBuddy 模型"
            let modelEntry = NSMenuItem(title: "\(engineLabel)（当前：\(settings.activeModelId)）", action: nil, keyEquivalent: "")
            let models = NSMenu()
            for id in settings.activeModels {
                let item = NSMenuItem(title: id, action: #selector(selectModel(_:)), keyEquivalent: "")
                item.representedObject = id; item.target = self; item.state = id == settings.activeModelId ? .on : .off; models.addItem(item)
            }
            if settings.aiProvider == .codebuddy {
                models.addItem(.separator())
                let refresh = NSMenuItem(title: "刷新模型列表", action: #selector(refreshModels), keyEquivalent: ""); refresh.target = self; models.addItem(refresh)
                let restore = NSMenuItem(title: "恢复 HY3", action: #selector(restoreModel), keyEquivalent: ""); restore.target = self; models.addItem(restore)
            }
            modelEntry.submenu = models; menu.addItem(modelEntry)
        }
        add("配置豆包 API…", #selector(openDoubao))
        add("设置 · 外观与快捷键", #selector(openSettings))
        add("使用准备 · 登录与授权", #selector(openSetup))
        menu.addItem(.separator())
        add("退出随手译", #selector(quit))
        statusItem.menu = menu
    }
    @objc private func toggleLiveTranslation() {
        if liveCapture.isRunning {
            liveCapture.stop()
            liveOverlay.clear()
        } else {
            liveCapture.start()
        }
        updateMenu()
    }
    @objc private func toggleLiveForCurrentApp() {
        guard let currentApp = sourceApp else { return }
        let nowEnabled = settings.isLiveAppEnabled(bundleID: currentApp.bundleIdentifier, appName: currentApp.localizedName)
        settings.setLiveAppEnabled(!nowEnabled, bundleID: currentApp.bundleIdentifier, appName: currentApp.localizedName)
        liveCapture.handleFrontmostAppChanged()
        updateMenu()
    }
    @objc private func toggleLiveOnlineAI() {
        let next = !settings.liveOnlineAIEnabled
        settings.liveOnlineAIEnabled = next
        if next {
            liveCapture.handleFrontmostAppChanged()
        } else {
            liveOverlay.cancelOnlineRefinement()
        }
        updateMenu()
    }
    @objc private func selectPeekKey(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let key = PeekOriginalKey(rawValue: raw) {
            settings.peekOriginalKey = key
        }
    }
    @objc private func openTranslationLanguageSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Localization-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }
    @objc private func openLiveDictionaryFile() {
        Task {
            let url = LiveTranslationService.shared.store.fileURL
            let dir = url.deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            if !FileManager.default.fileExists(atPath: url.path) {
                let sample = "{\n  \"cache\": {},\n  \"custom\": {\n    \"view diff\": \"查看改动\"\n  },\n  \"ignored\": []\n}\n"
                try? sample.write(to: url, atomically: true, encoding: .utf8)
            }
            await MainActor.run {
                _ = NSWorkspace.shared.open(url)
            }
        }
    }
    private func updateLiveStatusIndicator(_ state: LiveRuntimeState) {
        switch state {
        case .off:
            statusItem.button?.title = "译"
            statusItem.button?.toolTip = "随手译 · 翻译与解释"
        case .active(let appName):
            statusItem.button?.title = "译●"
            statusItem.button?.toolTip = "随手译 · 实时翻译运行中（\(appName)）"
        case .sleeping(let appName):
            statusItem.button?.title = "译○"
            statusItem.button?.toolTip = "随手译 · 实时翻译在 \(appName) 已自动休眠"
        }
        updateMenu()
    }
    @objc private func regionTranslateAction() {
        panel.hidePanel()
        regionOverlay.startInteractiveRegionTranslation(sourceApp: sourceApp) { [weak self] in
            self?.openPermissions()
        }
    }
    @objc private func translateAction() { start(.translation) }
    @objc private func explainAction() { start(.explanation) }
    @objc private func openDoubao() { doubaoSetup.show(edit: settings.isDoubaoReady) }
    @objc private func openSettings() { settingsWindow.show() }
    @objc private func openSetup() {
        if settings.aiProvider == .doubao { doubaoSetup.show(permissions: settings.isDoubaoReady) } else { setup.show() }
    }
    private func openPermissions() {
        if settings.isDoubaoReady { doubaoSetup.show(permissions: true) } else { setup.show() }
    }
    @objc private func refreshModels() { settingsWindow.refreshModels() }
    @objc private func restoreModel() { settings.modelId = "hy3" }
    @objc private func selectModel(_ sender: NSMenuItem) { if let id = sender.representedObject as? String { settings.selectActiveModel(id) } }
    @objc private func quit() { liveCapture.stop(); liveOverlay.clear(); regionOverlay.dismiss(); cancelGeneration(); NSApp.terminate(nil) }

    /// 菜单栏应用必须补齐标准 Edit 主菜单，窗口内的输入框才能响应 ⌘V 粘贴 / ⌘C 复制 / ⌘A 全选
    private func installStandardEditMenu() {
        let mainMenu = NSMenu()
        let appItem = NSMenuItem()
        mainMenu.addItem(appItem)
        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "编辑")
        editMenu.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "重做", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "复制", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu
        mainMenu.addItem(editItem)
        NSApp.mainMenu = mainMenu
    }
    private func cancelGeneration() {
        revision += 1
        activeTask?.cancel(); activeTask = nil
        for task in generations.values { task.cancel() }
        generations.removeAll()
    }
    private func switchMode(_ mode: TaskMode) {
        guard activeTask == nil else { panel.setMode(currentMode); panel.showBusy(); return }
        selectedMode = true; currentMode = mode
        if let result = results[mode.rawValue] { panel.showResult(result) }
        else if generations[mode.rawValue] != nil { panel.showLoading(original: original, mode: mode, modelId: requestModels[mode.rawValue]) }
        else if let error = failures[mode.rawValue] { showFailure(error, mode: mode) }
        else { start(mode, reuse: !original.isEmpty) }
    }
    private func start(_ mode: TaskMode, reuse: Bool = false) {
        if settings.aiProvider == .doubao && !settings.isDoubaoReady { doubaoSetup.show(); return }
        guard activeTask == nil else { panel.showBusy(); return }
        if reuse && !original.isEmpty {
            currentMode = mode
            if let result = results[mode.rawValue] { panel.showResult(result); return }
            if generations[mode.rawValue] != nil { panel.showLoading(original: original, mode: mode, modelId: requestModels[mode.rawValue]); return }
            generate(mode, modelId: settings.activeModelId, revision: revision)
            return
        }
        if !generations.isEmpty && !displayedResult { panel.showBusy(); return }
        cancelGeneration()
        let version = revision, modelId = settings.activeModelId, both = settings.parallelGeneration
        let app = sourceApp
        currentMode = mode; original = ""; results.removeAll(); failures.removeAll(); requestModels.removeAll()
        displayedResult = false; selectedMode = false
        activeTask = Task { [self] in
            defer { if revision == version { activeTask = nil } }
            do {
                panel.showLoading(original: "", mode: mode, message: "正在获取选中文字…", modelId: modelId)
                if let selected = await SelectionReader.readSelectedText(from: app) {
                    try Task.checkCancellation(); original = selected
                } else {
                    try Task.checkCancellation(); panel.hidePanel()
                    // 翻译模式在未选中文字时（如按 Option+D），直接进入“手动区域原位覆盖翻译”
                    if mode == .translation {
                        regionOverlay.startInteractiveRegionTranslation(sourceApp: app) { [weak self] in
                            self?.openPermissions()
                        }
                        return
                    }
                    guard let image = try await ScreenOCR.captureInteractiveSelection() else { return }
                    try Task.checkCancellation()
                    panel.showLoading(original: "", mode: mode, message: "正在识别截图中的文字…", modelId: modelId)
                    let text = try await ScreenOCR.recognizeText(in: image)
                    try Task.checkCancellation(); original = text
                }
                guard !original.trimmed.isEmpty else { throw InputError.noText }
                generate(mode, modelId: modelId, revision: version)
                if both { generate(mode == .translation ? .explanation : .translation, modelId: modelId, revision: version) }
            } catch is CancellationError { if revision == version { panel.hidePanel() } }
            catch { if revision == version { showFailure(error, mode: mode) } }
        }
    }
    private func generate(_ mode: TaskMode, modelId: String, revision version: Int) {
        guard generations[mode.rawValue] == nil else { return }
        let text = original
        failures.removeValue(forKey: mode.rawValue); requestModels[mode.rawValue] = modelId
        if mode == currentMode { panel.showLoading(original: text, mode: mode, modelId: modelId) }
        generations[mode.rawValue] = Task { [self] in
            let slow = Task { try? await Task.sleep(nanoseconds: 8_000_000_000); if !Task.isCancelled && revision == version && currentMode == mode { panel.showSlow() } }
            defer { slow.cancel(); if revision == version { generations.removeValue(forKey: mode.rawValue) } }
            do {
                let result = try await Translator.shared.process(text, mode: mode, modelId: modelId)
                try Task.checkCancellation()
                guard revision == version else { return }
                results[mode.rawValue] = result
                if mode == currentMode || (!displayedResult && !selectedMode) {
                    currentMode = mode; displayedResult = true; panel.showResult(result)
                }
            } catch is CancellationError { }
            catch {
                guard revision == version && !Task.isCancelled else { return }
                failures[mode.rawValue] = error
                if mode == currentMode { showFailure(error, mode: mode) }
            }
        }
    }
    private func showFailure(_ error: Error, mode: TaskMode) {
        panel.setMode(mode)
        var title = "重试"
        let retry: @MainActor () -> Void = { [weak self] in guard let self else { return }; self.start(mode, reuse: !self.original.isEmpty) }
        var action = retry
        func recover(_ message: String, operation: @escaping @MainActor () -> Void) -> @MainActor () -> Void {
            { [weak self] in
                operation()
                self?.panel.onAction = retry
                self?.panel.showError(message, original: self?.original ?? "", actionTitle: "重试")
            }
        }
        if let error = error as? AIError {
            switch error {
            case .missingCLI: title = "自动准备组件"; action = recover("准备组件完成后，点击重试继续处理原文。") { [weak self] in self?.openSetup() }
            case .loginRequired:
                if settings.aiProvider == .doubao {
                    title = "设置豆包 API"; action = recover("请在设置中检查自己的 API Key，再重试。") { [weak self] in self?.doubaoSetup.show(edit: true) }
                } else {
                    title = "重新登录"; action = recover("完成登录后，点击重试继续处理原文。") { [weak self] in self?.setup.login() }
                }
            case .modelUnavailable: title = "切换模型"; action = recover("配置可用模型后，点击重试继续处理原文。") { [weak self] in
                guard let self else { return }
                if self.settings.aiProvider == .doubao { self.doubaoSetup.show(edit: true) } else { self.settingsWindow.show() }
            }
            default: break
            }
        }
        if let input = error as? InputError {
            switch input {
            case .screenPermission: title = "前往权限设置"; action = { [weak self] in self?.openPermissions() }
            default: title = "重新框选"; action = { [weak self] in self?.start(mode) }
            }
        }
        panel.onAction = action
        panel.showError(error.localizedDescription, original: original, actionTitle: title)
    }
}

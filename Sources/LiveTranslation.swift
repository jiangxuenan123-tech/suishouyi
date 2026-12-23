import Foundation
import Translation

enum LiveTextFilter {
    private static let codeFileExtensions: Set<String> = [
        "swift", "ts", "tsx", "js", "jsx", "mjs", "cjs", "py", "json", "yaml", "yml",
        "md", "html", "css", "scss", "sh", "zsh", "bash", "go", "rs", "java", "kt",
        "c", "cpp", "h", "hpp", "rb", "php", "sql", "xml", "toml", "ini", "env",
        "mp4", "mov", "webm", "png", "jpg", "jpeg", "gif", "svg", "pdf", "zip", "pkg", "app"
    ]

    private static let commandPrefixes: [String] = [
        "$ ", "git ", "npm ", "npx ", "pnpm ", "yarn ", "brew ", "curl ", "wget ",
        "bash ", "sh ", "zsh ", "python ", "python3 ", "node ", "swift ", "swiftc ",
        "cd ", "ls ", "rm ", "cp ", "mv ", "mkdir ", "cat ", "grep ", "rg ", "sudo ", "docker ", "kubectl "
    ]

    /// 清理 OCR 首尾偶尔粘连的小图标符号（如云朵 ☁、圆点、箭头、右侧孤立角标），避免整行有效英文被误杀
    static func cleanRecognizedText(_ rawText: String) -> String {
        var s = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        // 仅当文本主体不含汉字时，剥离首尾紧邻的零星非 ASCII 图标字符（如 ☁、•、› 等）
        if s.range(of: #"[\u{4E00}-\u{9FFF}]"#, options: .regularExpression) == nil {
            let iconChars = CharacterSet(charactersIn: "☁☀★☆•·›‹»«→←↑↓✓✔✕✖⚙✎📁📄🔒🔓🌐⚡✨🔥📌📎➕➖")
            s = s.trimmingCharacters(in: iconChars).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return s
    }

    /// 判断文本是否应跳过实时翻译（防“全屏创可贴”+ 保护代码/命令/时间码/敏感 Token）
    static func shouldSkip(_ rawText: String) -> Bool {
        let text = cleanRecognizedText(rawText)
        guard !text.isEmpty else { return true }

        // 1. 已包含中文字符，不重复覆盖
        if text.range(of: #"[\u{4E00}-\u{9FFF}]"#, options: .regularExpression) != nil {
            return true
        }

        // 1b. 包含汉字误识产生的非 ASCII 重音/货币/乱码字符（如 É, ¥, ©, ®, ¡, ¿ 等），直接拦截
        for scalar in text.unicodeScalars {
            if scalar.value > 127 {
                // 仅允许极少数常见英文排版标点（破折号、弯引号、省略号、中点）
                let allowedPunct: Set<UInt32> = [0x2013, 0x2014, 0x2018, 0x2019, 0x201C, 0x201D, 0x2026, 0x00B7]
                if !allowedPunct.contains(scalar.value) {
                    return true
                }
            }
        }

        // 2. 必须至少包含 2 个英文字母，且字母占比不能过低（拦截 "[] fr 4 q"、"TX*kT-"、"LO (J >" 等乱码碎片）
        let asciiLetters = text.unicodeScalars.filter { ($0.value >= 65 && $0.value <= 90) || ($0.value >= 97 && $0.value <= 122) }.count
        guard asciiLetters >= 2 else { return true }
        let nonSpaceCount = max(1, text.unicodeScalars.filter { !$0.properties.isWhitespace }.count)
        let strangeSymbols = text.unicodeScalars.filter { "*$@^~`\\|{}[]<>\"=¥".unicodeScalars.contains($0) }.count
        if strangeSymbols > 0 && Double(strangeSymbols) / Double(nonSpaceCount) >= 0.08 {
            return true
        }
        if Double(asciiLetters) / Double(nonSpaceCount) < 0.55 {
            return true
        }

        // 2b. 若不在种子词典里，至少应包含一个像样子的连续英文词（>=3 字母且含元音 a/e/i/o/u/y）
        if LiveSeedDictionary.lookup(text) == nil {
            let words = text.components(separatedBy: CharacterSet.letters.inverted).filter { !$0.isEmpty }
            let hasValidWord = words.contains { word in
                guard word.count >= 3 else { return false }
                let low = word.lowercased()
                return low.contains(where: { "aeiouy".contains($0) })
            }
            if !hasValidWord {
                return true
            }
        }

        // 3. 快捷键徽标（如 ⌘K, ⇧⌘P, Ctrl+C, Alt+F4）
        if text.range(of: #"^[⌘⌥⌃⇧]+[A-Za-z0-9\+\-]*$"#, options: .regularExpression) != nil { return true }
        if text.range(of: #"^(Ctrl|Cmd|Alt|Opt|Shift)(\s*\+\s*[A-Za-z0-9]+)+$"#, options: [.regularExpression, .caseInsensitive]) != nil { return true }

        // 4. 视频/媒体与界面计数/相对时间参数：00:05、16:9、1080p、24fps、3m ago、15h、139.3k、+2 -2
        if text.range(of: #"^\d+:\d+(:\d+)?$"#, options: .regularExpression) != nil { return true }
        if text.range(of: #"^\d+(\.\d+)?\s*(p|k|m|h|d|w|fps|hz|ms|s|px|pt|mb|gb|kb|x|%|toks?|tokens?)$"#, options: [.regularExpression, .caseInsensitive]) != nil { return true }
        if text.range(of: #"^\d+\s*(s|m|min|mins|h|hr|hrs|d|w|mo|yr)\s+ago$"#, options: [.regularExpression, .caseInsensitive]) != nil { return true }
        if text.range(of: #"^[\+\-]\d+(\s+[\+\-]\d+)?$"#, options: .regularExpression) != nil { return true }

        // 5. 网址、邮箱、本地路径
        let lower = text.lowercased()
        if lower.contains("http://") || lower.contains("https://") || lower.hasPrefix("www.") { return true }
        if text.hasPrefix("/") || text.hasPrefix("~/") || text.hasPrefix("./") || text.hasPrefix("../") { return true }
        if text.range(of: #"^[^\s@]+@[^\s@]+\.[^\s@]+$"#, options: .regularExpression) != nil { return true }

        // 6. 命令行语句
        if commandPrefixes.contains(where: { lower.hasPrefix($0) }) { return true }

        // 7. 单一文件名或代码标识符（如 AppDelegate.swift、snake_case、camelCase、CONSTANT_NAME）
        if !text.contains(" ") {
            if let dotIdx = text.lastIndex(of: ".") {
                let ext = String(text[text.index(after: dotIdx)...]).lowercased()
                if codeFileExtensions.contains(ext) { return true }
            }
            if text.contains("_") || text.contains("::") || text.contains("->") || text.contains("()") { return true }
            if text.range(of: #"^[a-z]+[A-Z][A-Za-z0-9]*$"#, options: .regularExpression) != nil { return true }
        }

        // 8. 敏感密钥与 Token 兜底跳过
        if containsSecretToken(text) { return true }

        return false
    }

    /// 二次质检：译文必须包含真实简体中文且不夹带 OCR 乱码符号，否则坚决不贴片覆盖
    static func isAcceptableTranslation(_ translated: String, original: String) -> Bool {
        let t = translated.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return false }
        if t.caseInsensitiveCompare(original.trimmingCharacters(in: .whitespacesAndNewlines)) == .orderedSame {
            return false
        }
        // 译文里必须至少包含 1 个中文汉字
        guard t.range(of: #"[\u{4E00}-\u{9FFF}]"#, options: .regularExpression) != nil else {
            return false
        }
        // 译文里不得夹带奇怪乱码符号
        if t.range(of: #"[¥ÉÈïÊËÎÏÑÖÜß]"#, options: .regularExpression) != nil {
            return false
        }
        return true
    }

    static func containsSecretToken(_ text: String) -> Bool {
        let patterns = [
            #"\bsk-[A-Za-z0-9_\-]{12,}\b"#,
            #"\bgh[pousr]_[A-Za-z0-9]{16,}\b"#,
            #"\bAIza[0-9A-Za-z_\-]{20,}\b"#,
            #"\bBearer\s+[A-Za-z0-9\-\._~\+\/]{16,}"#,
            #"-----BEGIN\s+[A-Z ]*PRIVATE KEY-----"#
        ]
        for pattern in patterns {
            if text.range(of: pattern, options: .regularExpression) != nil {
                return true
            }
        }
        return false
    }
}

enum LiveSeedDictionary {
    /// 面向 Google Flow（视频创作）、Safari、Chrome、Codex、Antigravity 的高频 UI 种子词典
    static let entries: [String: String] = [
        // --- Google Flow / 视频创作核心界面 ---
        "new project": "新建项目",
        "my projects": "我的项目",
        "projects": "项目",
        "scenebuilder": "场景编排",
        "scene builder": "场景编排",
        "text to video": "文生视频",
        "frames to video": "首尾帧生视频",
        "ingredients to video": "素材生视频",
        "create image": "生成图片",
        "create video": "生成视频",
        "create with flow": "用 Flow 创作",
        "generate": "生成",
        "regenerate": "重新生成",
        "generating": "生成中",
        "rendering": "渲染中",
        "queued": "排队中",
        "completed": "已完成",
        "failed": "失败",
        "extend": "延长片段",
        "extend clip": "延长片段",
        "jump to": "跳切镜头",
        "add to scene": "加入场景",
        "remove from scene": "移出场景",
        "camera control": "运镜控制",
        "camera motion": "镜头运动",
        "camera movement": "镜头运动",
        "pan left": "向左平移",
        "pan right": "向右平移",
        "tilt up": "向上仰拍",
        "tilt down": "向下俯拍",
        "zoom in": "推近镜头",
        "zoom out": "拉远镜头",
        "dolly in": "推轨拉近",
        "dolly out": "拉轨拉远",
        "orbit": "环绕运镜",
        "static": "固定机位",
        "aspect ratio": "画幅比例",
        "landscape": "横屏",
        "portrait": "竖屏",
        "square": "方形",
        "resolution": "分辨率",
        "quality": "画质",
        "highest quality": "最高画质",
        "fast": "快速",
        "outputs per prompt": "每次生成数量",
        "prompt": "提示词",
        "prompts": "提示词",
        "negative prompt": "反向提示词",
        "enhance prompt": "优化提示词",
        "prompt enhancer": "提示词优化",
        "reuse prompt": "复用提示词",
        "copy prompt": "复制提示词",
        "describe your video": "描述你的视频",
        "describe your image": "描述你的画面",
        "what do you want to create": "你想创作什么",
        "add frame": "添加参考帧",
        "start frame": "首帧",
        "end frame": "尾帧",
        "first frame": "首帧",
        "last frame": "尾帧",
        "ingredients": "素材参考",
        "add ingredient": "添加素材",
        "upload": "上传",
        "upload image": "上传图片",
        "upload video": "上传视频",
        "download": "下载",
        "downloads": "下载",
        "export": "导出",
        "export video": "导出视频",
        "upscale": "高清放大",
        "play": "播放",
        "pause": "暂停",
        "mute": "静音",
        "unmute": "取消静音",
        "loop": "循环播放",
        "fullscreen": "全屏",
        "exit fullscreen": "退出全屏",
        "timeline": "时间轴",
        "storyboard": "分镜板",
        "trim": "裁剪",
        "split": "分割",
        "crop": "裁切",
        "rotate": "旋转",
        "flip": "翻转",
        "speed": "倍速",
        "volume": "音量",
        "opacity": "不透明度",
        "duration": "时长",
        "transitions": "转场",
        "filters": "滤镜",
        "effects": "特效",
        "captions": "字幕",
        "subtitles": "字幕",
        "audio": "音频",
        "sound effects": "音效",
        "voiceover": "配音",
        "music": "配乐",
        "style": "风格",
        "lighting": "光影",
        "mood": "氛围",
        "motion": "运动幅度",
        "seed": "随机种子",
        "guidance": "引导强度",
        "character": "角色",
        "characters": "角色",
        "location": "场景地点",
        "locations": "场景地点",
        "object": "物体",
        "props": "道具",
        "scenes": "场景",
        "scene": "场景",
        "clips": "片段",
        "clip": "片段",
        "make a clip": "生成片段",
        "videos": "视频",
        "images": "图片",
        "assets": "素材",
        "library": "素材库",
        "favorites": "收藏夹",
        "favorite": "收藏",
        "history": "历史记录",
        "recent": "最近",
        "credits": "积分",
        "upgrade": "升级",
        "preview": "预览",
        "fit": "适配画面",
        "zoom": "缩放",
        "insert": "插入",
        "replace": "替换",
        "move left": "左移",
        "move right": "右移",

        // --- Antigravity / Codex / IDE / AI 工具高频 ---
        "view diff": "查看改动",
        "show diff": "查看改动",
        "open diff": "查看改动",
        "review changes": "查看改动",
        "stage changes": "暂存更改",
        "discard changes": "放弃更改",
        "commit": "提交",
        "commit & push": "提交并推送",
        "push": "推送",
        "pull": "拉取",
        "allow once": "仅允许一次",
        "always allow": "始终允许",
        "deny": "拒绝",
        "reject": "拒绝",
        "accept": "接受",
        "accept all": "全部接受",
        "reject all": "全部拒绝",
        "approve": "批准",
        "add mcp server": "添加 MCP 服务",
        "mcp servers": "MCP 服务",
        "enter api key": "输入 API 密钥",
        "api key": "API 密钥",
        "new conversation": "新建对话",
        "new chat": "新建对话",
        "toggle sidebar": "切换侧边栏",
        "show sidebar": "显示侧边栏",
        "hide sidebar": "隐藏侧边栏",
        "close sidebar": "关闭侧边栏",
        "open in editor": "在编辑器中打开",
        "open terminal": "打开终端",
        "run in terminal": "在终端运行",
        "copy command": "复制命令",
        "copy code": "复制代码",
        "model": "模型",
        "models": "模型",
        "plugins": "插件",
        "extensions": "扩展程序",
        "skills": "技能",
        "scheduled tasks": "定时任务",
        "attachments": "添加附件",
        "attach": "添加附件",
        "send": "发送",
        "stop": "停止",
        "run": "运行",

        // --- Safari / Chrome 与通用桌面界面 ---
        "new tab": "新标签页",
        "new window": "新建窗口",
        "new incognito window": "新建无痕窗口",
        "bookmarks": "书签",
        "reading list": "阅读列表",
        "developer tools": "开发者工具",
        "inspect": "检查元素",
        "settings": "设置",
        "open settings": "打开设置",
        "preferences": "偏好设置",
        "general": "通用",
        "appearance": "外观",
        "account": "账号",
        "profile": "个人资料",
        "sign in": "登录",
        "log in": "登录",
        "sign out": "退出登录",
        "log out": "退出登录",
        "notifications": "通知",
        "privacy": "隐私",
        "security": "安全",
        "terms": "条款",
        "help": "帮助",
        "feedback": "反馈",
        "learn more": "了解更多",
        "get started": "开始使用",
        "try again": "重试",
        "retry": "重试",
        "refresh": "刷新",
        "reload": "重新加载",
        "create": "创建",
        "add": "添加",
        "new": "新建",
        "open": "打开",
        "close": "关闭",
        "save": "保存",
        "save as": "另存为",
        "edit": "编辑",
        "copy": "复制",
        "paste": "粘贴",
        "cut": "剪切",
        "duplicate": "复制一份",
        "delete": "删除",
        "remove": "移除",
        "rename": "重命名",
        "clear": "清空",
        "clear all": "全部清空",
        "reset": "重置",
        "undo": "撤销",
        "redo": "重做",
        "cancel": "取消",
        "confirm": "确认",
        "apply": "应用",
        "done": "完成",
        "back": "返回",
        "next": "下一步",
        "previous": "上一步",
        "continue": "继续",
        "skip": "跳过",
        "discard": "放弃",
        "share": "分享",
        "search": "搜索",
        "filter": "筛选",
        "sort": "排序",
        "all": "全部",
        "view": "查看",
        "grid view": "网格视图",
        "list view": "列表视图",
        "show": "显示",
        "hide": "隐藏",
        "show more": "显示更多",
        "show less": "收起",
        "more": "更多",
        "more actions": "更多操作",
        "more options": "更多选项",
        "expand": "展开",
        "collapse": "折叠",
        "select": "选择",
        "select all": "全选",
        "details": "详情",
        "info": "信息",
        "pin": "置顶",
        "unpin": "取消置顶",
        "archive": "归档"
    ]

    static func normalize(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .lowercased()
    }

    static func stripShortcutSuffix(_ text: String) -> String {
        var s = text.replacingOccurrences(of: #"\s*[\(\[].*[\)\]]\s*$"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\s+[⌘⌥⌃⇧]+[a-z0-9]*$"#, with: "", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func lookup(_ rawText: String) -> String? {
        let cleaned = normalize(rawText)
        if let direct = entries[cleaned] { return direct }
        let stripped = stripShortcutSuffix(cleaned)
        if !stripped.isEmpty, let matched = entries[stripped] { return matched }
        return nil
    }
}

struct LiveTranslationStoreData: Codable {
    var custom: [String: String] = [:]
    var ignored: [String] = []
    var cache: [String: String] = [:]
}

final class LiveTranslationStore: @unchecked Sendable {
    let fileURL: URL
    private let lock = NSLock()
    private var data: LiveTranslationStoreData

    init(fileURL: URL? = nil) {
        if let fileURL {
            self.fileURL = fileURL
        } else {
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.fileURL = support.appendingPathComponent("Suishouyi/live_translations.json")
        }
        self.data = Self.load(from: self.fileURL)
    }

    private static func load(from url: URL) -> LiveTranslationStoreData {
        guard let raw = try? Data(contentsOf: url),
              var decoded = try? JSONDecoder().decode(LiveTranslationStoreData.self, from: raw) else {
            return LiveTranslationStoreData()
        }
        // 自动清洗历史缓存中可能残留的 OCR 乱码或无效译文
        decoded.cache = decoded.cache.filter { key, value in
            let parts = key.split(separator: "|", maxSplits: 1).map(String.init)
            let src = parts.count == 2 ? parts[1] : key
            return !LiveTextFilter.shouldSkip(src) && LiveTextFilter.isAcceptableTranslation(value, original: src)
        }
        return decoded
    }

    private func saveLocked() {
        let dir = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let encoded = try? encoder.encode(data) {
            try? encoded.write(to: fileURL, options: .atomic)
        }
    }

    private func scopedKey(app: String, text: String) -> String {
        "\(app.lowercased())|\(LiveSeedDictionary.normalize(text))"
    }

    func isIgnored(_ text: String) -> Bool {
        let norm = LiveSeedDictionary.normalize(text)
        lock.lock(); defer { lock.unlock() }
        return data.ignored.contains(norm)
    }

    func customTranslation(for text: String, app: String) -> String? {
        let scoped = scopedKey(app: app, text: text)
        let global = LiveSeedDictionary.normalize(text)
        lock.lock(); defer { lock.unlock() }
        return data.custom[scoped] ?? data.custom[global]
    }

    func cachedTranslation(for text: String, app: String) -> String? {
        let scoped = scopedKey(app: app, text: text)
        lock.lock(); defer { lock.unlock() }
        return data.cache[scoped]
    }

    func saveCached(_ translated: String, for text: String, app: String) {
        guard !LiveTextFilter.containsSecretToken(text), !LiveTextFilter.containsSecretToken(translated) else { return }
        let scoped = scopedKey(app: app, text: text)
        lock.lock()
        data.cache[scoped] = translated
        saveLocked()
        lock.unlock()
    }

    func setCustom(_ translated: String, for text: String, app: String) {
        let scoped = scopedKey(app: app, text: text)
        let norm = LiveSeedDictionary.normalize(text)
        lock.lock()
        data.ignored.removeAll { $0 == norm }
        data.custom[scoped] = translated
        saveLocked()
        lock.unlock()
    }

    func setIgnored(_ text: String) {
        let norm = LiveSeedDictionary.normalize(text)
        lock.lock()
        if !data.ignored.contains(norm) {
            data.ignored.append(norm)
            data.ignored.sort()
            saveLocked()
        }
        lock.unlock()
    }
}

typealias OnlineBatchRequester = @Sendable ([String], String, String) async throws -> [String: String]

enum LiveOnlineTranslator {
    /// 默认通过现有 CodeBuddyClient 将同一界面的多条陌生英文打包为一次 JSON 批量精译请求
    static func defaultRequest(items: [String], appName: String, modelId: String) async throws -> [String: String] {
        // 二次隐私兜底：组装外发载荷前严禁任何疑似密钥/Token 混入
        let safeItems = items.filter { !LiveTextFilter.containsSecretToken($0) }
        guard !safeItems.isEmpty else { return [:] }

        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        let payload = String(decoding: try encoder.encode(safeItems), as: UTF8.self)

        let systemPrompt = """
        你是 macOS 界面实时翻译助手。下面 JSON 数组中的每一项都是同一个软件界面（应用：\(appName.isEmpty ? "桌面应用" : appName)）里看到的英文按钮、模板标题或功能介绍。
        要求：
        1. 结合同一界面的上下文，把每一项译成自然、地道、简练的简体中文；按钮要看得出点下去做什么，模板标题和介绍要通顺易懂。
        2. 保留常见专有缩写和产品名（如 MCP、API、AI、Flow、Google），不编造未知缩写全称；保留数字、命令、代码片段。
        3. 只输出严格合法的 JSON 对象：键必须与输入原文逐字一致，值为对应的简体中文译文。不要输出 Markdown 代码块标记，不要输出任何额外说明。
        """
        let prompt = "待翻译英文列表（JSON数组）：" + payload
        let response: CodeBuddyResponse
        if AppSettings.shared.isDoubaoReady {
            response = try await DoubaoClient.request(
                prompt: prompt,
                systemPrompt: systemPrompt,
                apiKey: AppSettings.shared.effectiveDoubaoAPIKey,
                modelId: AppSettings.shared.doubaoModelId,
                baseURL: AppSettings.shared.doubaoBaseURL
            )
        } else {
            response = try await CodeBuddyClient.request(prompt: prompt, systemPrompt: systemPrompt, modelId: modelId)
        }
        return parseJSONMapping(from: response.text)
    }

    static func parseJSONMapping(from raw: String) -> [String: String] {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("```") {
            if let firstNewline = cleaned.firstIndex(of: "\n") {
                cleaned = String(cleaned[cleaned.index(after: firstNewline)...])
            }
            if let fenceEnd = cleaned.range(of: "```", options: .backwards) {
                cleaned = String(cleaned[..<fenceEnd.lowerBound])
            }
            cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let start = cleaned.firstIndex(of: "{"), let end = cleaned.lastIndex(of: "}") {
            cleaned = String(cleaned[start...end])
        }
        guard let data = cleaned.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return [:]
        }
        var out: [String: String] = [:]
        for (k, v) in dict {
            if let str = v as? String {
                let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { out[k] = trimmed }
            }
        }
        return out
    }
}

struct LiveBatchResult: Sendable {
    let translations: [String: String]
    let unresolved: [String]
    let missingOfflinePack: Bool
}

actor LiveTranslationService {
    static let shared = LiveTranslationService()

    let store: LiveTranslationStore
    private let onlineRequester: OnlineBatchRequester
    private var localSession: TranslationSession?
    private(set) var offlinePackMissing = false
    private var offlineRetryAfter: CFAbsoluteTime = 0
    private var inFlightOnlineKeys: Set<String> = []

    init(
        store: LiveTranslationStore = LiveTranslationStore(),
        onlineRequester: @escaping OnlineBatchRequester = { items, appName, modelId in
            try await LiveOnlineTranslator.defaultRequest(items: items, appName: appName, modelId: modelId)
        }
    ) {
        self.store = store
        self.onlineRequester = onlineRequester
    }

    /// 第一段（极速）：自定义词条 → 种子词典 → 持久化缓存 → 常驻本机批量翻译；返回已译结果与尚未解决的陌生英文列表
    func translateBatch(_ texts: [String], appBundleID: String) async -> LiveBatchResult {
        var result: [String: String] = [:]
        var pending: [String] = []
        var pendingSeen: Set<String> = []

        for raw in texts {
            guard !LiveTextFilter.shouldSkip(raw) else { continue }
            guard !store.isIgnored(raw) else { continue }

            if let custom = store.customTranslation(for: raw, app: appBundleID) {
                result[raw] = custom
            } else if let seed = LiveSeedDictionary.lookup(raw) {
                result[raw] = seed
            } else if let cached = store.cachedTranslation(for: raw, app: appBundleID) {
                result[raw] = cached
            } else if pendingSeen.insert(raw).inserted {
                pending.append(raw)
            }
        }

        guard !pending.isEmpty else {
            return LiveBatchResult(translations: result, unresolved: [], missingOfflinePack: offlinePackMissing)
        }

        let now = CFAbsoluteTimeGetCurrent()
        if offlinePackMissing && now < offlineRetryAfter {
            return LiveBatchResult(translations: result, unresolved: pending, missingOfflinePack: true)
        }

        var unresolved: [String] = []
        do {
            let session = localSession ?? TranslationSession(
                installedSource: Locale.Language(identifier: "en"),
                target: Locale.Language(identifier: "zh-Hans")
            )
            localSession = session
            let requests = pending.enumerated().map {
                TranslationSession.Request(sourceText: $0.element, clientIdentifier: "\($0.offset)")
            }
            let responses = try await session.translations(from: requests)
            offlinePackMissing = false

            var resolvedSet: Set<String> = []
            for resp in responses {
                guard let idx = resp.clientIdentifier.flatMap(Int.init), idx >= 0, idx < pending.count else { continue }
                let source = pending[idx]
                let translated = resp.targetText.trimmingCharacters(in: .whitespacesAndNewlines)
                guard LiveTextFilter.isAcceptableTranslation(translated, original: source) else { continue }
                result[source] = translated
                resolvedSet.insert(source)
                store.saveCached(translated, for: source, app: appBundleID)
            }
            unresolved = pending.filter { !resolvedSet.contains($0) }
        } catch {
            offlinePackMissing = true
            offlineRetryAfter = now + 30.0
            localSession = nil
            unresolved = pending
            NSLog("[随手译·实时] 本机批量翻译暂不可用（可能尚未安装系统英文→中文离线语言包）: %@", error.localizedDescription)
        }

        return LiveBatchResult(translations: result, unresolved: unresolved, missingOfflinePack: offlinePackMissing)
    }

    /// 第二段（可关闭在线合批精译）：将整页未解决的陌生英文打包为 1 次请求精译并写入本地缓存
    func translateOnlineBatch(
        _ items: [String],
        appBundleID: String,
        appName: String,
        onlineEnabled: Bool,
        modelId: String
    ) async -> [String: String] {
        guard onlineEnabled else { return [:] }
        try? Task.checkCancellation()
        guard !Task.isCancelled else { return [:] }

        var toSend: [String] = []
        var seen: Set<String> = []
        for raw in items {
            guard !LiveTextFilter.shouldSkip(raw) else { continue }
            guard !LiveTextFilter.containsSecretToken(raw) else { continue }
            guard !store.isIgnored(raw) else { continue }
            if store.cachedTranslation(for: raw, app: appBundleID) != nil { continue }
            let key = "\(appBundleID.lowercased())|\(LiveSeedDictionary.normalize(raw))"
            guard !inFlightOnlineKeys.contains(key), seen.insert(key).inserted else { continue }
            toSend.append(raw)
            if toSend.count >= 24 { break }
        }
        guard !toSend.isEmpty else { return [:] }

        let keys = toSend.map { "\(appBundleID.lowercased())|\(LiveSeedDictionary.normalize($0))" }
        for k in keys { inFlightOnlineKeys.insert(k) }
        defer { for k in keys { inFlightOnlineKeys.remove(k) } }

        do {
            let mapping = try await onlineRequester(toSend, appName, modelId)
            guard !Task.isCancelled else { return [:] }
            var saved: [String: String] = [:]
            for original in toSend {
                if let zh = mapping[original]?.trimmingCharacters(in: .whitespacesAndNewlines),
                   LiveTextFilter.isAcceptableTranslation(zh, original: original),
                   !LiveTextFilter.containsSecretToken(zh) {
                    saved[original] = zh
                    store.saveCached(zh, for: original, app: appBundleID)
                }
            }
            NSLog("[随手译·实时] 在线合批精译完成：发送 %d 条，命中 %d 条（应用：%@）", toSend.count, saved.count, appName)
            return saved
        } catch is CancellationError {
            return [:]
        } catch {
            NSLog("[随手译·实时] 在线合批精译失败（保持本机译文不受影响）: %@", error.localizedDescription)
            return [:]
        }
    }
}

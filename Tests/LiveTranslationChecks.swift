import AppKit
import Foundation

@main struct LiveTranslationChecks {
    @MainActor static func main() async throws {
        _ = NSApplication.shared

        // 1. Google Flow 视频创作高频按钮 + 开发工具词典命中
        precondition(LiveSeedDictionary.lookup("Scenebuilder") == "场景编排", "Google Flow Scenebuilder missing")
        precondition(LiveSeedDictionary.lookup("Frames to Video") == "首尾帧生视频", "Frames to Video missing")
        precondition(LiveSeedDictionary.lookup("Ingredients to Video") == "素材生视频", "Ingredients to Video missing")
        precondition(LiveSeedDictionary.lookup("Camera Control") == "运镜控制", "Camera Control missing")
        precondition(LiveSeedDictionary.lookup("Add to Scene") == "加入场景", "Add to Scene missing")
        precondition(LiveSeedDictionary.lookup("Extend") == "延长片段", "Extend missing")
        precondition(LiveSeedDictionary.lookup("Aspect Ratio") == "画幅比例", "Aspect Ratio missing")
        precondition(LiveSeedDictionary.lookup("Add MCP Server") == "添加 MCP 服务", "Add MCP Server missing")
        precondition(LiveSeedDictionary.lookup("Enter API Key") == "输入 API 密钥", "Enter API Key missing")
        precondition(LiveSeedDictionary.lookup("Allow Once") == "仅允许一次", "Allow Once missing")
        precondition(LiveSeedDictionary.lookup("Always Allow") == "始终允许", "Always Allow missing")

        // 2. 默认启用名单包含 Google Flow（含独立版与浏览器版）
        precondition(LiveAppAllowlist.isDefaultAllowed(bundleID: "com.google.flow", appName: "Google Flow"), "Google Flow should be enabled by default")
        precondition(LiveAppAllowlist.isDefaultAllowed(bundleID: nil, appName: "Flow"), "Flow PWA should be enabled by default")
        precondition(!LiveAppAllowlist.isDefaultAllowed(bundleID: "com.tencent.xinWeChat", appName: "WeChat"), "WeChat should sleep by default")

        // 3. 智能跳过：时间码、分辨率、画幅、代码、命令、网址、快捷键、已有中文、敏感 Token、以及 OCR 乱码碎片
        let mustSkip = [
            "00:05", "01:23:45", "16:9", "1080p", "24fps", "4K", "1.5x",
            "3m ago", "15h", "23h", "34.6%", "139.3k", "+2 -2",
            "ffi\"ÉJi", "FA*i¥MacXfiVtitittiÉ", "TX*kT-", "[] fr 4 q", "LO (J >",
            "⌘K", "⇧⌘P", "Ctrl+C",
            "AppDelegate.swift", "/Users/test/file.txt", "~/Documents",
            "https://labs.google/fx/tools/flow", "git status", "npm install",
            "查看改动", "开始创建或拖放媒体", "sk-1234567890abcdef123456", "ghp_1234567890abcdef123456"
        ]
        for sample in mustSkip {
            precondition(LiveTextFilter.shouldSkip(sample), "Should skip technical/non-English/garbled text: \(sample)")
        }
        precondition(!LiveTextFilter.isAcceptableTranslation("ffi\"ÉJi", original: "ffi\"ÉJi"), "garbled output must be rejected")
        precondition(!LiveTextFilter.isAcceptableTranslation("Google Flow", original: "Google Flow"), "unchanged English output must be rejected")
        precondition(!LiveTextFilter.isAcceptableTranslation("谷歌流 Q¥&fftjlV", original: "test"), "garbled mixed output must be rejected")
        precondition(LiveTextFilter.isAcceptableTranslation("简易草图", original: "Simple Sketch"), "clean Chinese output should pass")
        let mustTranslate = ["Scenebuilder", "Frames to Video", "View Diff", "Allow Once", "Open Settings", "Google Flow Video Models ...", "Expressing Frustration With ...", "General Greeting ☁"]
        for sample in mustTranslate {
            precondition(!LiveTextFilter.shouldSkip(sample), "Should NOT skip UI label: \(sample)")
        }
        precondition(LiveTextFilter.cleanRecognizedText("General Greeting ☁") == "General Greeting", "trailing icon should be stripped")

        // 4. 持久化缓存按应用隔离 + 自定义覆盖 + 永不翻译忽略 + 敏感 Token 不落盘
        let tempFile = FileManager.default.temporaryDirectory.appendingPathComponent("live_store_\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tempFile) }
        let store = LiveTranslationStore(fileURL: tempFile)

        store.saveCached("运行（浏览器）", for: "Run", app: "com.google.Chrome")
        store.saveCached("运行（终端）", for: "Run", app: "com.openai.codex")
        precondition(store.cachedTranslation(for: "Run", app: "com.google.Chrome") == "运行（浏览器）", "app-scoped cache mismatch")
        precondition(store.cachedTranslation(for: "Run", app: "com.openai.codex") == "运行（终端）", "app-scoped cache isolation failed")

        // 模拟 Token 不允许落盘缓存
        store.saveCached("不应写入", for: "sk-1234567890abcdef123456", app: "com.google.Chrome")
        precondition(store.cachedTranslation(for: "sk-1234567890abcdef123456", app: "com.google.Chrome") == nil, "secret token must not be cached")

        // 自定义覆盖优先级高于种子词典，忽略列表可屏蔽指定词
        store.setCustom("自定义查看差异", for: "View Diff", app: "com.google.antigravity")
        store.setIgnored("Settings")
        let service = LiveTranslationService(store: store)
        let batch = await service.translateBatch(["View Diff", "Settings", "Scenebuilder", "00:05"], appBundleID: "com.google.antigravity")
        precondition(batch.translations["View Diff"] == "自定义查看差异", "custom override should win")
        precondition(batch.translations["Settings"] == nil, "ignored term should be omitted")
        precondition(batch.translations["Scenebuilder"] == "场景编排", "seed dictionary should resolve")
        precondition(batch.translations["00:05"] == nil, "timecode should be skipped")

        // 5. 窄按钮防溢出布局 + 临时隐显状态切换 + 迟到旧代次丢弃
        let narrowObs = LiveTextObservation(
            text: "Allow",
            screenRect: CGRect(x: 200, y: 300, width: 44, height: 18),
            confidence: 0.99,
            backgroundColor: .darkTooltip,
            foregroundColor: .white,
            isComplexBackground: true
        )
        let badge = LiveOverlayLayout.badgeItem(for: narrowObs, translatedText: "仅允许一次且保持稳定")
        precondition(badge.frame.width <= max(narrowObs.screenRect.width + 26, narrowObs.screenRect.width * 1.35) + 1, "narrow button badge overflowed")
        precondition(badge.isComplexBackground, "complex background flag should propagate")
        precondition(badge.isCentered, "short single-word button should stay centered")

        let listObs = LiveTextObservation(
            text: "Connect To GitHub",
            screenRect: CGRect(x: 40, y: 300, width: 150, height: 15),
            confidence: 0.99,
            backgroundColor: .darkTooltip,
            foregroundColor: .white,
            isComplexBackground: false
        )
        let listBadge = LiveOverlayLayout.badgeItem(for: listObs, translatedText: "连接到 GitHub")
        precondition(!listBadge.isCentered, "sidebar phrase item must be left-aligned")

        let overlay = LiveOverlayController()
        overlay.setTemporarilyHidden(true)
        precondition(overlay.isTemporarilyHidden, "temporary hide state failed")
        overlay.setTemporarilyHidden(false)
        precondition(!overlay.isTemporarilyHidden, "temporary restore state failed")

        // 6. 多行模板卡片介绍合并与左对齐贴片布局
        let line1 = LiveTextObservation(
            text: "Explore visuals for scenes based on an initial",
            screenRect: CGRect(x: 680, y: 420, width: 290, height: 18),
            confidence: 0.99,
            backgroundColor: .darkTooltip,
            foregroundColor: .white,
            isComplexBackground: false
        )
        let line2 = LiveTextObservation(
            text: "location",
            screenRect: CGRect(x: 682, y: 398, width: 62, height: 18),
            confidence: 0.99,
            backgroundColor: .darkTooltip,
            foregroundColor: .white,
            isComplexBackground: false
        )
        let grouped = LiveGeometry.groupParagraphLines([line1, line2])
        precondition(grouped.count == 1, "two tight left-aligned description lines should merge")
        precondition(grouped[0].isMultiLine, "merged description should be marked multi-line")
        precondition(grouped[0].text == "Explore visuals for scenes based on an initial location", "merged text mismatch")
        let multiBadge = LiveOverlayLayout.badgeItem(for: grouped[0], translatedText: "根据初始地点探索场景视觉效果")
        precondition(multiBadge.isMultiLine, "multi-line badge layout should be enabled")

        // 7. 在线合批精译 + 开关关闭零请求 + 模拟密钥零外发零缓存
        final class MockOnlineCounter: @unchecked Sendable {
            private let lock = NSLock()
            var callCount = 0
            var sentBatches: [[String]] = []
            func record(_ items: [String]) {
                lock.lock(); defer { lock.unlock() }
                callCount += 1
                sentBatches.append(items)
            }
        }
        let mock = MockOnlineCounter()
        let onlineService = LiveTranslationService(store: store, onlineRequester: { items, _, _ in
            mock.record(items)
            var out: [String: String] = [:]
            for item in items {
                if item == "Simple Sketch" { out[item] = "简易草图" }
                if item == "Turn any drawing into a stylized image" { out[item] = "将任意手绘草图转化为风格化图像" }
                if item == "Explore visuals for scenes based on an initial location" { out[item] = "根据初始地点探索场景视觉效果" }
            }
            return out
        })

        let templateSamples = [
            "Simple Sketch",
            "Turn any drawing into a stylized image",
            "Explore visuals for scenes based on an initial location",
            "sk-live-secret999999999999"
        ]

        // 7a. 开关关闭时：严格零请求
        let disabledRes = await onlineService.translateOnlineBatch(
            templateSamples,
            appBundleID: "com.google.flow",
            appName: "Google Flow",
            onlineEnabled: false,
            modelId: "hy3"
        )
        precondition(disabledRes.isEmpty && mock.callCount == 0, "online switch OFF must send 0 requests")

        // 7b. 开关开启时：3 条模板合批 1 次请求，模拟密钥严格拦截不外发不落盘
        let enabledRes = await onlineService.translateOnlineBatch(
            templateSamples,
            appBundleID: "com.google.flow",
            appName: "Google Flow",
            onlineEnabled: true,
            modelId: "hy3"
        )
        precondition(mock.callCount == 1, "should coalesce unresolved items into 1 batch request")
        precondition(!mock.sentBatches[0].contains(where: { $0.contains("sk-live-secret") }), "secret token must never be sent online")
        precondition(enabledRes["Simple Sketch"] == "简易草图", "template title should translate")
        precondition(enabledRes["Turn any drawing into a stylized image"] == "将任意手绘草图转化为风格化图像", "template description should translate")
        precondition(store.cachedTranslation(for: "sk-live-secret999999999999", app: "com.google.flow") == nil, "secret must not be cached")

        // 7c. 第二次调用全部命中本地缓存，不再发网络请求
        _ = await onlineService.translateOnlineBatch(
            templateSamples,
            appBundleID: "com.google.flow",
            appName: "Google Flow",
            onlineEnabled: true,
            modelId: "hy3"
        )
        precondition(mock.callCount == 1, "cached online translations must not trigger repeat network calls")

        // 8. 豆包直连 API 请求构造、响应解析与 HTTP 状态码映射断言
        precondition(DoubaoClient.endpointURL()?.absoluteString == "https://ark.cn-beijing.volces.com/api/v3/chat/completions", "default Doubao endpoint URL mismatch")
        let reqBody = try DoubaoClient.buildRequestBody(prompt: "View Diff", systemPrompt: "Translate", modelId: "doubao-1-5-lite-32k-250115")
        let reqJSON = try JSONSerialization.jsonObject(with: reqBody) as? [String: Any]
        precondition((reqJSON?["model"] as? String) == "doubao-1-5-lite-32k-250115", "Doubao request model mismatch")
        let mockHTTPResp = #"{"model":"doubao-1-5-lite-32k-250115","choices":[{"message":{"role":"assistant","content":"查看改动"}}]}"#.data(using: .utf8)!
        let parsedResp = try DoubaoClient.parseChatResponse(mockHTTPResp, requestedModel: "doubao-1-5-lite-32k-250115")
        precondition(parsedResp.text == "查看改动", "Doubao response parsing failed")
        precondition(DoubaoClient.classifyHTTPStatus(401, body: "") == .loginRequired, "401 should map to loginRequired")
        precondition(DoubaoClient.classifyHTTPStatus(404, body: "") == .modelUnavailable, "404 should map to modelUnavailable")
        precondition(DoubaoClient.unescapeIfJSONQuoted("\"第一段\\n\\n第二段\"") == "第一段\n\n第二段", "JSON-quoted newlines must be unescaped")

        // 9. 手动区域翻译：多段落空行识别保留 + 按住 Option 键看原文显隐状态
        let regionBlocks: [RecognizedTextBlock] = [
            RecognizedTextBlock(text: "HUT: Keep the set fixed.", boundingBox: CGRect(x: 0.05, y: 0.85, width: 0.8, height: 0.05), confidence: 0.99),
            RecognizedTextBlock(text: "Screen LEFT has cold light.", boundingBox: CGRect(x: 0.05, y: 0.78, width: 0.8, height: 0.05), confidence: 0.99),
            RecognizedTextBlock(text: "CONTINUITY: 768 AD, Mid-Tang.", boundingBox: CGRect(x: 0.05, y: 0.62, width: 0.8, height: 0.05), confidence: 0.99)
        ]
        let assembled = RegionParagraphBuilder.assembleParagraphs(from: regionBlocks)
        precondition(assembled == "HUT: Keep the set fixed. Screen LEFT has cold light.\n\nCONTINUITY: 768 AD, Mid-Tang.", "paragraph assembly mismatch: \(assembled)")
        let regionCtrl = RegionOverlayController()
        regionCtrl.setPeekingOriginal(true)
        precondition(regionCtrl.isPeekingOriginal, "region peek state should be true")
        regionCtrl.setPeekingOriginal(false)
        precondition(!regionCtrl.isPeekingOriginal, "region peek state should restore")

        print("PASS: Google Flow & UI seed dictionary, smart technical skip, app-scoped store, secret guard, narrow badge layout, multi-line grouping, batched online AI, Doubao HTTP client, and RegionOverlay")
    }
}

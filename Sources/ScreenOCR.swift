import AppKit
import Vision

enum InputError: Error, LocalizedError {
    case screenPermission, noText, unclearText, recognitionFailed
    var errorDescription: String? {
        switch self {
        case .screenPermission: return "屏幕授权尚未在当前版本生效。请允许随手译录屏，再完全退出并重新打开。若开关已经打开，请关闭后重新打开，再重启随手译。"
        case .noText: return "没有识别到文字，请框选包含文字的区域。"
        case .unclearText: return "文字太模糊，请放大原页面或缩小截图范围。"
        case .recognitionFailed: return "图片识别未完成，请重新框选。"
        }
    }
}
struct RecognizedTextBlock: Sendable, Equatable {
    let text: String
    let boundingBox: CGRect
    let confidence: Float
}

enum ScreenOCR {
    static func captureInteractiveSelection() async throws -> CGImage? {
        guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else { throw InputError.screenPermission }
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("suishouyi_" + UUID().uuidString + ".png")
        defer { try? FileManager.default.removeItem(at: path) }
        do { _ = try await CodeBuddyClient.run(executable: "/usr/sbin/screencapture", arguments: ["-i", "-x", "-t", "png", path.path], timeout: 120) }
        catch is CancellationError { throw CancellationError() }
        catch { return nil } // Esc cancels the system selection UI.
        guard let image = NSImage(contentsOf: path) else { return nil }
        return image.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }

    static func recognizeTextBlocks(
        in image: CGImage,
        level: VNRequestTextRecognitionLevel = .accurate,
        languages: [String] = ["zh-Hans", "en-US"],
        minimumConfidence: Float = 0.5
    ) async throws -> [RecognizedTextBlock] {
        try await Task.detached {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = level
            // Vision .fast 档不支持中文，传入 zh-Hans 会导致结果为空；仅 .accurate 档启用中英双语
            request.recognitionLanguages = (level == .fast) ? ["en-US"] : languages
            request.usesLanguageCorrection = true
            do { try VNImageRequestHandler(cgImage: image, options: [:]).perform([request]) }
            catch { throw InputError.recognitionFailed }
            let observations = request.results ?? []
            var blocks: [RecognizedTextBlock] = []
            blocks.reserveCapacity(observations.count)
            for obs in observations {
                guard let candidate = obs.topCandidates(1).first else { continue }
                let trimmed = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty, candidate.confidence >= minimumConfidence else { continue }
                blocks.append(RecognizedTextBlock(
                    text: trimmed,
                    boundingBox: obs.boundingBox,
                    confidence: candidate.confidence
                ))
            }
            return blocks
        }.value
    }

    /// 启动时后台静默预热一次精准中英 OCR 模型，避免首次开启实时翻译时卡顿
    static func warmUpAccurateModelInBackground() {
        Task.detached(priority: .utility) {
            let colorSpace = CGColorSpaceCreateDeviceRGB()
            guard let ctx = CGContext(
                data: nil, width: 64, height: 32, bitsPerComponent: 8, bytesPerRow: 64 * 4,
                space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ), let img = ctx.makeImage() else { return }
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.recognitionLanguages = ["zh-Hans", "en-US"]
            request.usesLanguageCorrection = true
            try? VNImageRequestHandler(cgImage: img, options: [:]).perform([request])
        }
    }

    static func recognizeText(in image: CGImage) async throws -> String {
        try await Task.detached {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.recognitionLanguages = ["en-US", "zh-Hans", "ja-JP", "ko-KR"]
            request.usesLanguageCorrection = true
            do { try VNImageRequestHandler(cgImage: image, options: [:]).perform([request]) }
            catch { throw InputError.recognitionFailed }
            let observations = request.results ?? []
            let candidates = observations.compactMap { $0.topCandidates(1).first }
            guard !candidates.isEmpty else { throw InputError.noText }
            guard candidates.contains(where: { $0.confidence >= 0.3 }) else { throw InputError.unclearText }
            return candidates.map(\.string).joined(separator: "\n")
        }.value
    }
}

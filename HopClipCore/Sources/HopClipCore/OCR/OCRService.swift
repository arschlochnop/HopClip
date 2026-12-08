// OCRService.swift
// macOS 原生 Vision 离线图片文字识别服务（零外部依赖、支持中英文混合）

import Foundation
import Vision

/// 图片离线文字识别服务协议，便于单元测试替换 Stub
public protocol ImageOCRServiceProtocol: Sendable {
    /// 从 PNG/JPEG 等图片字节中离线提取文字；未识别到有效文字时返回 nil
    func recognizeText(fromImageData data: Data) async throws -> String?
}

/// 基于 macOS 原生 Vision 框架的离线 OCR 实现
public final class VisionOCRService: ImageOCRServiceProtocol, Sendable {
    private let recognitionLanguages: [String]

    public init(recognitionLanguages: [String] = ["zh-Hans", "zh-Hant", "en-US"]) {
        self.recognitionLanguages = recognitionLanguages
    }

    public func recognizeText(fromImageData data: Data) async throws -> String? {
        guard !data.isEmpty else { return nil }
        let languages = self.recognitionLanguages

        return try await Task.detached(priority: .background) {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            request.recognitionLanguages = languages

            let handler = VNImageRequestHandler(data: data, options: [:])
            try handler.perform([request])

            guard let observations = request.results, !observations.isEmpty else {
                return nil
            }

            let lines: [String] = observations.compactMap { observation in
                guard let candidate = observation.topCandidates(1).first else { return nil }
                let trimmed = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? nil : trimmed
            }

            guard !lines.isEmpty else { return nil }
            return lines.joined(separator: "\n")
        }.value
    }
}

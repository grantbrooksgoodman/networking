//
//  GeminiService.swift
//
//  Created by Grant Brooks Goodman.
//  Copyright © NEOTechnica Corporation. All rights reserved.
//

/* Native */
import Foundation

/* Proprietary */
import AppSubsystem
import Translator

// swiftlint:disable:next type_body_length
struct GeminiService {
    // MARK: - Types

    private struct CacheKey: Hashable {
        let enhancedOutput: String
        let translation: Translation
    }

    // MARK: - Dependencies

    @Dependency(\.jsonDecoder) private var jsonDecoder: JSONDecoder
    @Dependency(\.jsonEncoder) private var jsonEncoder: JSONEncoder
    @Dependency(\.urlSession) private var urlSession: URLSession

    // MARK: - Properties

    static let shared = GeminiService()

    private let cachedEnhancedOutputValidationResults = LockIsolated([CacheKey: Exception]())

    // MARK: - Init

    private init() {}

    // MARK: - Enhance Translation

    func enhance(
        _ translation: Translation,
        using configuration: EnhancementConfiguration
    ) async throws(Exception) -> Translation? {
        guard let geminiAPIKey = Networking.config.geminiAPIKeyDelegate?.apiKey else {
            throw Exception(
                "Gemini API key delegate has not been registered.",
                metadata: .init(sender: self)
            )
        }

        let urlRequest = try getURLRequest(
            for: getGeminiRequest(
                for: translation,
                using: configuration
            ),
            apiKey: geminiAPIKey,
            using: configuration.model
        )

        let data: Data
        let urlResponse: URLResponse
        do {
            Networking.config.activityIndicatorDelegate.show()
            defer { Networking.config.activityIndicatorDelegate.hide() }

            (data, urlResponse) = try await urlSession.data(
                for: urlRequest,
                delegate: HealthTaskMetricsDelegate()
            )
        } catch {
            recordNetworkFailure(error)
            throw Exception(
                error,
                metadata: .init(sender: self)
            )
        }

        guard let candidates = try getGeminiResponse(
            from: data,
            urlResponse: urlResponse
        ).candidates else {
            throw Exception(
                "No candidates returned in response.",
                metadata: .init(sender: self)
            )
        }

        if candidates.count > 1 {
            let concatenatedCandidates = candidates
                .compactMap(\.content?.concatenatedText)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .joined(separator: "\n\n")

            Logger.log(
                .init(
                    "Gemini response had multiple candidates.",
                    isReportable: false,
                    userInfo: ["ConcatenatedCandidates": concatenatedCandidates],
                    metadata: .init(sender: self)
                ),
                domain: .Networking.hostedTranslation
            )
        }

        guard let enhancedOutput = candidates
            .compactMap(\.content)
            .first?
            .concatenatedText?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !enhancedOutput.isEmpty else {
            throw Exception(
                "Response was empty.",
                metadata: .init(sender: self)
            )
        }

        try await validateEnhancedOutput(
            for: translation,
            enhancedOutput: enhancedOutput
        )

        return .init(
            input: translation.input,
            output: "※\(enhancedOutput)",
            languagePair: translation.languagePair
        )
    }

    // MARK: - Auxiliary

    private func getGeminiRequest(
        for translation: Translation,
        using configuration: EnhancementConfiguration
    ) -> GeminiRequest {
        let sourceLanguageCode = translation.languagePair.from
        let targetLanguageCode = translation.languagePair.to

        let sourceLanguageName = sourceLanguageCode.englishLanguageName ?? sourceLanguageCode.uppercased()
        let targetLanguageName = targetLanguageCode.englishLanguageName ?? targetLanguageCode.uppercased()

        // swiftlint:disable line_length
        let systemPrompt = """
        You are a translation post-editor.
        Task: Fix grammatical issues in the provided translation WITHOUT changing meaning.
        Pay special attention to gendered pronouns and agreement (e.g., Spanish feminine forms if the recipient is female).
        Output ONLY the corrected translation text. No quotes. No explanations.
        If there is nothing wrong with the translation as-is, return the original translation output.
        If anything goes wrong, return the original translation output.
        ALWAYS default to returning the original translation output if your normal instinct would be to return something which is not either the original or corrected translation output.
        """ // swiftlint:enable line_length

        var userPrompt = """
        Original input (in \(sourceLanguageName)): '\(translation.input.value)'
        Original translation output: '\(translation.output)'
        Target language: \(targetLanguageName)
        """

        if let additionalContext = configuration.additionalContext,
           !additionalContext.isEmpty {
            userPrompt += "\n-----\nADDITIONAL CONTEXT:\n\n\(additionalContext)"
        }

        return .init(
            systemInstruction: .systemPrompt(systemPrompt),
            contents: [.userPrompt(userPrompt)],
            generationConfig: .init(
                maxOutputTokens: configuration.maximumOutputTokens,
                temperature: configuration.temperature,
                thinkingConfig: configuration.model.supportsThinkingConfig ? .init(thinkingBudget: configuration.thinkingBudget) : nil
            )
        )
    }

    private func getGeminiResponse(
        from data: Data,
        urlResponse: URLResponse
    ) throws(Exception) -> GeminiResponse {
        guard let httpResponse = urlResponse as? HTTPURLResponse,
              (200 ..< 300).contains(httpResponse.statusCode) else {
            let serverBody = String(
                data: data,
                encoding: .utf8
            ) ?? "<non-utf8>"

            throw Exception(
                "URL response did not indicate success.",
                userInfo: [
                    "ServerBody": serverBody,
                    "URLResponseCode": (urlResponse as? HTTPURLResponse)?.statusCode ?? -1,
                ],
                metadata: .init(sender: self)
            )
        }

        do {
            return try jsonDecoder.decode(
                GeminiResponse.self,
                from: data
            )
        } catch {
            throw Exception(
                error,
                metadata: .init(sender: self)
            )
        }
    }

    private func getLanguageConfidenceException(
        for translation: Translation,
        enhancedOutput: String
    ) async -> Exception? {
        let languageRecognitionService = LanguageRecognitionService.shared
        let targetLanguageCode = translation.languagePair.to

        let enhancedOutputConfidence = await languageRecognitionService.matchConfidence(
            for: enhancedOutput,
            inLanguage: targetLanguageCode
        )

        if enhancedOutputConfidence <= 0.8 {
            return .init(
                "Enhanced translation is not confidently in target language.",
                isReportable: false,
                userInfo: ["EnhancedTranslationOutput": enhancedOutput],
                metadata: .init(sender: self)
            )
        } else if await enhancedOutputConfidence < languageRecognitionService.matchConfidence(
            for: translation.output,
            inLanguage: targetLanguageCode
        ) {
            return .init(
                "Had greater confidence in original output.",
                isReportable: false,
                userInfo: [
                    "EnhancedTranslationOutput": enhancedOutput,
                    "OriginalTranslationOutput": translation.output,
                ],
                metadata: .init(sender: self)
            )
        } else if let lastEnhancedOutputWord = enhancedOutput.components(separatedBy: " ").last,
                  let lastOriginalOutputWord = translation.output.components(separatedBy: " ").last,
                  await languageRecognitionService.matchConfidence(
                      for: lastEnhancedOutputWord,
                      inLanguage: targetLanguageCode
                  ) < languageRecognitionService.matchConfidence(
                      for: lastOriginalOutputWord,
                      inLanguage: targetLanguageCode
                  ) {
            return .init(
                "Had greater confidence in last word of original output.",
                isReportable: false,
                userInfo: [
                    "LastEnhancedOutputWord": lastEnhancedOutputWord,
                    "LastOriginalOutputWord": lastOriginalOutputWord,
                ],
                metadata: .init(sender: self)
            )
        }

        return nil
    }

    private func getURLRequest(
        for geminiRequest: GeminiRequest,
        apiKey: String,
        using model: GeminiModel
    ) throws(Exception) -> URLRequest {
        guard let url = URL(
            string: "https://generativelanguage.googleapis.com/v1beta/models/\(model.rawValue):generateContent?key=\(apiKey)"
        ) else {
            throw Exception(
                "Failed to synthesize URL.",
                metadata: .init(sender: self)
            )
        }

        var urlRequest = URLRequest(url: url)
        urlRequest.assumesHTTP3Capable = true
        urlRequest.httpMethod = "POST"
        urlRequest.setValue(
            "application/json",
            forHTTPHeaderField: "Content-Type"
        )

        urlRequest.timeoutInterval = GeminiConstants.enhancementRequestTimeoutInterval

        do {
            urlRequest.httpBody = try jsonEncoder.encode(geminiRequest)
            return urlRequest
        } catch {
            throw Exception(
                error,
                metadata: .init(sender: self)
            )
        }
    }

    private func recordNetworkFailure(_ error: any Error) {
        guard Networking
            .config
            .networkHealthConfiguration
            .isURLSessionMetricsEnabled,
            let urlError = error as? URLError,
            urlError.isNetworkLevelFailure else { return }

        Networking.config.healthDelegate.record(
            .probeFailure(timeoutSeconds: urlSession.configuration.timeoutIntervalForRequest)
        )
    }

    private func validateEnhancedOutput(
        for translation: Translation,
        enhancedOutput: String
    ) async throws(Exception) {
        let cacheKey = CacheKey(
            enhancedOutput: enhancedOutput,
            translation: translation
        )

        if let cachedException = cachedEnhancedOutputValidationResults.wrappedValue[cacheKey] {
            throw cachedException
        }

        let normalizedEnhancedOutput = enhancedOutput.normalized
        let normalizedOriginalInput = translation.input.value.normalized
        let normalizedOriginalOutput = translation.output.normalized

        var exception: Exception?

        if normalizedEnhancedOutput == normalizedOriginalOutput {
            exception = .init(
                "Normalized outputs are equal.",
                isReportable: false,
                metadata: .init(sender: self)
            )
        } else if normalizedEnhancedOutput.contains(normalizedOriginalInput) {
            exception = .init(
                "Enhanced output contains original input.",
                isReportable: false,
                userInfo: [
                    "EnhancedTranslationOutput": enhancedOutput,
                    "OriginalTranslationInput": translation.input.value,
                ],
                metadata: .init(sender: self)
            )
        } else if normalizedOriginalOutput.count > normalizedEnhancedOutput.count {
            exception = .init(
                "Original output is longer than enhanced version.",
                isReportable: false,
                userInfo: [
                    "EnhancedTranslationOutput": enhancedOutput,
                    "OriginalTranslationOutput": translation.output,
                ],
                metadata: .init(sender: self)
            )
        } else if translation.output.count != enhancedOutput.count,
                  translation.output.hasPrefix(
                      enhancedOutput.halfOfWhitespaceSeparatedComponents
                  ) {
            exception = .init(
                "Mismatched terminator in enhanced output.",
                isReportable: false,
                userInfo: [
                    "EnhancedTranslationOutput": enhancedOutput,
                    "OriginalTranslationOutput": translation.output,
                ],
                metadata: .init(sender: self)
            )
        }

        if exception == nil {
            exception = await getLanguageConfidenceException(
                for: translation,
                enhancedOutput: enhancedOutput
            )
        }

        if let exception {
            cachedEnhancedOutputValidationResults.wrappedValue[cacheKey] = exception
            throw exception
        }
    }
}

private extension String {
    var halfOfWhitespaceSeparatedComponents: String {
        let components = components(separatedBy: " ")
        return String(components[0 ... components.count / 2].joined(separator: " "))
    }

    var normalized: String {
        lowercasedTrimmingWhitespaceAndNewlines
    }
}

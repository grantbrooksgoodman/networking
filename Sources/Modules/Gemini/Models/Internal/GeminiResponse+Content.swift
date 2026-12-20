//
//  GeminiResponse+Content.swift
//
//  Created by Grant Brooks Goodman.
//  Copyright © NEOTechnica Corporation. All rights reserved.
//

/* Native */
import Foundation

extension GeminiResponse.Candidate {
    struct Content: Decodable {
        // MARK: - Properties

        let parts: [Part]?

        // MARK: - Computed Properties

        var concatenatedText: String? {
            guard let parts else { return nil }
            return parts.compactMap(\.text).joined()
        }
    }
}

extension GeminiResponse.Candidate.Content {
    struct Part: Decodable {
        let text: String?
    }
}

//
//  GeminiResponse.swift
//
//  Created by Grant Brooks Goodman.
//  Copyright © NEOTechnica Corporation. All rights reserved.
//

/* Native */
import Foundation

struct GeminiResponse: Decodable {
    let candidates: [Candidate]?
}

extension GeminiResponse {
    struct Candidate: Decodable {
        let content: Content?
    }
}

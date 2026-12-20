//
//  Networking+CommonExtensions.swift
//
//  Created by Grant Brooks Goodman.
//  Copyright © NEOTechnica Corporation. All rights reserved.
//

/* Native */
import Foundation

/* Proprietary */
import AppSubsystem

extension Networking {
    // MARK: - Properties

    private static let _isReadWriteEnabled = LockIsolated(true)

    // MARK: - Computed Properties

    static var isReadWriteEnabled: Bool {
        get { _isReadWriteEnabled.wrappedValue }
        set { _isReadWriteEnabled.wrappedValue = newValue }
    }

    // MARK: - Methods

    static func cacheExpiryMilliseconds(for startDate: Date) -> Int {
        @Dependency(\.currentCalendar) var calendar: Calendar
        let milliseconds = abs(
            calendar.dateComponents(
                [.nanosecond],
                from: startDate,
                to: .now
            ).nanosecond ?? 0
        ) / 1_000_000

        return milliseconds < 250 ? 250 + milliseconds : milliseconds
    }
}

//
//  NetworkActivityViewModifier.swift
//
//  Created by Grant Brooks Goodman.
//  Copyright © NEOTechnica Corporation. All rights reserved.
//

/* Native */
import Foundation
import SwiftUI

/* Proprietary */
import AppSubsystem

private struct NetworkActivityViewModifier: ViewModifier {
    // MARK: - Constants Accessors

    private typealias Floats = AppConstants.CGFloats.NetworkActivityViewModifier

    // MARK: - Body

    func body(content: Content) -> some View {
        ZStack {
            content
            GeometryReader { proxy in
                VStack {
                    NetworkActivityIndicator(
                        .init(
                            initialState: .init(),
                            reducer: NetworkActivityIndicatorReducer()
                        )
                    )
                    
                    Spacer()
                }
                .frame(maxWidth: .infinity)
                // The safe area may not inset the indicator
                // from the top edge of the screen.
                .padding(.top, max(
                    0,
                    Floats.minimumTopEdgeDistance - proxy.frame(in: .global).minY
                ))
            }
        }
    }
}

public extension View {
    /// Overlays a network activity indicator on the view.
    ///
    /// Apply this modifier to your root view to display
    /// an activity indicator whenever a networking
    /// operation is in progress. The indicator appears at
    /// the top of the view, keeping a minimum distance from
    /// the top edge of the screen:
    ///
    /// ```swift
    /// ContentView()
    ///     .indicatesNetworkActivity()
    /// ```
    func indicatesNetworkActivity() -> some View {
        modifier(NetworkActivityViewModifier())
    }
}

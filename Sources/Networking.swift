//
//  Networking.swift
//
//  Created by Grant Brooks Goodman.
//  Copyright © NEOTechnica Corporation. All rights reserved.
//

/* Native */
import Foundation

/* Proprietary */
import AppSubsystem

/* 3rd-party */
import FirebaseCore
import FirebaseDatabase

// MARK: - Networking

/// A framework for integrating backend services into
/// iOS apps.
///
/// Networking provides a unified interface for
/// authentication, database access, cloud storage,
/// and hosted translation – backed by Firebase and
/// configurable through delegate protocols.
///
/// ## Bootstrapping
///
/// Call ``initialize()`` once at app launch, typically
/// inside your `App` initializer, after configuring
/// AppSubsystem:
///
/// ```swift
/// @main
/// struct MyApp: App {
///     init() {
///         AppSubsystem.initialize(...)
///         Networking.initialize()
///     }
///
///     var body: some Scene { ... }
/// }
/// ```
///
/// ## Accessing Services
///
/// After initialization, use the ``@Dependency``
/// property wrapper to access networking services:
///
/// ```swift
/// @Dependency(\.networking) var networking: NetworkServices
///
/// let values: [String: Any] = try await networking.database.getValues(
///     at: "users/123"
/// )
/// ```
///
/// ## Customization via Delegates
///
/// Default behavior can be replaced by registering
/// custom delegates on ``config``. Sensible defaults
/// are provided out of the box for all services:
///
/// ```swift
/// Networking.config.register(
///     databaseDelegate: myDatabaseDelegate,
///     storageDelegate: myStorageDelegate
/// )
/// ```
public enum Networking {
    /* MARK: Properties */

    /// The shared configuration for the Networking
    /// framework.
    ///
    /// Use this property to register custom delegates,
    /// read the current environment, or configure
    /// translation settings. The configuration is
    /// available as soon as ``initialize()`` has been
    /// called.
    public static let config = Config.shared

    /// The default timeout duration applied to database and
    /// storage operations when no explicit value is provided.
    ///
    /// This constant is the single source of truth for the
    /// hard-coded ten-second default that appears across all
    /// ``DatabaseDelegate`` and ``StorageDelegate`` convenience
    /// overloads.
    public static let defaultOperationTimeout = Duration.seconds(10)

    private static let _didInitialize = LockIsolated(false)

    /* MARK: Computed Properties */

    private static var didInitialize: Bool {
        get { _didInitialize.wrappedValue }
        set { _didInitialize.wrappedValue = newValue }
    }

    /* MARK: Initialize */

    /// Configures the framework and prepares all
    /// internal services for use.
    ///
    /// Call this method once at app launch. It initializes
    /// the Firebase backend, registers Developer Mode
    /// actions, starts network health monitoring, and
    /// begins observing read/write enablement status.
    /// Monitoring begins in background tasks and does not
    /// block launch.
    ///
    /// - Important: This method must be called on the
    ///   main actor. Accessing ``config`` before calling
    ///   this method results in a fatal error.
    @MainActor
    public static func initialize() {
        FirebaseApp.configure()
        didInitialize = true

        DevModeService.insertAction(
            .networkingOptionsAction,
            at: 0
        )

        Task(priority: .background) {
            config.healthDelegate.startMonitoring()
        }

        Task(priority: .background) { @MainActor in
            await ReadWriteEnablementStatusService
                .shared
                .listenForReadWriteEnablementStatusChanges()
        }
    }

    /// Enables or disables verbose Firebase diagnostic logging.
    ///
    /// When enabled, the Realtime Database SDK logs its connect,
    /// authenticate, and listen activity, and the Firebase core
    /// logger is raised to its most detailed level.
    ///
    /// - Parameter enabled: A Boolean value that determines whether
    ///   verbose logging is enabled.
    ///
    /// - Important: Realtime Database logging can only be configured
    ///   before the first database operation, so call this
    ///   immediately after ``initialize()`` and before any read,
    ///   write, or prewarm.
    @MainActor
    public static func setVerboseFirebaseLoggingEnabled(
        _ enabled: Bool
    ) {
        FirebaseDatabase.Database.setLoggingEnabled(enabled)
        FirebaseConfiguration.shared.setLoggerLevel(
            enabled ? .debug : .notice
        )
    }
}

// MARK: - Config

public extension Networking {
    /// The configuration object for the Networking
    /// framework.
    ///
    /// Access the shared instance through
    /// ``Networking/config``. The configuration manages
    /// the active network environment, delegate
    /// registrations, and translation enhancement
    /// settings.
    ///
    /// Delegates with sensible defaults are provided
    /// automatically. To supply a custom conformance,
    /// use ``register(activityIndicatorDelegate:authDelegate:databaseDelegate:geminiAPIKeyDelegate:healthDelegate:hostedTranslationDelegate:storageDelegate:)``
    /// or one of the individual registration methods:
    ///
    /// ```swift
    /// Networking.config.registerDatabaseDelegate(
    ///     myDatabaseDelegate
    /// )
    /// ```
    struct Config: Sendable {
        /* MARK: Properties */

        fileprivate static let shared = Config()

        // Delegate protocols without a `Sendable` requirement place
        // no guarantee on their conformers, so the claim is made
        // explicitly here rather than inferred from the lock.
        private let _activityIndicatorDelegate = UncheckedLockIsolated<NetworkActivityIndicatorDelegate>(DefaultNetworkActivityIndicatorDelegate())
        private let _authDelegate = UncheckedLockIsolated<AuthDelegate>(Auth())
        private let _databaseDelegate = UncheckedLockIsolated<DatabaseDelegate>(Database())
        private let _enhancedTranslationStatusVerbosity = LockIsolated<EnhancedTranslationStatusVerbosity?>(nil)
        private let _geminiAPIKeyDelegate = UncheckedLockIsolated<GeminiAPIKeyDelegate?>(nil)
        private let _healthDelegate = LockIsolated<NetworkHealthDelegate>(NetworkHealthService.shared)
        private let _hostedTranslationDelegate = LockIsolated<any HostedTranslationDelegate>(HostedTranslationService.shared)
        private let _isEnhancedDialogTranslationEnabled = LockIsolated(false)
        private let _networkHealthConfiguration = LockIsolated(NetworkHealthConfiguration.default)
        private let _storageDelegate = LockIsolated<StorageDelegate>(Storage())

        /* MARK: Computed Properties */

        /// The verbosity level for AI-enhanced
        /// translation status messages.
        ///
        /// When non-`nil`, this value controls the
        /// detail shown in status indicators during
        /// AI-enhanced translations. The default is
        /// `nil`, which disables status messages.
        ///
        /// To change this value, call
        /// ``setEnhancedTranslationStatusVerbosity(_:)``.
        public var enhancedTranslationStatusVerbosity: EnhancedTranslationStatusVerbosity? {
            _enhancedTranslationStatusVerbosity.wrappedValue
        }

        /// The active network environment.
        ///
        /// This value determines which backend
        /// environment the app communicates with. It
        /// persists across launches using
        /// persistent storage. The default is
        /// ``NetworkEnvironment/production``.
        ///
        /// To change the environment, call
        /// ``setEnvironment(_:)``.
        public var environment: NetworkEnvironment {
            Persistent(.networkEnvironment).wrappedValue ?? .production
        }

        /// A Boolean value that indicates whether system
        /// dialog translations are enhanced with
        /// artificial intelligence.
        ///
        /// When this value is `true`, dialogs presented
        /// through AlertKit use AI-enhanced translations
        /// powered by the Gemini API. The default is
        /// `false`.
        ///
        /// To change this value, call
        /// ``setIsEnhancedDialogTranslationEnabled(_:)``.
        public var isEnhancedDialogTranslationEnabled: Bool {
            _isEnhancedDialogTranslationEnabled.wrappedValue
        }

        /// The active network health estimation
        /// configuration.
        ///
        /// This value controls the scoring parameters
        /// used by the health estimator, including
        /// channel weights, ramp anchors, and tier
        /// boundaries. The default configuration is
        /// suitable for most use cases.
        ///
        /// To change this value, call
        /// ``setNetworkHealthConfiguration(_:)``.
        public var networkHealthConfiguration: NetworkHealthConfiguration {
            _networkHealthConfiguration.wrappedValue
        }

        package var activityIndicatorDelegate: NetworkActivityIndicatorDelegate {
            _activityIndicatorDelegate.wrappedValue
        }

        package var authDelegate: AuthDelegate {
            _authDelegate.wrappedValue
        }

        package var databaseDelegate: DatabaseDelegate {
            _databaseDelegate.wrappedValue
        }

        package var geminiAPIKeyDelegate: GeminiAPIKeyDelegate? {
            _geminiAPIKeyDelegate.wrappedValue
        }

        package var healthDelegate: NetworkHealthDelegate {
            _healthDelegate.wrappedValue
        }

        package var hostedTranslationDelegate: any HostedTranslationDelegate {
            _hostedTranslationDelegate.wrappedValue
        }

        package var storageDelegate: StorageDelegate {
            _storageDelegate.wrappedValue
        }

        /* MARK: Init */

        private init() {
            guard Networking.didInitialize else {
                fatalError("Networking.initialize() must be called at app launch")
            }
        }

        /* MARK: Set Environment */

        /// Sets the active network environment.
        ///
        /// The new value is persisted to storage
        /// and takes effect immediately for subsequent
        /// network operations. Database and storage
        /// paths that use environment-scoped prefixes
        /// will resolve against the new environment.
        ///
        /// - Parameter environment: The environment to
        ///   activate.
        public func setEnvironment(
            _ environment: NetworkEnvironment
        ) {
            @Persistent(.networkEnvironment) var persistedValue: NetworkEnvironment?
            persistedValue = environment
        }

        /* MARK: Enhanced Translation Configuration */

        /// Sets the verbosity level for AI-enhanced
        /// translation status messages.
        ///
        /// Pass an
        /// ``EnhancedTranslationStatusVerbosity``
        /// value to control the detail shown in status
        /// indicators, or pass `nil` to disable status
        /// messages entirely.
        ///
        /// - Parameter enhancedTranslationStatusVerbosity:
        ///   The verbosity level to use, or `nil` to
        ///   disable status messages.
        public func setEnhancedTranslationStatusVerbosity(
            _ enhancedTranslationStatusVerbosity: EnhancedTranslationStatusVerbosity?
        ) {
            _enhancedTranslationStatusVerbosity.wrappedValue = enhancedTranslationStatusVerbosity
        }

        /// Sets whether system dialog translations are
        /// enhanced with artificial intelligence.
        ///
        /// - Parameter isEnhancedDialogTranslationEnabled:
        ///   A Boolean value that determines whether
        ///   AI enhancement is applied to dialog
        ///   translations.
        public func setIsEnhancedDialogTranslationEnabled(
            _ isEnhancedDialogTranslationEnabled: Bool
        ) {
            _isEnhancedDialogTranslationEnabled.wrappedValue = isEnhancedDialogTranslationEnabled
        }

        /// Sets the network health estimation
        /// configuration.
        ///
        /// - Parameter networkHealthConfiguration: The
        ///   configuration to use.
        public func setNetworkHealthConfiguration(
            _ networkHealthConfiguration: NetworkHealthConfiguration
        ) {
            _networkHealthConfiguration.wrappedValue = networkHealthConfiguration
        }

        /* MARK: Delegate Registration */

        /// Registers one or more custom delegates in a
        /// single call.
        ///
        /// Each non-`nil` argument replaces the
        /// corresponding default delegate. Arguments
        /// left as `nil` are unchanged.
        ///
        /// ```swift
        /// Networking.config.register(
        ///     authDelegate: myAuthDelegate,
        ///     databaseDelegate: myDatabaseDelegate
        /// )
        /// ```
        ///
        /// For registering a single delegate, you can
        /// also use the corresponding convenience method
        /// – for example,
        /// ``registerAuthDelegate(_:)``.
        ///
        /// - Parameters:
        ///   - activityIndicatorDelegate: A custom
        ///     network activity indicator delegate.
        ///   - authDelegate: A custom authentication
        ///     delegate.
        ///   - databaseDelegate: A custom database
        ///     delegate.
        ///   - geminiAPIKeyDelegate: A custom Gemini
        ///     API key delegate.
        ///   - healthDelegate: A custom network health
        ///     delegate.
        ///   - hostedTranslationDelegate: A custom
        ///     hosted translation delegate.
        ///   - storageDelegate: A custom storage
        ///     delegate.
        ///
        /// - Important: At least one non-`nil` argument must be
        ///   provided. Passing all `nil` values triggers an
        ///   assertion failure in debug builds.
        public func register(
            activityIndicatorDelegate: NetworkActivityIndicatorDelegate? = nil,
            authDelegate: AuthDelegate? = nil,
            databaseDelegate: DatabaseDelegate? = nil,
            geminiAPIKeyDelegate: GeminiAPIKeyDelegate? = nil,
            healthDelegate: NetworkHealthDelegate? = nil,
            hostedTranslationDelegate: HostedTranslationDelegate? = nil,
            storageDelegate: StorageDelegate? = nil
        ) {
            guard activityIndicatorDelegate != nil ||
                authDelegate != nil ||
                databaseDelegate != nil ||
                geminiAPIKeyDelegate != nil ||
                healthDelegate != nil ||
                hostedTranslationDelegate != nil ||
                storageDelegate != nil else {
                assertionFailure("No delegates provided in arguments.")
                return
            }

            if let activityIndicatorDelegate { _activityIndicatorDelegate.wrappedValue = activityIndicatorDelegate }
            if let authDelegate { _authDelegate.wrappedValue = authDelegate }
            if let databaseDelegate { _databaseDelegate.wrappedValue = databaseDelegate }
            if let geminiAPIKeyDelegate { _geminiAPIKeyDelegate.wrappedValue = geminiAPIKeyDelegate }
            if let healthDelegate { _healthDelegate.wrappedValue = healthDelegate }
            if let hostedTranslationDelegate { _hostedTranslationDelegate.wrappedValue = hostedTranslationDelegate }
            if let storageDelegate { _storageDelegate.wrappedValue = storageDelegate }
        }

        /// Registers a custom network activity indicator
        /// delegate.
        ///
        /// - Parameter activityIndicatorDelegate: The
        ///   delegate to register.
        ///
        /// - SeeAlso: ``NetworkActivityIndicatorDelegate``
        public func registerActivityIndicatorDelegate(
            _ activityIndicatorDelegate: NetworkActivityIndicatorDelegate
        ) {
            register(activityIndicatorDelegate: activityIndicatorDelegate)
        }

        /// Registers a custom authentication delegate.
        ///
        /// - Parameter authDelegate: The delegate to
        ///   register.
        ///
        /// - SeeAlso: ``AuthDelegate``
        public func registerAuthDelegate(
            _ authDelegate: AuthDelegate
        ) {
            register(authDelegate: authDelegate)
        }

        /// Registers a custom network health delegate.
        ///
        /// - Parameter healthDelegate: The delegate to
        ///   register.
        ///
        /// - SeeAlso: ``NetworkHealthDelegate``
        public func registerHealthDelegate(
            _ healthDelegate: NetworkHealthDelegate
        ) {
            register(healthDelegate: healthDelegate)
        }

        /// Registers a custom hosted translation
        /// delegate.
        ///
        /// - Parameter hostedTranslationDelegate: The
        ///   delegate to register.
        ///
        /// - SeeAlso: ``HostedTranslationDelegate``
        public func registerHostedTranslationDelegate(
            _ hostedTranslationDelegate: HostedTranslationDelegate
        ) {
            register(hostedTranslationDelegate: hostedTranslationDelegate)
        }

        /// Registers a custom database delegate.
        ///
        /// - Parameter databaseDelegate: The delegate
        ///   to register.
        ///
        /// - SeeAlso: ``DatabaseDelegate``
        public func registerDatabaseDelegate(
            _ databaseDelegate: DatabaseDelegate
        ) {
            register(databaseDelegate: databaseDelegate)
        }

        /// Registers a custom Gemini API key delegate.
        ///
        /// - Parameter geminiAPIKeyDelegate: The
        ///   delegate to register.
        ///
        /// - SeeAlso: ``GeminiAPIKeyDelegate``
        public func registerGeminiAPIKeyDelegate(
            _ geminiAPIKeyDelegate: GeminiAPIKeyDelegate
        ) {
            register(geminiAPIKeyDelegate: geminiAPIKeyDelegate)
        }

        /// Registers a custom storage delegate.
        ///
        /// - Parameter storageDelegate: The delegate to
        ///   register.
        ///
        /// - SeeAlso: ``StorageDelegate``
        public func registerStorageDelegate(
            _ storageDelegate: StorageDelegate
        ) {
            register(storageDelegate: storageDelegate)
        }
    }
}

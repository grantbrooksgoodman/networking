//
//  CoreDatabase.swift
//
//  Created by Grant Brooks Goodman.
//  Copyright © NEOTechnica Corporation. All rights reserved.
//

// swiftlint:disable file_length type_body_length

/* Native */
import Foundation

/* Proprietary */
import AppSubsystem

/* 3rd-party */
import FirebaseDatabase

/// An in-memory cache for database query results.
///
/// `CoreDatabaseStore` stores ``DataSample`` instances
/// keyed by their database path. Expired samples are
/// automatically discarded on retrieval.
///
/// The database implementation uses this store internally
/// to support ``CacheStrategy`` behavior. You can also
/// interact with the store directly to manage cached
/// data:
///
/// ```swift
/// // Remove a specific cached value.
/// CoreDatabaseStore.removeValue(forKey: "users/123")
///
/// // Clear all cached data.
/// CoreDatabaseStore.clearStore()
/// ```
public enum CoreDatabaseStore {
    // MARK: - Properties

    private nonisolated(unsafe) static let lock: UnsafeMutablePointer<os_unfair_lock> = {
        let pointer = UnsafeMutablePointer<os_unfair_lock>.allocate(capacity: 1)
        pointer.initialize(to: os_unfair_lock())
        return pointer
    }()

    private nonisolated(unsafe) static var store = [String: DataSample]()

    // MARK: - Methods

    /// Stores a data sample in the cache for the
    /// specified key.
    ///
    /// - Parameters:
    ///   - value: The data sample to store.
    ///   - key: The cache key, typically a database path.
    public static func addValue(
        _ value: DataSample,
        forKey key: String
    ) {
        os_unfair_lock_lock(lock)
        store[key] = value
        os_unfair_lock_unlock(lock)
    }

    /// Stores multiple data samples in the cache in a
    /// single operation.
    ///
    /// - Parameter values: A dictionary of data samples
    ///   keyed by their cache keys.
    public static func addValues(_ values: [String: DataSample]) {
        guard !values.isEmpty else { return }
        os_unfair_lock_lock(lock)
        store.merge(values) { _, new in new }
        os_unfair_lock_unlock(lock)
    }

    /// Removes all cached data samples from the store.
    public static func clearStore() {
        os_unfair_lock_lock(lock)
        store.removeAll()
        os_unfair_lock_unlock(lock)
    }

    /// Removes all data samples that do not satisfy the
    /// given predicate.
    ///
    /// - Parameter isIncluded: A closure that takes a
    ///   key-value pair and returns `true` if the pair
    ///   should remain in the store.
    public static func filter(
        _ isIncluded: (Dictionary<String, DataSample>.Element) -> Bool
    ) {
        os_unfair_lock_lock(lock)
        store = store.filter { isIncluded($0) }
        os_unfair_lock_unlock(lock)
    }

    /// Returns the cached data for the specified key, or
    /// `nil` if no unexpired sample exists.
    ///
    /// If the stored sample has expired, it is
    /// automatically removed from the store.
    ///
    /// - Parameter key: The cache key to look up.
    ///
    /// - Returns: The cached data, or `nil` if no valid
    ///   sample exists.
    public static func getValue(forKey key: String) -> Any? {
        os_unfair_lock_lock(lock)

        guard let sample = store[key],
              !sample.isExpired,
              !(sample.data is NSNull) else {
            store[key] = nil
            os_unfair_lock_unlock(lock)
            return nil
        }

        let data = sample.data
        os_unfair_lock_unlock(lock)

        Logger.log(
            "Returning stored value for data at path \"\(key)\".",
            domain: .caches,
            sender: self
        )

        return data
    }

    /// Removes the cached data sample for the specified
    /// key.
    ///
    /// - Parameter key: The cache key to remove.
    public static func removeValue(forKey key: String) {
        os_unfair_lock_lock(lock)
        store[key] = nil
        os_unfair_lock_unlock(lock)
    }
}

final class CoreDatabase: @unchecked Sendable {
    // MARK: - Dependencies

    @Dependency(\.firebaseDatabase) private var firebaseDatabase: DatabaseReference

    // MARK: - Properties

    /// Boxed output because `Any?` payloads are not `Sendable`.
    private static let coalescer = Coalescer<String, UncheckedSendable<Any?>, Exception>()

    private let _globalCacheStrategy = LockIsolated<CacheStrategy?>(nil)

    // MARK: - Computed Properties

    private var globalCacheStrategy: CacheStrategy? {
        get { _globalCacheStrategy.wrappedValue }
        set {
            _globalCacheStrategy
                .projectedValue
                .withValue { $0 = newValue }
        }
    }

    // MARK: - ID Key Generation

    func generateKey(for path: String) -> String? {
        // swiftformat:disable acronyms
        firebaseDatabase.child(path).childByAutoId().key
        // swiftformat:enable acronyms
    }

    // MARK: - Global Cache Strategy

    func setGlobalCacheStrategy(
        _ globalCacheStrategy: CacheStrategy?
    ) {
        self.globalCacheStrategy = globalCacheStrategy
    }

    // MARK: - Prewarming

    func awaitRealtimeConnection(
        timeout: Duration
    ) async -> Bool {
        // Boxed for Sendable capture in the concurrent finish() below,
        // mirroring observe()'s handling of the reference.
        let connectedReference = UncheckedSendable(
            firebaseDatabase
                .database
                .reference(withPath: ".info/connected")
        )

        // (observer handle, whether the continuation has resumed)
        let state = LockIsolated<(handle: DatabaseHandle?, didFinish: Bool)>((nil, false))
        return await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            @Sendable
            func finish(_ connected: Bool) {
                let handleToRemove: DatabaseHandle?? = state.projectedValue.withValue { current in
                    guard !current.didFinish else {
                        return DatabaseHandle??.none
                    }

                    current.didFinish = true
                    return .some(current.handle)
                }

                // .none => already finished; do nothing.
                guard case let .some(handle) = handleToRemove else { return }
                if let handle {
                    connectedReference
                        .wrappedValue
                        .removeObserver(withHandle: handle)
                }

                continuation.resume(returning: connected)
            }

            let handle = connectedReference.wrappedValue.observe(
                .value
            ) { snapshot in
                guard (snapshot.value as? Bool) == true else { return }
                finish(true)
            }

            // If the connection reported true before the handle was stored,
            // finish() could not remove the observer; detach it here.
            let didFinishBeforeStore = state.projectedValue.withValue { current -> Bool in
                guard !current.didFinish else { return true }
                current.handle = handle
                return false
            }

            if didFinishBeforeStore {
                connectedReference
                    .wrappedValue
                    .removeObserver(withHandle: handle)
            }

            Task {
                try? await Task.sleep(for: timeout)
                finish(false)
            }
        }
    }

    func prewarm() {
        Logger.log(
            "Prewarming database connection.",
            domain: .Networking.database,
            sender: self
        )

        // Retain a persistent observer on the special .info/connected
        // location until the realtime socket first reports connected, then
        // detach. A one-shot observeSingleEvent fires on the immediate local
        // "false" and detaches, which does not hold the connection
        // establishing; a retained observer forces the SDK to open and keep
        // the authenticated socket from launch, so it is ready sooner for the
        // first writes and for the observers that stream fresh data. Long-
        // lived connection tracking is owned by ConnectionStabilityObserver,
        // so this releases as soon as the connection is up.
        let observerHandle = LockIsolated<DatabaseHandle?>(nil)
        let handle = firebaseDatabase
            .database
            .reference(withPath: ".info/connected")
            .observe(.value) { [weak self] snapshot in
                guard let self,
                      (snapshot.value as? Bool) == true else { return }

                // Atomically take the handle so only the first connected
                // event detaches, and re-entrant events see nil.
                let handleToRemove: DatabaseHandle? = observerHandle.projectedValue.withValue { handle in
                    let currentHandle = handle
                    handle = nil
                    return currentHandle
                }

                guard let handleToRemove else { return }
                firebaseDatabase
                    .database
                    .reference(withPath: ".info/connected")
                    .removeObserver(withHandle: handleToRemove)
            }

        observerHandle.wrappedValue = handle
    }

    // MARK: - Data Integrity Validation

    func isEncodable(_ value: Any) -> Bool {
        let array = value as? [Any]
        let nsArray = value as? NSArray

        let dictionary = value as? [AnyHashable: Any]
        let nsDictionary = value as? NSDictionary

        let null = value as? NSNull

        let number = value as? Float
        let nsNumber = value as? NSNumber

        let string = value as? String
        let nsString = value as? NSString

        let compiled: [Any?] = [
            array,
            nsArray,
            dictionary,
            nsDictionary,
            null,
            number,
            nsNumber,
            string,
            nsString,
        ]

        if let array {
            guard array.allSatisfy({ isEncodable($0) }) else { return false }
        }

        if let nsArray {
            guard nsArray.allSatisfy({ isEncodable($0) }) else { return false }
        }

        if let dictionary {
            guard dictionary.values.allSatisfy({ isEncodable($0) }) else { return false }
        }

        if let nsDictionary {
            guard nsDictionary.allValues.allSatisfy({ isEncodable($0) }) else { return false }
        }

        return !compiled.allSatisfy { $0 == nil }
    }

    // MARK: - Atomic Increment

    func increment(
        at path: String,
        by delta: Int,
        prependingEnvironment: Bool,
        timeout duration: Duration
    ) async throws(Exception) {
        let path = prependingEnvironment ? path.prependingCurrentEnvironment : path

        try await GuardedOperation.run(
            timeout: duration,
            recordsCensoredSampleOnTimeout: true,
            showsActivityIndicator: true,
            sender: self
        ) { healthToken, settle in
            Logger.log(
                "Incrementing value at path \"\(path)\" by \(delta).",
                domain: .Networking.database,
                sender: self
            )

            let healthStartTime = Date.now
            self.firebaseDatabase.child(path).setValue(
                ServerValue.increment(NSNumber(value: delta)),
                withCompletionBlock: { error, _ in
                    let exception = error.map {
                        Exception(
                            $0,
                            metadata: .init(sender: self)
                        )
                    }

                    HealthEvidence.record(
                        error: exception,
                        startTime: healthStartTime,
                        token: healthToken
                    )

                    guard let exception else {
                        return settle(.success(nil))
                    }

                    settle(.failure(exception))
                }
            )
        }

        // Server-side increment produces an unknown local
        // result; invalidate the cache so the next read
        // fetches fresh.
        CoreDatabaseStore.removeValue(forKey: path)
    }

    // MARK: - Observation

    func observe(
        path: String,
        prependingEnvironment: Bool
    ) -> AsyncThrowingStream<Any, any Error> {
        let path = prependingEnvironment ? path.prependingCurrentEnvironment : path
        let (stream, continuation) = AsyncThrowingStream<Any, any Error>.makeStream(
            bufferingPolicy: .unbounded
        )

        guard Networking.isReadWriteEnabled else {
            continuation.finish(
                throwing: Exception.Networking.readWriteAccessDisabled(
                    .init(sender: self)
                )
            )

            return stream
        }

        Logger.log(
            "Started observing values at path \"\(path)\".",
            domain: .Networking.database,
            sender: self
        )

        // The indicator reflects the initial connection; it is
        // cleared once the first snapshot arrives or the
        // observation terminates, whichever comes first.
        Networking.config.activityIndicatorDelegate.show()

        @LockIsolated
        var didHideActivity = false
        @Sendable
        func hideActivityIfNeeded() {
            let shouldHide = $didHideActivity.withValue { hidden -> Bool in
                guard !hidden else { return false }
                hidden = true
                return true
            }

            guard shouldHide else { return }
            Networking.config.activityIndicatorDelegate.hide()
        }

        let databaseReference = firebaseDatabase.child(path)
        let observerHandle = databaseReference.observe(.value) { snapshot in
            hideActivityIfNeeded()

            guard !self.isEmpty(snapshot.value),
                  let value = snapshot.value else {
                return continuation.finish(
                    throwing: Exception(
                        "No value exists at the specified key path.",
                        userInfo: ["Path": path],
                        metadata: .init(sender: self)
                    )
                )
            }

            CoreDatabaseStore.addValue(
                .init(
                    data: value,
                    expiresAfter: .milliseconds(
                        Networking.cacheExpiryMilliseconds(for: .now)
                    )
                ),
                forKey: path
            )

            continuation.yield(value)
        } withCancel: { error in
            hideActivityIfNeeded()
            continuation.finish(
                throwing: Exception(
                    error,
                    metadata: .init(sender: self)
                )
            )
        }

        // Boxed to cross into the @Sendable termination handler.
        let _databaseReference = UncheckedSendable(databaseReference)
        continuation.onTermination = { _ in
            hideActivityIfNeeded()

            Logger.log(
                "Stopped observing values at path \"\(path)\".",
                domain: .Networking.database,
                sender: self
            )

            _databaseReference
                .wrappedValue
                .removeObserver(withHandle: observerHandle)
        }

        return stream
    }

    // MARK: - Perform Operation

    func performOperation(
        _ operation: DatabaseOperation,
        prependingEnvironment: Bool,
        timeout duration: Duration
    ) async throws(Exception) -> Any? {
        let resolvedOperation = operation.resolvingAdaptiveCacheStrategy()
        let resolvedGlobalRawValue = globalCacheStrategy.map(\.resolved.rawValue) ?? ""

        let result = try await Self.coalescer.submitUnlessCancelled(
            String.fromCurrentEditorContext(
                sender: self
            ) + "/" + (
                resolvedOperation.encodedHash
                    + resolvedGlobalRawValue
                    + prependingEnvironment.description
                    + duration.description
            ).encodedHash
        ) { [weak self] () async throws(Exception) -> UncheckedSendable<Any?> in
            guard let self else {
                throw Exception(
                    "Service has been deallocated.",
                    metadata: .init(sender: Self.self)
                )
            }

            return try await UncheckedSendable(_performOperation(
                resolvedOperation,
                prependingEnvironment: prependingEnvironment,
                timeout: duration
            ))
        }

        guard let result else {
            throw .cancelled(metadata: .init(sender: self))
        }

        return result.wrappedValue
    }

    private func _performOperation(
        _ operation: DatabaseOperation,
        prependingEnvironment: Bool,
        timeout duration: Duration
    ) async throws(Exception) -> Any? {
        try await GuardedOperation.run(
            timeout: duration,
            recordsCensoredSampleOnTimeout: true,
            showsActivityIndicator: true,
            sender: self
        ) { healthToken, settle in
            Task {
                do throws(Exception) {
                    let result: Any? = switch operation {
                    case let .getValues(
                        atPath: path,
                        cacheStrategy: cacheStrategy
                    ):
                        try await self.getValues(
                            at: prependingEnvironment ? path.prependingCurrentEnvironment : path,
                            cacheStrategy: (self.globalCacheStrategy ?? cacheStrategy).resolved,
                            healthToken: healthToken
                        )

                    case let .queryValues(
                        atPath: path,
                        strategy: strategy,
                        cacheStrategy: cacheStrategy
                    ):
                        try await self.queryValues(
                            at: prependingEnvironment ? path.prependingCurrentEnvironment : path,
                            strategy: strategy,
                            cacheStrategy: (self.globalCacheStrategy ?? cacheStrategy).resolved,
                            healthToken: healthToken
                        )

                    case let .setValue(
                        value,
                        forKey: key
                    ):
                        try await self.setValue(
                            value,
                            forKey: prependingEnvironment ? key.prependingCurrentEnvironment : key,
                            healthToken: healthToken
                        )

                    case let .updateChildValues(
                        forKey: key,
                        withData: data
                    ):
                        try await self.updateChildValues(
                            forKey: prependingEnvironment ? key.prependingCurrentEnvironment : key,
                            with: data,
                            healthToken: healthToken
                        )
                    }

                    settle(.success(result))
                } catch {
                    settle(.failure(error))
                }
            }
        }
    }

    // MARK: - Transaction

    func runTransaction(
        at path: String,
        prependingEnvironment: Bool,
        timeout duration: Duration,
        _ block: @Sendable @escaping (Any?) -> Any?
    ) async throws(Exception) -> Any? {
        let path = prependingEnvironment ? path.prependingCurrentEnvironment : path

        let committedValue = try await GuardedOperation.run(
            timeout: duration,
            recordsCensoredSampleOnTimeout: true,
            showsActivityIndicator: true,
            sender: self
        ) { healthToken, settle in
            Logger.log(
                "Running transaction at path \"\(path)\".",
                domain: .Networking.database,
                sender: self
            )

            let healthStartTime = Date.now
            self.firebaseDatabase.child(path).runTransactionBlock { mutableData in
                let currentValue = self.isEmpty(mutableData.value) ? nil : mutableData.value
                mutableData.value = block(currentValue) as Any
                return .success(withValue: mutableData)
            } andCompletionBlock: { error, _, snapshot in
                let exception = error.map {
                    Exception(
                        $0,
                        metadata: .init(sender: self)
                    )
                }

                HealthEvidence.record(
                    error: exception,
                    startTime: healthStartTime,
                    token: healthToken
                )

                guard let exception else {
                    return settle(.success(
                        self.isEmpty(snapshot?.value) ? nil : snapshot?.value
                    ))
                }

                settle(.failure(exception))
            }
        }

        if let committedValue {
            CoreDatabaseStore.addValue(
                .init(
                    data: committedValue,
                    expiresAfter: .milliseconds(
                        Networking.cacheExpiryMilliseconds(for: .now)
                    )
                ),
                forKey: path
            )
        } else {
            CoreDatabaseStore.removeValue(forKey: path)
        }

        return committedValue
    }

    // MARK: - Value Retrieval

    private func getValues(
        at path: String,
        cacheStrategy: CacheStrategy,
        healthToken: HealthSampleToken
    ) async throws(Exception) -> Any? {
        var cachedValue: Any? {
            CoreDatabaseStore.getValue(forKey: path)
        }

        if cacheStrategy == .returnCacheFirst,
           let cachedValue {
            return cachedValue
        }

        Logger.log(
            "Getting values at path \"\(path)\".",
            domain: .Networking.database,
            sender: self
        )

        let getValuesStartDate = Date.now
        do {
            let values = try await _getValues(
                at: path,
                healthToken: healthToken
            )

            CoreDatabaseStore.addValue(
                .init(
                    data: values,
                    expiresAfter: .milliseconds(
                        Networking.cacheExpiryMilliseconds(for: getValuesStartDate)
                    )
                ),
                forKey: path
            )

            return values
        } catch {
            if cacheStrategy == .returnCacheOnFailure,
               let cachedValue {
                return cachedValue
            }

            throw error
        }
    }

    private func _getValues(
        at path: String,
        healthToken: HealthSampleToken
    ) async throws(Exception) -> Any {
        try await HealthEvidence.measure(
            token: healthToken
        ) { () async throws(Exception) -> Any in
            do {
                return try await withCheckedThrowingContinuation { continuation in
                    @LockIsolated
                    var didResume = false
                    var canResume: Bool {
                        $didResume.withValue {
                            guard !$0 else { return false }
                            $0 = true
                            return true
                        }
                    }

                    firebaseDatabase.child(path).observeSingleEvent(
                        of: .value
                    ) { snapshot in
                        guard !self.isEmpty(snapshot.value),
                              let value = snapshot.value else {
                            guard canResume else { return }
                            return continuation.resume(throwing: Exception(
                                "No value exists at the specified key path.",
                                userInfo: ["Path": path],
                                metadata: .init(sender: self)
                            ))
                        }

                        guard canResume else { return }
                        continuation.resume(returning: value)
                    } withCancel: { error in
                        guard canResume else { return }
                        continuation.resume(throwing: Exception(
                            error,
                            metadata: .init(sender: self)
                        ))
                    }
                }
            } catch let error as Exception {
                throw error
            } catch {
                throw Exception(
                    error,
                    metadata: .init(sender: self)
                )
            }
        }
    }

    private func queryValues(
        at path: String,
        strategy: QueryStrategy,
        cacheStrategy: CacheStrategy,
        healthToken: HealthSampleToken
    ) async throws(Exception) -> Any? {
        var cachedValue: Any? {
            CoreDatabaseStore.getValue(forKey: path)
        }

        if cacheStrategy == .returnCacheFirst,
           let cachedValue {
            return cachedValue
        }

        Logger.log(
            "Querying values at path \"\(path)\".",
            domain: .Networking.database,
            sender: self
        )

        let queryValuesStartDate = Date.now
        let reference = firebaseDatabase.child(path)
        let query: DatabaseQuery! = switch strategy {
        case let .first(limit): reference.queryLimited(toFirst: .init(limit))
        case let .last(limit): reference.queryLimited(toLast: .init(limit))
        }

        do throws(Exception) {
            let getDataResult = try await HealthEvidence.measure(
                token: healthToken
            ) { () async throws(Exception) -> DataSnapshot in
                do {
                    return try await query.getData()
                } catch {
                    throw Exception(
                        error,
                        metadata: .init(sender: self)
                    )
                }
            }

            guard !isEmpty(getDataResult.value),
                  let value = getDataResult.value else {
                throw Exception(
                    "No value exists at the specified key path.",
                    userInfo: ["Path": path],
                    metadata: .init(sender: self)
                )
            }

            CoreDatabaseStore.addValue(
                .init(
                    data: value,
                    expiresAfter: .milliseconds(Networking.cacheExpiryMilliseconds(for: queryValuesStartDate))
                ),
                forKey: path
            )

            return value
        } catch {
            guard cacheStrategy == .returnCacheOnFailure,
                  let cachedValue else { throw error }

            Logger.log(
                error,
                domain: .Networking.database
            )

            return cachedValue
        }
    }

    // MARK: - Value Setting

    private func setValue(
        _ value: Any,
        forKey key: String,
        healthToken: HealthSampleToken
    ) async throws(Exception) -> Any? {
        guard isEncodable(value) else {
            throw .Networking.invalidType(
                value: value,
                .init(sender: self)
            )
        }

        Logger.log(
            "Setting value \"\(value)\" for key \"\(key)\".",
            domain: .Networking.database,
            sender: self
        )

        try await HealthEvidence.measure(
            token: healthToken
        ) { () async throws(Exception) in
            do {
                _ = try await firebaseDatabase
                    .child(key)
                    .setValue(value)
            } catch {
                throw Exception(
                    error,
                    metadata: .init(sender: self)
                )
            }
        }

        CoreDatabaseStore.addValue(
            .init(
                data: value,
                expiresAfter: .milliseconds(
                    Networking.cacheExpiryMilliseconds(for: .now)
                )
            ),
            forKey: key
        )

        return nil
    }

    private func updateChildValues(
        forKey key: String,
        with data: [String: Any],
        healthToken: HealthSampleToken
    ) async throws(Exception) -> Any? {
        guard data.values.allSatisfy({ isEncodable($0) }) else {
            throw .Networking.invalidType(
                value: data,
                .init(sender: self)
            )
        }

        Logger.log(
            "Updating child values for key \"\(key)\" with \"\(data)\".",
            domain: .Networking.database,
            sender: self
        )

        try await HealthEvidence.measure(
            token: healthToken
        ) { () async throws(Exception) in
            do {
                _ = try await firebaseDatabase
                    .child(key)
                    .updateChildValues(data)
            } catch {
                throw Exception(
                    error,
                    metadata: .init(sender: self)
                )
            }
        }

        // When data keys contain "/" the payload is a multi-path
        // update (e.g. a fan-out anchored at the environment root).
        // Caching the partial dict at the anchor key would poison
        // reads for the entire subtree. Cache each resolved leaf
        // path individually instead.
        if data.keys.contains(where: { $0.contains("/") }) {
            let expiryMilliseconds = Networking.cacheExpiryMilliseconds(for: .now)
            var resolved = [String: DataSample]()
            for (childKey, value) in data where !(value is NSNull) {
                resolved["\(key)/\(childKey)"] = .init(
                    data: value,
                    expiresAfter: .milliseconds(expiryMilliseconds)
                )
            }

            CoreDatabaseStore.addValues(resolved)
        } else {
            CoreDatabaseStore.addValue(
                .init(
                    data: data,
                    expiresAfter: .milliseconds(
                        Networking.cacheExpiryMilliseconds(for: .now)
                    )
                ),
                forKey: key
            )
        }

        return nil
    }

    // MARK: - Auxiliary

    private func isEmpty(_ value: Any?) -> Bool {
        value is NSNull
    }
}

// swiftlint:enable file_length type_body_length

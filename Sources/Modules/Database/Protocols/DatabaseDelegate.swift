//
//  DatabaseDelegate.swift
//
//  Created by Grant Brooks Goodman.
//  Copyright © NEOTechnica Corporation. All rights reserved.
//

/* Native */
import Foundation

/* Proprietary */
import AppSubsystem

/// An interface for reading, writing, and observing data
/// in the network database.
///
/// Use `DatabaseDelegate` to perform operations on the
/// backend database. Values can be read, written, queried,
/// updated, and observed at key paths, with built-in
/// caching and configurable timeouts:
///
/// ```swift
/// @Dependency(\.networking.database) var database: DatabaseDelegate
///
/// // Read values at a path.
/// let values: [String: Any] = try await database.getValues(
///     at: "users/123"
/// )
///
/// // Read and decode a Serializable model.
/// let user: User = try await database.getValue(
///     at: "users/123"
/// )
///
/// // Write a value.
/// try await database.setValue(
///     "Jane",
///     forKey: "users/123/name"
/// )
///
/// // Observe real-time changes at a path.
/// for try await user: [String: Any] in database.observe(
///     path: "users/123"
/// ) {
///     print(user)
/// }
/// ```
///
/// By default, paths are prefixed with the active
/// ``NetworkEnvironment`` to isolate data across
/// environments. Pass `false` for `prependingEnvironment`
/// to use a raw path.
///
/// A default implementation backed by Firebase Realtime
/// Database is provided automatically. The default
/// implementation coalesces identical concurrent
/// operations – when multiple callers perform the same
/// operation at the same time, only one network request is
/// made and all callers receive the same result. To supply
/// a custom conformance, register it with
/// ``Networking/Config/registerDatabaseDelegate(_:)``.
// swiftlint:disable:next class_delegate_protocol
public protocol DatabaseDelegate {
    /// Suspends until the realtime connection is established,
    /// or the given timeout elapses.
    ///
    /// Callers that must read authoritative server data – and
    /// never act on a possibly-stale local cache – use this to
    /// confirm connectivity before proceeding.
    ///
    /// - Parameter timeout: The maximum time to wait for the
    ///   connection.
    ///
    /// - Returns: `true` if the connection was established within
    ///   the timeout; otherwise, `false`.
    func awaitRealtimeConnection(
        timeout: Duration
    ) async -> Bool

    /// Generates a unique key at the specified path.
    ///
    /// - Parameter path: The database path at which to
    ///   generate a new key.
    ///
    /// - Returns: A unique key string, or `nil` if
    ///   generation fails.
    func generateKey(for path: String) -> String?

    /// Reads the value stored at the specified path as the
    /// inferred type.
    ///
    /// If the value at the path cannot be cast to the
    /// inferred type, this method throws.
    ///
    /// - Parameters:
    ///   - path: The database path to read from.
    ///   - prependingEnvironment: A Boolean value that
    ///     determines whether the active environment is
    ///     prepended to the path.
    ///   - cacheStrategy: The caching behavior for this
    ///     operation.
    ///   - duration: The maximum time to wait before the
    ///     operation times out.
    ///
    /// - Returns: The value stored at the path, as type
    ///   `T`.
    ///
    /// - Throws: An ``Exception`` if the read fails or
    ///   the returned value cannot be cast to `T`.
    func getValues<T>(
        at path: String,
        prependingEnvironment: Bool,
        cacheStrategy: CacheStrategy,
        timeout duration: Duration
    ) async throws(Exception) -> T

    /// Atomically increments a numeric value at the
    /// specified path by the given delta.
    ///
    /// The increment is performed entirely on the server
    /// using a single atomic operation. No local read is
    /// required, so concurrent increments from multiple
    /// clients never conflict.
    ///
    /// - Parameters:
    ///   - path: The database path containing the numeric
    ///     value to increment.
    ///   - delta: The integer amount to add to the current
    ///     value.
    ///   - prependingEnvironment: A Boolean value that
    ///     determines whether the active environment is
    ///     prepended to the path.
    ///   - duration: The maximum time to wait before the
    ///     operation times out.
    ///
    /// - Throws: An ``Exception`` if the increment fails.
    func increment(
        at path: String,
        by delta: Int,
        prependingEnvironment: Bool,
        timeout duration: Duration
    ) async throws(Exception)

    /// Returns a Boolean value that indicates whether
    /// the specified value can be stored in the database.
    ///
    /// Values must conform to `NSArray`,
    /// `NSDictionary`, `NSNull`, `NSNumber`, or
    /// `NSString` – including any nested elements within
    /// arrays or dictionaries.
    ///
    /// - Parameter value: The value to evaluate.
    ///
    /// - Returns: `true` if the value is encodable;
    ///   otherwise, `false`.
    func isEncodable(_ value: Any) -> Bool

    /// Returns a stream that emits the value at the
    /// specified path each time it changes.
    ///
    /// The returned stream attaches a real-time observer
    /// to the database. Each time the value at `path`
    /// changes, the new value is cast to type `T` and
    /// emitted. The observer is automatically removed
    /// when the consuming task is cancelled or the
    /// iteration ends.
    ///
    /// Each emitted value also updates the in-memory
    /// cache used by
    /// ``getValues(at:prependingEnvironment:cacheStrategy:timeout:)``,
    /// keeping point-read results consistent with
    /// observed state.
    ///
    /// ```swift
    /// let task = Task {
    ///     for try await user: [String: Any] in database.observe(
    ///         path: "users/123"
    ///     ) {
    ///         print(user)
    ///     }
    /// }
    ///
    /// // To stop observing:
    /// task.cancel()
    /// ```
    ///
    /// - Parameters:
    ///   - path: The database path to observe.
    ///   - prependingEnvironment: A Boolean value that
    ///     determines whether the active environment is
    ///     prepended to the path.
    ///
    /// - Returns: An asynchronous throwing stream that
    ///   emits values of type `T` as they change.
    func observe<T>(
        path: String,
        prependingEnvironment: Bool
    ) -> AsyncThrowingStream<T, any Error>

    /// Establishes the underlying connection to the
    /// database without performing a data operation.
    ///
    /// Call this method early in the app lifecycle to
    /// overlap connection setup with other
    /// initialization work. The method returns
    /// immediately; connection establishment proceeds
    /// in the background.
    func prewarm()

    /// Queries a limited subset of values at the specified
    /// path as the inferred type.
    ///
    /// If the queried values cannot be cast to the
    /// inferred type, this method throws.
    ///
    /// - Parameters:
    ///   - path: The database path to query.
    ///   - strategy: The query strategy that determines
    ///     which results to return.
    ///   - prependingEnvironment: A Boolean value that
    ///     determines whether the active environment is
    ///     prepended to the path.
    ///   - cacheStrategy: The caching behavior for this
    ///     operation.
    ///   - duration: The maximum time to wait before the
    ///     operation times out.
    ///
    /// - Returns: The queried values, as type `T`.
    ///
    /// - Throws: An ``Exception`` if the query fails or
    ///   the returned values cannot be cast to `T`.
    func queryValues<T>(
        at path: String,
        strategy: QueryStrategy,
        prependingEnvironment: Bool,
        cacheStrategy: CacheStrategy,
        timeout duration: Duration
    ) async throws(Exception) -> T

    /// Executes a transaction at the specified path.
    ///
    /// A transaction reads the current value at the path,
    /// passes it to the provided block, and attempts to
    /// commit the block's return value. If the value
    /// changes between the read and the commit, the
    /// transaction retries automatically until it succeeds
    /// or reaches the maximum retry count.
    ///
    /// Each transaction bypasses operation coalescing –
    /// concurrent transactions are always executed
    /// independently.
    ///
    /// - Parameters:
    ///   - path: The database path to run the transaction
    ///     against.
    ///   - prependingEnvironment: A Boolean value that
    ///     determines whether the active environment is
    ///     prepended to the path.
    ///   - duration: The maximum time to wait before the
    ///     operation times out.
    ///   - block: A closure that receives the current
    ///     value and returns the new value to commit.
    ///
    /// - Returns: The committed value, or `nil` if the
    ///   transaction committed a deletion.
    ///
    /// - Throws: An ``Exception`` if the transaction
    ///   fails.
    @discardableResult
    func runTransaction(
        at path: String,
        prependingEnvironment: Bool,
        timeout duration: Duration,
        _ block: @Sendable @escaping (Any?) -> Any?
    ) async throws(Exception) -> Any?

    /// Overrides the cache strategy for all database
    /// operations.
    ///
    /// When set, this strategy takes precedence over any
    /// per-operation cache strategy. Pass `nil` to revert
    /// to per-operation behavior.
    ///
    /// - Parameter globalCacheStrategy: The cache
    ///   strategy to apply globally, or `nil` to clear
    ///   the override.
    func setGlobalCacheStrategy(
        _ globalCacheStrategy: CacheStrategy?
    )

    /// Writes a value to the database at the specified
    /// key.
    ///
    /// The value must be encodable – use
    /// ``isEncodable(_:)`` to verify before calling this
    /// method.
    ///
    /// - Parameters:
    ///   - value: The value to write.
    ///   - key: The database key to write to.
    ///   - prependingEnvironment: A Boolean value that
    ///     determines whether the active environment is
    ///     prepended to the key.
    ///   - duration: The maximum time to wait before the
    ///     operation times out.
    ///
    /// - Throws: An ``Exception`` if the write fails.
    func setValue(
        _ value: Any,
        forKey key: String,
        prependingEnvironment: Bool,
        timeout duration: Duration
    ) async throws(Exception)

    /// Updates specific child values at the specified
    /// key without overwriting sibling data.
    ///
    /// Unlike
    /// ``setValue(_:forKey:prependingEnvironment:timeout:)``,
    /// this method merges the provided data into the
    /// existing value at the key path.
    ///
    /// - Parameters:
    ///   - key: The database key whose children to
    ///     update.
    ///   - data: A dictionary of child keys and their
    ///     new values.
    ///   - prependingEnvironment: A Boolean value that
    ///     determines whether the active environment is
    ///     prepended to the key.
    ///   - duration: The maximum time to wait before the
    ///     operation times out.
    ///
    /// - Throws: An ``Exception`` if the update fails.
    func updateChildValues(
        forKey key: String,
        with data: [String: Any],
        prependingEnvironment: Bool,
        timeout duration: Duration
    ) async throws(Exception)
}

public extension DatabaseDelegate {
    /// Atomically writes a set of values across multiple
    /// database paths in a single operation.
    ///
    /// Use this method to perform fan-out writes – updates
    /// that touch several paths simultaneously. All paths
    /// in `updates` are written atomically: either every
    /// path is updated or none are.
    ///
    /// Each key in `updates` is a slash-separated path
    /// relative to the active environment (for example,
    /// `"conversations/<key>/hash"`). Pass `NSNull()` as a
    /// value to delete the entry at a path.
    ///
    /// ```swift
    /// try await database.commit([
    ///     "users/123/name": "Jane",
    ///     "conversations/abc/hash": updatedHash,
    /// ])
    /// ```
    ///
    /// - Parameter updates: A dictionary whose keys are
    ///   environment-relative paths and whose values are the
    ///   data to write. Use `NSNull()` to delete a path.
    ///
    /// - Throws: An ``Exception`` if the write fails or if
    ///   `updates` contains overlapping paths.
    func commit(_ updates: [String: Any]) async throws(Exception) {
        guard !updates.isEmpty else { return }

        let sortedKeys = updates.keys.sorted()
        for index in sortedKeys.indices.dropLast() {
            let currentKey = sortedKeys[index]
            let nextKey = sortedKeys[index + 1]

            if nextKey.hasPrefix("\(currentKey)/") {
                throw Exception(
                    "Overlapping fan-out paths: \"\(currentKey)\" is a prefix of \"\(nextKey)\".",
                    metadata: .init(sender: self)
                )
            }
        }

        try await updateChildValues(
            forKey: Networking.config.environment.shortString,
            with: updates,
            prependingEnvironment: false
        )
    }

    /// Reads and decodes the ``Serializable`` value stored
    /// at the specified path.
    ///
    /// Use this method to read a model in a single step.
    /// The value's raw representation is fetched from the
    /// database and decoded through the type's
    /// ``Serializable/init(from:)``:
    ///
    /// ```swift
    /// let document: Document = try await database.getValue(
    ///     at: "documents/123"
    /// )
    /// ```
    ///
    /// The compiler resolves `T` from the annotation at the
    /// call site, so the stored representation is validated
    /// against the type's ``Serializable/Representation``
    /// before decoding begins.
    ///
    /// - Parameters:
    ///   - path: The database path to read from.
    ///   - prependingEnvironment: A Boolean value that
    ///     determines whether the active environment is
    ///     prepended to the path. The default is `true`.
    ///   - cacheStrategy: The caching behavior for this
    ///     operation. The default is
    ///     ``CacheStrategy/returnCacheFirst``.
    ///   - duration: The maximum time to wait before the
    ///     operation times out. The default is 10
    ///     seconds.
    ///
    /// - Returns: The decoded value stored at the path, as
    ///   type `T`.
    ///
    /// - Throws: An ``Exception`` if the read fails, the
    ///   stored value does not match the type's
    ///   representation, or decoding fails.
    func getValue<T: Serializable>(
        at path: String,
        prependingEnvironment: Bool = true,
        cacheStrategy: CacheStrategy = .returnCacheFirst,
        timeout duration: Duration = Networking.defaultOperationTimeout
    ) async throws(Exception) -> T {
        let representation: T.Representation = try await getValues(
            at: path,
            prependingEnvironment: prependingEnvironment,
            cacheStrategy: cacheStrategy,
            timeout: duration
        )

        return try await T(from: representation)
    }

    /// Reads the value stored at the specified path as the
    /// inferred type.
    ///
    /// This method calls
    /// ``getValues(at:prependingEnvironment:cacheStrategy:timeout:)``
    /// with default parameter values.
    ///
    /// - Parameters:
    ///   - path: The database path to read from.
    ///   - prependingEnvironment: A Boolean value that
    ///     determines whether the active environment is
    ///     prepended to the path. The default is `true`.
    ///   - cacheStrategy: The caching behavior for this
    ///     operation. The default is
    ///     ``CacheStrategy/returnCacheFirst``.
    ///   - duration: The maximum time to wait before the
    ///     operation times out. The default is 10
    ///     seconds.
    ///
    /// - Returns: The value stored at the path, as type
    ///   `T`.
    ///
    /// - Throws: An ``Exception`` if the read fails or
    ///   the returned value cannot be cast to `T`.
    func getValues<T>(
        at path: String,
        prependingEnvironment: Bool = true,
        cacheStrategy: CacheStrategy = .returnCacheFirst,
        timeout duration: Duration = Networking.defaultOperationTimeout
    ) async throws(Exception) -> T {
        try await getValues(
            at: path,
            prependingEnvironment: prependingEnvironment,
            cacheStrategy: cacheStrategy,
            timeout: duration
        )
    }

    /// Atomically increments a numeric value at the
    /// specified path by the given delta.
    ///
    /// This method calls
    /// ``increment(at:by:prependingEnvironment:timeout:)``
    /// with default parameter values.
    ///
    /// - Parameters:
    ///   - path: The database path containing the numeric
    ///     value to increment.
    ///   - delta: The integer amount to add to the current
    ///     value.
    ///   - prependingEnvironment: A Boolean value that
    ///     determines whether the active environment is
    ///     prepended to the path. The default is `true`.
    ///   - duration: The maximum time to wait before the
    ///     operation times out. The default is 10
    ///     seconds.
    ///
    /// - Throws: An ``Exception`` if the increment fails.
    func increment(
        at path: String,
        by delta: Int,
        prependingEnvironment: Bool = true,
        timeout duration: Duration = Networking.defaultOperationTimeout
    ) async throws(Exception) {
        try await increment(
            at: path,
            by: delta,
            prependingEnvironment: prependingEnvironment,
            timeout: duration
        )
    }

    /// Returns a stream that emits the value at the
    /// specified path each time it changes.
    ///
    /// This method calls
    /// ``observe(path:prependingEnvironment:)``
    /// with default parameter values.
    ///
    /// - Parameters:
    ///   - path: The database path to observe.
    ///   - prependingEnvironment: A Boolean value that
    ///     determines whether the active environment is
    ///     prepended to the path. The default is `true`.
    ///
    /// - Returns: An asynchronous throwing stream that
    ///   emits values of type `T` as they change.
    func observe<T>(
        path: String,
        prependingEnvironment: Bool = true
    ) -> AsyncThrowingStream<T, any Error> {
        observe(
            path: path,
            prependingEnvironment: prependingEnvironment
        )
    }

    /// Queries a limited subset of values at the specified
    /// path as the inferred type.
    ///
    /// This method calls
    /// ``queryValues(at:strategy:prependingEnvironment:cacheStrategy:timeout:)``
    /// with default parameter values.
    ///
    /// - Parameters:
    ///   - path: The database path to query.
    ///   - strategy: The query strategy that determines
    ///     which results to return. The default is
    ///     ``QueryStrategy/first(_:)`` with a limit of
    ///     `10`.
    ///   - prependingEnvironment: A Boolean value that
    ///     determines whether the active environment is
    ///     prepended to the path. The default is `true`.
    ///   - cacheStrategy: The caching behavior for this
    ///     operation. The default is
    ///     ``CacheStrategy/returnCacheFirst``.
    ///   - duration: The maximum time to wait before the
    ///     operation times out. The default is 10
    ///     seconds.
    ///
    /// - Returns: The queried values, as type `T`.
    ///
    /// - Throws: An ``Exception`` if the query fails or
    ///   the returned values cannot be cast to `T`.
    func queryValues<T>(
        at path: String,
        strategy: QueryStrategy = .first(10),
        prependingEnvironment: Bool = true,
        cacheStrategy: CacheStrategy = .returnCacheFirst,
        timeout duration: Duration = Networking.defaultOperationTimeout
    ) async throws(Exception) -> T {
        try await queryValues(
            at: path,
            strategy: strategy,
            prependingEnvironment: prependingEnvironment,
            cacheStrategy: cacheStrategy,
            timeout: duration
        )
    }

    /// Executes a transaction at the specified path.
    ///
    /// This method calls
    /// ``runTransaction(at:prependingEnvironment:timeout:_:)``
    /// with default parameter values.
    ///
    /// - Parameters:
    ///   - path: The database path to run the transaction
    ///     against.
    ///   - prependingEnvironment: A Boolean value that
    ///     determines whether the active environment is
    ///     prepended to the path. The default is `true`.
    ///   - duration: The maximum time to wait before the
    ///     operation times out. The default is 10
    ///     seconds.
    ///   - block: A closure that receives the current
    ///     value and returns the new value to commit.
    ///
    /// - Returns: The committed value, or `nil` if the
    ///   transaction committed a deletion.
    ///
    /// - Throws: An ``Exception`` if the transaction
    ///   fails.
    @discardableResult
    func runTransaction(
        at path: String,
        prependingEnvironment: Bool = true,
        timeout duration: Duration = Networking.defaultOperationTimeout,
        _ block: @Sendable @escaping (Any?) -> Any?
    ) async throws(Exception) -> Any? {
        try await runTransaction(
            at: path,
            prependingEnvironment: prependingEnvironment,
            timeout: duration,
            block
        )
    }

    /// Writes a value to the database at the specified
    /// key.
    ///
    /// This method calls
    /// ``setValue(_:forKey:prependingEnvironment:timeout:)``
    /// with default parameter values.
    ///
    /// - Parameters:
    ///   - value: The value to write.
    ///   - key: The database key to write to.
    ///   - prependingEnvironment: A Boolean value that
    ///     determines whether the active environment is
    ///     prepended to the key. The default is `true`.
    ///   - duration: The maximum time to wait before the
    ///     operation times out. The default is 10
    ///     seconds.
    ///
    /// - Throws: An ``Exception`` if the write fails.
    func setValue(
        _ value: Any,
        forKey key: String,
        prependingEnvironment: Bool = true,
        timeout duration: Duration = Networking.defaultOperationTimeout
    ) async throws(Exception) {
        try await setValue(
            value,
            forKey: key,
            prependingEnvironment: prependingEnvironment,
            timeout: duration
        )
    }

    /// Updates specific child values at the specified
    /// key without overwriting sibling data.
    ///
    /// This method calls
    /// ``updateChildValues(forKey:with:prependingEnvironment:timeout:)``
    /// with default parameter values.
    ///
    /// - Parameters:
    ///   - key: The database key whose children to
    ///     update.
    ///   - data: A dictionary of child keys and their
    ///     new values.
    ///   - prependingEnvironment: A Boolean value that
    ///     determines whether the active environment is
    ///     prepended to the key. The default is `true`.
    ///   - duration: The maximum time to wait before the
    ///     operation times out. The default is 10
    ///     seconds.
    ///
    /// - Throws: An ``Exception`` if the update fails.
    func updateChildValues(
        forKey key: String,
        with data: [String: Any],
        prependingEnvironment: Bool = true,
        timeout duration: Duration = Networking.defaultOperationTimeout
    ) async throws(Exception) {
        try await updateChildValues(
            forKey: key,
            with: data,
            prependingEnvironment: prependingEnvironment,
            timeout: duration
        )
    }
}

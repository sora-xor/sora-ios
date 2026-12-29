/**
 * Copyright Soramitsu Co., Ltd. All Rights Reserved.
 * SPDX-License-Identifier: Apache-2.0
 */

import Foundation

/// Type defines a closure that can be provided to configure an operation.
public typealias OperationConfigBlock = () -> Void

/**
 *  Enum is designed to define most common errors related
 *  to operations.
 */
public enum BaseOperationError: Error {
    /// Parameter operation has been unexpectedly cancelled.
    case parentOperationCancelled

    /// Dependency operation provided unexpected result.
    case unexpectedDependentResult
}

/// Protects the optional value exchanged between configuration, execution and
/// cancellation. Callers still own the contents of reference-type payloads.
/// Release a displaced value only after unlocking, since deinit may reenter.
@propertyWrapper
public final class OperationSlot<Value> {
    private let lock = NSLock()
    private var storage: Value?

    public init(wrappedValue: Value? = nil) {
        storage = wrappedValue
    }

    public var wrappedValue: Value? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return storage
        }
        set { _ = replace(with: newValue) }
    }

    private func replace(with next: Value?) -> Value? {
        lock.lock()
        let previous = storage
        storage = next
        lock.unlock()
        return previous
    }
}

/**
 *  Class is designed to provide base implementation
 *  of generic operation.
 *
 *  Operation contains configuration closure that is executed
 *  when operation starts to setup internal parameters based on dependencies.
 *  Moreover it maintains Swift result which is:
 *  - remains ```nil``` if operation is cancelled;
 *  - is initialized with generic value in case of success;
 *  - is initialized with error in case of failure;
 */

// OperationQueue owns execution. Result and configuration exchanges are synchronized.
// Subclasses must protect any additional mutable state they expose.
open class BaseOperation<ResultType>: Operation, @unchecked Sendable {
    /**
     *  Result of the operation which is:
     *  - remains ```nil``` if operation is cancelled;
     *  - is initialized with generic value in case of success;
     *  - is initialized with error in case of failure;
     */

    private let completion = OperationSlot<Result<ResultType, Error>>()
    open var result: Result<ResultType, Error>? {
        get { completion.wrappedValue }
        set { completion.wrappedValue = newValue }
    }

    /**
     *  Configuration closure to execute when operation starts.
     *
     *  Closure is automatically set to ```nil``` after execution.
     */
    private let configurationLock = NSRecursiveLock()
    private var pendingConfiguration: OperationConfigBlock?
    open var configurationBlock: OperationConfigBlock? {
        get {
            configurationLock.lock()
            defer { configurationLock.unlock() }
            return pendingConfiguration
        }
        set {
            configurationLock.lock()
            let previous = pendingConfiguration
            pendingConfiguration = newValue
            configurationLock.unlock()
            withExtendedLifetime(previous) {}
        }
    }

    override open func main() {
        // Subclasses can supply their own storage. Use the open accessors and
        // claim the callback once. The base accessors re-enter this lock.
        configurationLock.lock()
        let configure = configurationBlock
        configurationBlock = nil
        configurationLock.unlock()
        if !isCancelled { configure?() }
    }

    override open func cancel() {
        configurationBlock = nil
        super.cancel()
    }
}

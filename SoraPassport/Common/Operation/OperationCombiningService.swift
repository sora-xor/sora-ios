// This file is part of the SORA network and Polkaswap app.

// Copyright (c) 2022, 2023, Polka Biome Ltd. All rights reserved.
// SPDX-License-Identifier: Apache-2.0

// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     https://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

import Foundation
import RobinHood

enum OperationCombiningServiceError: Error {
    case alreadyRunningOrFinished
}

final class OperationCombiningService<T>: Longrunable {
    enum State {
        case waiting
        case running
        case finished
    }

    typealias ResultType = [T]

    private typealias Builder = () throws -> [CompoundOperationWrapper<T>]
    private var operationsClosure: Builder?
    private let operationManager: OperationManagerProtocol

    private let lock = NSLock()
    private var phase = State.waiting
    private var completion: ((Result<ResultType, Error>) -> Void)?
    private var operations: [Operation] = []

    var state: State { lock.withLock { phase } }

    init(
        operationManager: OperationManagerProtocol,
        operationsClosure: @escaping () throws -> [CompoundOperationWrapper<T>]
    ) {
        self.operationManager = operationManager
        self.operationsClosure = operationsClosure
    }

    func start(with completionClosure: @escaping (Result<ResultType, Error>) -> Void) {
        let build: Builder? = lock.withLock {
            guard phase == .waiting else { return nil }
            phase = .running
            completion = completionClosure
            defer { operationsClosure = nil }
            return operationsClosure
        }
        guard let build else {
            completionClosure(.failure(OperationCombiningServiceError.alreadyRunningOrFinished))
            return
        }

        do {
            let wrappers = try build()
            guard !wrappers.isEmpty else {
                finish(.success([]))
                return
            }
            var children = wrappers.flatMap(\.allOperations)

            // Most storage reads are a single RPC. Leave an existing completion
            // handler intact and use a separate join when there are dependencies.
            if children.count == 1, let target = wrappers.first?.targetOperation, target.completionBlock == nil {
                observe(target) { [$0] }
            } else {
                let join = ClosureOperation<ResultType> {
                    try wrappers.map { try $0.targetOperation.extractNoCancellableResultData() }
                }
                children.forEach { join.addDependency($0) }
                observe(join) { $0 }
                children.append(join)
            }

            // Cancellation can arrive while the caller is constructing the batch.
            let submit = lock.withLock {
                guard phase == .running else { return false }
                operations = children
                return true
            }
            guard submit else {
                // The completion installed above would never run on an unqueued target.
                children.last?.completionBlock = nil
                children.forEach { $0.cancel() }
                return
            }
            operationManager.enqueue(operations: children, in: .transient)
        } catch {
            finish(.failure(error))
        }
    }

    private func observe<Value>(_ target: BaseOperation<Value>, transform: @escaping (Value) -> ResultType) {
        target.completionBlock = { [self, weak target] in
            finish(Result {
                guard let target, !target.isCancelled else { throw BaseOperationError.parentOperationCancelled }
                return try transform(target.extractNoCancellableResultData())
            })
        }
    }

    func cancel() {
        finish(.failure(CancellationError()), cancelling: true)
    }

    private func finish(_ result: Result<ResultType, Error>, cancelling: Bool = false) {
        lock.lock()
        guard phase != .finished else {
            lock.unlock()
            return
        }
        phase = .finished
        let callback = completion
        completion = nil
        let children = operations
        operations = []
        lock.unlock()

        // Cancellation and callbacks may synchronously re-enter this service.
        if cancelling {
            for operation in children where !operation.isFinished {
                operation.cancel()
            }
        }
        callback?(result)
    }
}

extension OperationCombiningService {
    func longrunOperation() -> LongrunOperation<[T]> {
        LongrunOperation(longrun: AnyLongrun(longrun: self))
    }
}

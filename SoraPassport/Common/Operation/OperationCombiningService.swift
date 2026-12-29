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

    let operationsClosure: () throws -> [CompoundOperationWrapper<T>]
    let operationManager: OperationManagerProtocol

    private let lock = NSLock()
    private var phase: State = .waiting
    private var scheduled: [Operation] = []

    var state: State {
        lock.lock()
        defer { lock.unlock() }
        return phase
    }

    private func finish() {
        lock.lock()
        phase = .finished
        let previous = scheduled
        scheduled = []
        lock.unlock()
        withExtendedLifetime(previous) {}
    }

    init(
        operationManager: OperationManagerProtocol,
        operationsClosure: @escaping () throws -> [CompoundOperationWrapper<T>]
    ) {
        self.operationManager = operationManager
        self.operationsClosure = operationsClosure
    }

    func start(with completionClosure: @escaping (Result<ResultType, Error>) -> Void) {
        lock.lock()
        guard phase == .waiting else {
            lock.unlock()
            completionClosure(.failure(OperationCombiningServiceError.alreadyRunningOrFinished))
            return
        }

        phase = .running
        lock.unlock()

        do {
            let wrappers = try operationsClosure()

            let mapOperation = ClosureOperation<ResultType> {
                try wrappers.map { try $0.targetOperation.extractNoCancellableResultData() }
            }

            mapOperation.completionBlock = { [weak self] in
                self?.finish()

                do {
                    let result = try mapOperation.extractNoCancellableResultData()
                    completionClosure(.success(result))
                } catch {
                    completionClosure(.failure(error))
                }
            }

            let dependencies = wrappers.flatMap(\.allOperations)
            dependencies.forEach { mapOperation.addDependency($0) }

            let batch = dependencies + [mapOperation]
            lock.lock()
            guard phase == .running else {
                lock.unlock()
                mapOperation.completionBlock = nil
                batch.forEach { $0.cancel() }
                completionClosure(.failure(BaseOperationError.parentOperationCancelled))
                return
            }
            scheduled = batch
            lock.unlock()
            operationManager.enqueue(operations: batch, in: .transient)
        } catch {
            finish()
            completionClosure(.failure(error))
        }
    }

    func cancel() {
        lock.lock()
        let batch = scheduled
        scheduled = []
        phase = .finished
        lock.unlock()
        // Cancellation can synchronously invoke observers and completions.
        batch.forEach { $0.cancel() }
    }
}

extension OperationCombiningService {
    func longrunOperation() -> LongrunOperation<[T]> {
        LongrunOperation(longrun: AnyLongrun(longrun: self))
    }
}

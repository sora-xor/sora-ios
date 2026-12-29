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

// The condition serializes the first completion with cancellation and wakes the waiting worker.
final class LongrunOperation<T>: BaseOperation<T>, @unchecked Sendable {
    private let longrun: AnyLongrun<T>
    private let condition = NSCondition()
    private var response: Result<T, Error>?
    private var stopped = false

    init(longrun: AnyLongrun<T>) {
        self.longrun = longrun
    }

    override func main() {
        super.main()
        guard !isCancelled, result == nil else { return }

        longrun.start { [weak self] value in
            guard let self else { return }
            self.condition.lock()
            defer { self.condition.unlock() }
            guard !self.stopped, self.response == nil else { return }
            self.response = value
            self.condition.signal()
        }

        condition.lock()
        while response == nil && !stopped { condition.wait() }
        let value = response
        response = nil
        stopped = true
        condition.unlock()

        if !isCancelled { result = value }
    }

    override func cancel() {
        super.cancel()
        condition.lock()
        let shouldCancel = !stopped
        stopped = true
        condition.broadcast()
        condition.unlock()
        if shouldCancel { longrun.cancel() }
    }
}

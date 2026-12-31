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
import SoraUIKit

final class ActivityItem: ItemProtocol {

    let model: ActivityContentViewModel
    /// Reuse the normalized key for page merges and every filter change.
    /// The model retains the original spelling for display.
    let transactionKey: String
    var handler: (() -> Void)?

    init(model: ActivityContentViewModel) {
        self.model = model
        transactionKey = TransactionBase.hashKey(model.txHash)
    }
}

extension ActivityItem: Hashable {
    static func == (lhs: ActivityItem, rhs: ActivityItem) -> Bool {
        lhs.model == rhs.model
    }
    
    public func hash(into hasher: inout Hasher) {
        hasher.combine(model)
    }
}

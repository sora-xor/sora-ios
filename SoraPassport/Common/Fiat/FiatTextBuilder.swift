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

struct FiatTextBuilder {
    private let prices: [String: PIExactFiatData]

    init(fiatData: [PIExactFiatData]) {
        prices = Dictionary(fiatData.lazy.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    func build(amount: Decimal, assetId: String) -> String {
        guard let price = prices[assetId]?.priceUsd?.decimalValue,
              !price.isNaN, price >= 0, !amount.isNaN, amount >= 0 else { return "" }
        let value = amount * price
        guard !value.isNaN, value > 0 || amount == 0 || price == 0 else { return "" }
        return value.priceText()
    }
}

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

import SoraUIKit
import UIKit

extension AssetProviderProtocol {
    func liquidityBalance(for assetId: String) -> BalanceData {
        guard !isAwaitingFirstRead else { return .unavailable(identifier: assetId, notRead: true) }
        return availableBalance(for: assetId, missingAsZero: true) ?? .unavailable(identifier: assetId)
    }
}

protocol LiquidityViewModelProtocol: InputAccessoryViewDelegate {
    var title: String? { get }
    var imageName: String? { get }
    var firstFieldEmptyStateFullFiatText: String? { get }
    var secondFieldEmptyStateFullFiatText: String? { get }
    var isSwap: Bool { get }
    var actionButtonImage: UIImage? { get }
    var inputedFirstAmount: Decimal { get set }
    var inputedSecondAmount: Decimal { get set }
    var middleButtonActionHandler: (() -> Void)? { get set }
    var setupItems: (([SoramitsuTableViewItemProtocol]) -> Void)? { get set }
    var reloadItems: (([SoramitsuTableViewItemProtocol]) -> Void)? { get set }
    var focusedField: FocusedField { get set }
    func viewDidLoad()
    func infoButtonTapped()
    func apyInfoButtonTapped()
    func choiсeBaseAssetButtonTapped()
    func choiсeTargetAssetButtonTapped()
    func changeSlippageTolerance()
    func changeMarket()
    func minMaxReceivedInfoButtonTapped()
    func networkFeeInfoButtonTapped()
    func swapFeeInfoButtonTapped()
    func reviewButtonTapped()
    func recalculate(field: FocusedField)
    func viewWillAppear()
    /// Whether "Max" beside this field's balance has anything to enter.
    func canUseWholeBalance(of field: FocusedField) -> Bool
}

extension LiquidityViewModelProtocol {
    func infoButtonTapped() {}
    func apyInfoButtonTapped() {}
    func changeMarket() {}
    func minMaxReceivedInfoButtonTapped() {}
    func networkFeeInfoButtonTapped() {}
    func swapFeeInfoButtonTapped() {}
    var firstFieldEmptyStateFullFiatText: String? { "" }
    var secondFieldEmptyStateFullFiatText: String? { "" }
    func viewWillAppear() {}
    func canUseWholeBalance(of field: FocusedField) -> Bool { true }
}

/// "Max" and the percentages beside a balance.
enum BalanceShare {
    /// The amount a share of a balance enters: what is left of the share after the fee the same asset pays,
    /// cut down to a whole unit of the asset, and never less than nothing.
    static func amount(balance: Decimal, share: Decimal, fee: Decimal, precision: Int) -> Decimal {
        max(.zero, balance * share - fee).rounded(with: precision, mode: .down)
    }
}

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
import Combine
import BigInt

/// Exact pool-share selection used for Demeter deposit/withdraw amounts.
/// UIKit's Float-backed slider is converted to this value at the view boundary;
/// transaction math uses only the integer basis points and Decimal adapters.
struct FarmShareSelection: Equatable, Hashable, Sendable {
    static let maximumBasisPoints: UInt16 = 10_000
    static let zero = FarmShareSelection(uncheckedBasisPoints: 0)
    static let maximum = FarmShareSelection(
        uncheckedBasisPoints: maximumBasisPoints
    )

    let basisPoints: UInt16

    init?(basisPoints: UInt16) {
        guard basisPoints <= Self.maximumBasisPoints else { return nil }
        self.basisPoints = basisPoints
    }

    init?(percent: Decimal) {
        guard percent >= 0, percent <= 100 else { return nil }
        var scaled = percent * 100
        var rounded = Decimal()
        NSDecimalRound(&rounded, &scaled, 0, .plain)
        let rawValue = NSDecimalNumber(decimal: rounded).uint64Value
        guard rawValue <= UInt64(Self.maximumBasisPoints) else { return nil }
        self.init(basisPoints: UInt16(rawValue))
    }

    init?(sliderValue: Float) {
        guard sliderValue.isFinite else { return nil }
        let clamped = min(max(sliderValue, 0), 1)
        let rawValue = UInt16(
            (clamped * Float(Self.maximumBasisPoints)).rounded()
        )
        self.init(basisPoints: rawValue)
    }

    /// The share the editor opens with: the stake's part of the account's pool tokens, rounded to a basis
    /// point. Only no stake reads as 0% and only everything as 100%, so those two always mean a change for
    /// any other stake, however small.
    static func opening(stake: Decimal, balance: Decimal) -> FarmShareSelection {
        guard balance > 0, stake > 0, let rounded = FarmShareSelection(percent: stake / balance * 100) else {
            return .zero
        }
        if rounded == .zero { return FarmShareSelection(uncheckedBasisPoints: 1) }
        if rounded == .maximum, stake < balance {
            return FarmShareSelection(uncheckedBasisPoints: maximumBasisPoints - 1)
        }
        return rounded
    }

    /// The pool tokens the farm holds once this share is confirmed. The share the editor opened with is the
    /// stake itself, 0% is nothing and 100% is the whole balance; the rest is rounded down to a whole unit.
    func target(opening: FarmShareSelection, stake: Decimal, balance: Decimal) -> Decimal {
        if self == opening { return stake }
        if self == .zero { return 0 }
        if self == .maximum { return balance }
        var exact = balance * fraction
        var units = Decimal()
        NSDecimalRound(&units, &exact, 18, .down)
        return units
    }

    var percent: Decimal {
        Decimal(Int(basisPoints)) / 100
    }

    var fraction: Decimal {
        Decimal(Int(basisPoints)) / 10_000
    }

    /// Presentation-only adapter for UISlider.
    var sliderValue: Float {
        Float(basisPoints) / Float(Self.maximumBasisPoints)
    }

    private init(uncheckedBasisPoints: UInt16) {
        basisPoints = uncheckedBasisPoints
    }
}


protocol EditFarmItemServiceProtocol {
    func setup()
}

enum FarmTransaction {
    case deposit
    case withdraw

    var transactionType: TransactionType {
        switch self {
        case .deposit:
            return TransactionType.demeterDeposit
        case .withdraw:
            return TransactionType.demeterWithdraw
        }
    }

    /// What turns `stake` into `target` pool tokens in a farm; nil when there is nothing to sign.
    /// An ended farm lets a stake out and never takes one: the chain refuses a deposit there.
    static func change(isRemoved: Bool, stake: Decimal, target: Decimal) -> FarmTransaction? {
        if target < stake { return .withdraw }
        if target > stake, !isRemoved { return .deposit }
        return nil
    }
}

final class EditFarmItemService: EditFarmItemServiceProtocol {
    @Published var isMaxButtonHidden: Bool = false
    @Published var confirmButtonEnabled: Bool = false
    @Published var feeText: String?
    @Published var networkFeeText: String = ""
    @Published var percentageText: String = ""
    @Published var willBePercentageText: String = ""

    var amount: Decimal = Decimal(0)
    var farmTransaction: FarmTransaction = .deposit
    var networkFeeAmount: Decimal = Decimal(0)

    private var feeInfo: (depositFee: Decimal, withdrawFee: Decimal)? {
        didSet {
            guard let feeInfo else { return }
            let feeText = NumberFormatter.cryptoAssets.stringFromDecimal(feeInfo.depositFee) ?? ""
            networkFeeText = feeText + " XOR"
            if let selectedSelection {
                apply(selection: selectedSelection)
            }
        }
    }

    private let poolInfo: PoolInfo
    private let userFarm: UserFarm
    private let currentSelection: FarmShareSelection
    private let feePercentage: Decimal
    private let isRemoved: Bool

    private let feeProvider: FeeProviderProtocol
    private let userBalance: Decimal
    private let callFactory = SubstrateCallFactory()
    private var cancellables = Set<AnyCancellable>()
    private let output: PassthroughSubject<Void, Never> = .init()
    private var selectedSelection: FarmShareSelection?

    init(
        poolInfo: PoolInfo,
        userFarm: UserFarm,
        feeProvider: FeeProviderProtocol,
        currentSelection: FarmShareSelection,
        feePercentage: Decimal,
        isRemoved: Bool = false,
        userBalance: Decimal
    ) {
        self.userFarm = userFarm
        self.feeProvider = feeProvider
        self.currentSelection = currentSelection
        self.feePercentage = feePercentage
        self.isRemoved = isRemoved
        self.poolInfo = poolInfo
        self.userBalance = userBalance
    }

    func setup() {
        Task { @MainActor [weak self] in
            self?.feeInfo = try? await self?.loadFeeInfo()
        }
    }

    func transform(input: AnyPublisher<FarmShareSelection, Never>) -> AnyPublisher<Void, Never> {
        cancellables.removeAll()
        input.sink { [weak self] selection in
            self?.apply(selection: selection)
        }.store(in: &cancellables)
        return output.eraseToAnyPublisher()
    }
}

private extension EditFarmItemService {
    func apply(selection: FarmShareSelection) {
        selectedSelection = selection

        let accountPoolBalance = poolInfo.accountPoolBalance ?? Decimal(0)
        let pooledTokens = userFarm.pooledTokens ?? Decimal(0)
        let target = selection.target(opening: currentSelection, stake: pooledTokens, balance: accountPoolBalance)
        let change = FarmTransaction.change(isRemoved: isRemoved, stake: pooledTokens, target: target)
        let isDeposit = change == .deposit
        farmTransaction = isDeposit ? .deposit : .withdraw
        isMaxButtonHidden = isRemoved || selection == .maximum

        let percent = NumberFormatter.percent.string(from: selection.percent as NSNumber) ?? ""
        percentageText = percent + "%"

        let feePercentageIsValid = feePercentage >= 0 && feePercentage <= 100
        let appliedFeePercentage = isDeposit && feePercentageIsValid
            ? feePercentage
            : 0
        feeText = "\(appliedFeePercentage)%"

        if let feeInfo {
            networkFeeAmount = isDeposit ? feeInfo.depositFee : feeInfo.withdrawFee

            let feeText = NumberFormatter.cryptoAssets.stringFromDecimal(networkFeeAmount) ?? ""
            networkFeeText = feeText + " XOR"
        }

        let poolStateIsValid = accountPoolBalance > 0
            && pooledTokens >= 0
            && pooledTokens <= accountPoolBalance

        amount = abs(target - pooledTokens)
        let feeAmount = isDeposit ? amount * appliedFeePercentage / 100 : 0
        let stakingAmountWithoutFee = amount - feeAmount

        let adjustedPoolBalance = accountPoolBalance - feeAmount
        var shareWillBe = adjustedPoolBalance > 0
            ? ((stakingAmountWithoutFee + pooledTokens) / adjustedPoolBalance) * 100
            : selection.percent

        if selection.percent < shareWillBe {
            shareWillBe = selection.percent
        }

        confirmButtonEnabled = feeInfo != nil
            && feePercentageIsValid
            && poolStateIsValid
            && networkFeeAmount > 0
            && userBalance >= networkFeeAmount
            && change != nil
            && adjustedPoolBalance > 0

        let shareWillBePercent = NumberFormatter.percent.stringFromDecimal(shareWillBe) ?? ""
        willBePercentageText = shareWillBePercent + "%"
        output.send(())
    }

    private func loadFeeInfo() async throws -> (depositFee: Decimal, withdrawFee: Decimal) {
        let depositFee = try await getDepositFee()
        let withdrawFee = try await getWithdrawFee()
        return (depositFee: depositFee, withdrawFee: withdrawFee)
    }

    func getDepositFee() async throws -> Decimal {
        let call = try callFactory.depositLiquidityToDemeterFarmCall(baseAssetId: userFarm.baseAssetId,
                                                                     targetAssetId: userFarm.poolAssetId,
                                                                     rewardAssetId: userFarm.rewardAssetId,
                                                                     isFarm: userFarm.isFarm,
                                                                     amount: BigUInt(1))

        return await feeProvider.getFee(for: call)
    }

    func getWithdrawFee() async throws -> Decimal {
        let call = try callFactory.withdrawLiquidityFromDemeterFarmCall(baseAssetId: userFarm.baseAssetId,
                                                                        targetAssetId: userFarm.poolAssetId,
                                                                        rewardAssetId: userFarm.rewardAssetId,
                                                                        isFarm: userFarm.isFarm,
                                                                        amount: BigUInt(1))

        return await feeProvider.getFee(for: call)
    }
}

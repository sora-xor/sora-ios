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
import sorawallet

extension TxHistoryItem {
    /// The history row presents one pool operation per batch, preferring a deposit.
    var liquidityCall: TxHistoryItemNested? {
        nestedData?.first { $0.module == "poolXYK" && $0.method == "depositLiquidity" }
            ?? nestedData?.first { $0.module == "poolXYK" && $0.method == "withdrawLiquidity" }
    }
}

enum HistoryTransactionMapperError: Swift.Error {
    case unexpectedError
}

protocol HistoryTransactionMapperProtocol {
    func map(items: [TxHistoryItem]) throws -> [Transaction]
}

final class HistoryTransactionMapper {
    
    private let myAddress: String
    private let feeAssetId: String
    
    init(myAddress: String, assets: [AssetInfo]) {
        self.myAddress = myAddress
        feeAssetId = assets.first(where: \.isFeeAsset)?.identifier ?? WalletAssetId.xor.rawValue
    }
}

extension HistoryTransactionMapper: HistoryTransactionMapperProtocol {
    func map(items: [TxHistoryItem]) throws -> [Transaction] {
        try items.compactMap { try transaction(for: $0) }
    }

    private func transaction(for item: TxHistoryItem) throws -> Transaction? {
        let networkFee = try Self.validatedFee(item.networkFee)
        let transactionBase = TransactionBase(txHash: item.id,
                                              blockHash: item.blockHash,
                                              fee: networkFee,
                                              status: item.success ? TransactionBase.Status.success : TransactionBase.Status.failed,
                                              timestamp: item.timestamp)
        let callPath = KmmCallCodingPath(moduleName: item.module, callName: item.method)

        if callPath.isTransfer {
            return try transferTransaction(item, base: transactionBase)
        }
        if callPath == KmmCallCodingPath.bondReferralBalance {
            return try referralBondTransaction(item, base: transactionBase, type: .bond)
        }
        if callPath == KmmCallCodingPath.unbondReferralBalance {
            return try referralBondTransaction(item, base: transactionBase, type: .unbond)
        }
        if callPath == KmmCallCodingPath.setReferral {
            return try setReferrerTransaction(item, base: transactionBase)
        }
        if callPath.isSwap {
            return try swapTransaction(item, base: transactionBase)
        }
        if callPath.isDepositLiquidity || callPath.isWithdrawLiquidity {
            return try liquidityTransaction(item, base: transactionBase)
        }
        if callPath.isClaimReward {
            return try claimRewardTransaction(item, base: transactionBase)
        }
        if callPath.isDepositFarmLiquidity || callPath.isWithdrawFarmLiquidity {
            return try farmLiquidityTransaction(item, base: transactionBase)
        }
        if callPath == KmmCallCodingPath.batchUtility || callPath == KmmCallCodingPath.batchAllUtility {
            return try batchLiquidityTransaction(item, base: transactionBase)
        }
        return nil
    }

    private func transferTransaction(_ item: TxHistoryItem, base transactionBase: TransactionBase) throws -> TransferTransaction? {
        guard let transferData = item.data?.toTransferData() else {
            throw HistoryTransactionMapperError.unexpectedError
        }

        // Preserve errors for missing data and malformed amounts or fees. A decoded
        // transfer must name this account, even on an account-scoped indexer page.
        let amount = try Self.validatedAmount(transferData.amount)
        guard !transferData.from.isEmpty, !transferData.to.isEmpty, !transferData.assetId.isEmpty,
              transferData.from == myAddress || transferData.to == myAddress else {
            return nil
        }
        return TransferTransaction(base: transactionBase,
                                   amount: amount,
                                   peer: transferData.to == myAddress ? transferData.from : transferData.to,
                                   transferType: transferData.to == myAddress ? .incoming : .outcoming,
                                   tokenId: transferData.assetId)
    }

    private func referralBondTransaction(
        _ item: TxHistoryItem,
        base transactionBase: TransactionBase,
        type: ReferralBondTransaction.ReferralTransactionType
    ) throws -> ReferralBondTransaction {
        guard let referralBondData = item.data?.toReferralData() else {
            throw HistoryTransactionMapperError.unexpectedError
        }

        return ReferralBondTransaction(base: transactionBase,
                                       amount: try Self.validatedAmount(referralBondData.amount),
                                       tokenId: feeAssetId,
                                       type: type)
    }

    private func setReferrerTransaction(_ item: TxHistoryItem, base transactionBase: TransactionBase) throws -> SetReferrerTransaction {
        guard let setReferrerData = item.data?.toSetReferrerData(with: myAddress) else {
            throw HistoryTransactionMapperError.unexpectedError
        }

        return SetReferrerTransaction(base: transactionBase,
                                      who: setReferrerData.address,
                                      isMyReferrer: setReferrerData.my,
                                      tokenId: feeAssetId)
    }

    private func swapTransaction(_ item: TxHistoryItem, base transactionBase: TransactionBase) throws -> Swap {
        guard let swapData = item.data?.toSwapData() else {
            throw HistoryTransactionMapperError.unexpectedError
        }

        let market = LiquiditySourceType(rawValue: swapData.selectedMarket) ?? .smart
        return Swap(base: transactionBase,
                    fromTokenId: swapData.baseTokenId,
                    toTokenId: swapData.targetTokenId,
                    fromAmount: try Self.validatedAmount(swapData.baseTokenAmount),
                    toAmount: try Self.validatedAmount(swapData.targetTokenAmount),
                    market: market)
    }

    private func liquidityTransaction(_ item: TxHistoryItem, base transactionBase: TransactionBase) throws -> Liquidity {
        guard let liquidityData = item.data?.toLiquidityData() else {
            throw HistoryTransactionMapperError.unexpectedError
        }

        return Liquidity(base: transactionBase,
                         firstTokenId: liquidityData.baseTokenId,
                         secondTokenId: liquidityData.targetTokenId,
                         firstAmount: try Self.validatedAmount(liquidityData.baseTokenAmount),
                         secondAmount: try Self.validatedAmount(liquidityData.targetTokenAmount),
                         type: item.method == "depositLiquidity" ? .add : .withdraw)
    }

    private func claimRewardTransaction(_ item: TxHistoryItem, base transactionBase: TransactionBase) throws -> ClaimReward {
        guard let claimData = item.data?.toClaimRewardData() else {
            throw HistoryTransactionMapperError.unexpectedError
        }

        let amount = try Self.validatedAmount(claimData.amount)
        return ClaimReward(base: transactionBase,
                           amount: amount,
                           peer: myAddress,
                           rewardTokenId: claimData.rewardAssetId)
    }

    private func farmLiquidityTransaction(_ item: TxHistoryItem, base transactionBase: TransactionBase) throws -> FarmLiquidity {
        guard let data = item.data?.toFarmLiquidity() else {
            throw HistoryTransactionMapperError.unexpectedError
        }

        let amount = try Self.validatedAmount(data.amount)
        return FarmLiquidity(base: transactionBase,
                             firstTokenId: data.baseTokenAmount,
                             secondTokenId: data.poolTokenAmount,
                             rewardTokenId: data.rewardAssetId,
                             amount: amount,
                             sender: myAddress,
                             type: item.method == "deposit" ? .add : .withdraw)
    }

    /// A batch that deposits or withdraws pool liquidity; nil for any other batch.
    private func batchLiquidityTransaction(_ item: TxHistoryItem, base transactionBase: TransactionBase) throws -> Transaction? {
        guard let call = item.liquidityCall else { return nil }
        let data = call.data.toLiquidityBatchData()
        return Liquidity(base: transactionBase,
                         firstTokenId: data.baseTokenId,
                         secondTokenId: data.targetTokenId,
                         firstAmount: try Self.validatedAmount(data.baseTokenAmount),
                         secondAmount: try Self.validatedAmount(data.targetTokenAmount),
                         type: call.method == "depositLiquidity" ? .add : .withdraw)
    }

    static func validatedAmount(_ rawValue: String) throws -> Amount {
        guard let quantity = try? PIQuantity(rawValue), !quantity.rawValue.hasPrefix("-") else {
            throw HistoryTransactionMapperError.unexpectedError
        }
        return try exactAmount(quantity)
    }

    static func validatedFee(_ rawValue: String) throws -> Amount {
        guard let quantity = try? PIQuantity(rawValue),
              PIHistoryCheckpointValidator.isNonNegativeIntegerQuantity(quantity) else {
            throw HistoryTransactionMapperError.unexpectedError
        }
        return try exactAmount(quantity)
    }

    private static let amountLocale = Locale(identifier: "en_US_POSIX")

    private static func exactAmount(_ quantity: PIQuantity) throws -> Amount {
        // Every UInt64 fits exactly in Decimal. Larger integers and fractions
        // still need a round trip because Decimal(string:) can silently round.
        let rawValue = quantity.rawValue
        if let integer = UInt64(rawValue) {
            return Amount(value: Decimal(integer))
        }
        guard var parsed = Decimal(string: rawValue, locale: amountLocale), parsed.isFinite,
              canonicalDecimal(NSDecimalString(&parsed, amountLocale)) == canonicalDecimal(rawValue) else {
            throw HistoryTransactionMapperError.unexpectedError
        }
        return Amount(value: parsed)
    }

    private static func canonicalDecimal(_ value: String) -> Substring {
        let bytes = value.utf8
        guard bytes.last == 0x30, let point = bytes.firstIndex(of: 0x2E) else {
            return value[...]
        }
        if let last = bytes.lastIndex(where: { $0 != 0x30 }), last > point {
            return value[...last]
        }
        return value[..<point]
    }
}

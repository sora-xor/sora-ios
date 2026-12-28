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
//
import BigInt
import IrohaCrypto
import SSFUtils

extension AssetTransactionData {
    private static func historyFee(_ value: String, precision: Int16) -> Decimal {
        if let atomic = BigUInt(value) {
            return Decimal.fromSubstrateAmount(atomic, precision: precision) ?? .zero
        }
        guard let amount = AmountDecimal(string: value)?.decimalValue, amount >= .zero else { return .zero }
        return amount
    }

    static func createTransaction(
        from item: TransactionHistoryItem,
        address: String,
        networkType: SNAddressType,
        asset: WalletAsset,
        addressFactory: SS58AddressFactoryProtocol,
        assets: [WalletAsset] = []
    ) -> AssetTransactionData {
        if item.callPath.isTransfer {
            return createLocalTransfer(
                from: item,
                address: address,
                networkType: networkType,
                asset: asset,
                addressFactory: addressFactory
            )
        }

        if item.callPath.isMigration {
            return createMigration(from: item)
        }

        if item.callPath.isSwap {
            return createLocalSwap(
                from: item,
                address: address,
                asset: asset,
                assets: assets
            )
        }

        if item.callPath.isDepositLiquidity {
            return createTransactionForDepositLiquidity(
                from: item,
                address: address,
                networkType: networkType,
                asset: asset,
                addressFactory: addressFactory
            )
        }

        if item.callPath.isUtilityBatch,
           depositLiquidityCall(from: item) != nil {
            return createTransactionForDepositLiquidity(
                from: item,
                address: address,
                networkType: networkType,
                asset: asset,
                addressFactory: addressFactory
            )
        }

        if item.callPath.isWithdrawLiquidity {
            return createTransactionForWithdrawLiquidity(
                from: item,
                address: address,
                networkType: networkType,
                asset: asset,
                addressFactory: addressFactory
            )
        }

        if item.callPath.isReferral {
            return createTransactionForReferral(
                from: item,
                address: address,
                networkType: networkType,
                asset: asset,
                addressFactory: addressFactory
            )
        }

        return createLocalExtrinsic(
            from: item,
            address: address,
            networkType: networkType,
            asset: asset,
            addressFactory: addressFactory
        )
    }

    private static func createTransactionForDepositLiquidity(
        from item: TransactionHistoryItem,
        address: String,
        networkType: SNAddressType,
        asset: WalletAsset,
        addressFactory: SS58AddressFactoryProtocol
    ) -> AssetTransactionData {

        let deposit = depositLiquidityCall(from: item)

        let desiredA = deposit?.desiredA ?? 0
        let desiredB = deposit?.desiredB ?? 0

        let desiredADecimal = Decimal.fromSubstrateAmount(desiredA, precision: asset.precision) ?? .zero
        let desiredBDecimal = Decimal.fromSubstrateAmount(desiredB, precision: asset.precision) ?? .zero

        let feeDecimal: Decimal = historyFee(item.fee, precision: asset.precision)
        let fee = AssetTransactionFee(
            identifier: asset.identifier,
            assetId: asset.identifier,
            amount: AmountDecimal(value: feeDecimal),
            context: nil
        )

        return AssetTransactionData(
            transactionId: item.txHash,
            status: item.status.walletValue,
            assetId: deposit?.assetB.value ?? "?",
            peerId: deposit?.assetA.value ?? "??",
            peerFirstName: nil,
            peerLastName: nil,
            peerName: deposit?.assetA.value,
            details: desiredADecimal.description,
            amount: AmountDecimal(value: desiredBDecimal),
            fees: [fee],
            timestamp: item.timestamp,
            type: TransactionType.liquidityAdd.rawValue,
            reason: nil,
            context: nil
        )
    }

    static func depositLiquidityCall(
        from item: TransactionHistoryItem
    ) -> DepositLiquidityCall? {
        if let directCall = try? JSONDecoder.scaleCompatible().decode(
            RuntimeCall<DepositLiquidityCall>.self,
            from: item.call
        ), directCall.moduleName == CallCodingPath.depositLiquidity.moduleName,
           directCall.callName == CallCodingPath.depositLiquidity.callName {
            return directCall.args
        }

        guard let batchCall = try? JSONDecoder.scaleCompatible().decode(
            RuntimeCall<BatchArgs>.self,
            from: item.call
        ), batchCall.moduleName == KnowRuntimeModule.Utitlity.name,
           (
               batchCall.callName == KnowRuntimeModule.Utitlity.batch
                   || batchCall.callName == KnowRuntimeModule.Utitlity.batchAll
           ) else {
            return nil
        }

        return batchCall.args.calls.lazy.compactMap { encodedCall in
            try? encodedCall.map(to: RuntimeCall<DepositLiquidityCall>.self)
        }.first(where: { call in
            call.moduleName == CallCodingPath.depositLiquidity.moduleName
                && call.callName == CallCodingPath.depositLiquidity.callName
        })?.args
    }

    private static func createTransactionForWithdrawLiquidity(
        from item: TransactionHistoryItem,
        address: String,
        networkType: SNAddressType,
        asset: WalletAsset,
        addressFactory: SS58AddressFactoryProtocol
    ) -> AssetTransactionData {
        
        let withdraw = try? JSONDecoder.scaleCompatible().decode(RuntimeCall<WithdrawLiquidityCall>.self, from: item.call).args

        let desiredA = withdraw?.minA ?? 0
        let desiredB = withdraw?.minB ?? 0

        let desiredADecimal = Decimal.fromSubstrateAmount(desiredA, precision: asset.precision) ?? .zero
        let desiredBDecimal = Decimal.fromSubstrateAmount(desiredB, precision: asset.precision) ?? .zero

        let feeDecimal: Decimal = historyFee(item.fee, precision: asset.precision)
        let fee = AssetTransactionFee(
            identifier: asset.identifier,
            assetId: asset.identifier,
            amount: AmountDecimal(value: feeDecimal),
            context: nil
        )

        let assetId: String = withdraw?.assetB.value ?? "?"
        let peerId: String = withdraw?.assetA.value ?? "??"

        return AssetTransactionData(
            transactionId: item.txHash,
            status: item.status.walletValue,
            assetId: assetId,
            peerId: peerId,
            peerFirstName: nil,
            peerLastName: nil,
            peerName: assetId,
            details: desiredADecimal.description,
            amount: AmountDecimal(value: desiredBDecimal),
            fees: [fee],
            timestamp: item.timestamp,
            type: TransactionType.liquidityRemoval.rawValue,
            reason: nil,
            context: nil
        )
    }

    private static func createTransactionForReferral(
        from item: TransactionHistoryItem,
        address: String,
        networkType: SNAddressType,
        asset: WalletAsset,
        addressFactory: SS58AddressFactoryProtocol
    ) -> AssetTransactionData {
        let status = item.status.walletValue

        var type: ReferralMethodType = .setReferrer

        if item.callPath.callName == CallCodingPath.bondReferralBalance.callName {
            type = .bond
        }

        if item.callPath.callName == CallCodingPath.unbondReferralBalance.callName {
            type = .unbond
        }

        let setReferrerCall = try? JSONDecoder.scaleCompatible().decode(RuntimeCall<SetReferrerCall>.self, from: item.call).args

        let bondUnbondCall = try? JSONDecoder.scaleCompatible().decode(RuntimeCall<ReferralBalanceCall>.self, from: item.call).args

        let amount = Decimal.fromSubstrateAmount(bondUnbondCall?.balance ?? .zero, precision: asset.precision) ?? 0.0

        let feeAmount: Decimal = historyFee(item.fee, precision: asset.precision)

        let fee = AssetTransactionFee(
            identifier: asset.identifier,
            assetId: asset.identifier,
            amount: AmountDecimal(value: feeAmount),
            context: nil
        )

        let referrer: String = (try? addressFactory.address(fromAccountId: setReferrerCall?.referrer ?? Data(), type: 69)) ?? ""

        let context: [String: String]? = [TransactionContextKeys.blockHash: item.txHash,
                                          TransactionContextKeys.sender: address,
                                          TransactionContextKeys.referrer: referrer,
                                          TransactionContextKeys.referralTransactionType: type.rawValue]

        return AssetTransactionData(
            transactionId: item.identifier,
            status: status,
            assetId: asset.identifier,
            peerId: address,
            peerFirstName: nil,
            peerLastName: nil,
            peerName: nil,
            details: "",
            amount: AmountDecimal(value: amount),
            fees: [fee],
            timestamp: item.timestamp,
            type: TransactionType.referral.rawValue,
            reason: nil,
            context: context
        )
    }

    private static func createLocalSwap(
        from item: TransactionHistoryItem,
        address: String,
        asset: WalletAsset,
        assets: [WalletAsset]
    ) -> AssetTransactionData {

        let swap = try? JSONDecoder.scaleCompatible().decode(RuntimeCall<SwapCall>.self, from: item.call).args
        let source = swap?.liquiditySourceType.first?.first ?? nil
        let marketType = source.flatMap(LiquiditySourceType.init(rawValue:)) ?? .smart
        let amountStruct = swap?.amount.values.first
        let desired = amountStruct?.type == .desiredOutput
            ? amountStruct?.slip ?? 0 : amountStruct?.desired ?? 0
        let slip = amountStruct?.type == .desiredOutput
            ? amountStruct?.desired ?? 0 : amountStruct?.slip ?? 0

        // The saved call holds each amount in the units of its own asset, as
        // it was signed. An asset the account no longer lists falls back to
        // the fee asset's decimals, as before.
        func precision(of assetId: String?) -> Int16 {
            assets.first(where: { $0.identifier == assetId })
                .flatMap(WalletAssetPrecision.signing(for:)) ?? asset.precision
        }
        let amountDecimal = Decimal.fromSubstrateAmount(
            slip,
            precision: precision(of: swap?.outputAssetId.value)
        ) ?? .zero
        let fromAmountDecimal = Decimal.fromSubstrateAmount(
            desired,
            precision: precision(of: swap?.inputAssetId.value)
        ) ?? .zero

        let feeDecimal: Decimal = historyFee(item.fee, precision: asset.precision)
        let fee = AssetTransactionFee(
            identifier: asset.identifier,
            assetId: asset.identifier,
            amount: AmountDecimal(value: feeDecimal),
            context: nil
        )

        return AssetTransactionData(
            transactionId: item.txHash,
            status: item.status.walletValue,
            assetId: swap?.outputAssetId.value ?? "?",
            peerId: swap?.inputAssetId.value ?? "??",
            peerFirstName: nil,
            peerLastName: nil,
            peerName: marketType.rawValue,
            details: fromAmountDecimal.description,
            amount: AmountDecimal(value: amountDecimal),
            fees: [fee],
            timestamp: item.timestamp,
            type: TransactionType.swap.rawValue,
            reason: nil,
            context: nil)
    }

    private static func createMigration(from item: TransactionHistoryItem ) -> AssetTransactionData {
        let call = try? JSONDecoder.scaleCompatible().decode(RuntimeCall<MigrateCall>.self, from: item.call).args

        return AssetTransactionData(
            transactionId: item.txHash,
            status: item.status.walletValue,
            assetId: "",
            peerId: "",
            peerFirstName: nil,
            peerLastName: nil,
            peerName: call?.irohaAddress,
            details: "",
            amount: AmountDecimal(value: 0),
            fees: [],
            timestamp: item.timestamp,
            type: TransactionType.migration.rawValue,
            reason: nil,
            context: nil)


    }

    private static func createLocalTransfer(
        from item: TransactionHistoryItem,
        address: String,
        networkType: SNAddressType,
        asset: WalletAsset,
        addressFactory: SS58AddressFactoryProtocol
    ) -> AssetTransactionData {
        let peerAddress = (item.sender == address ? item.receiver : item.sender) ?? item.sender

        let accountId = try? addressFactory.accountId(
            fromAddress: peerAddress,
            type: networkType
        )

        let call = try? JSONDecoder.scaleCompatible().decode(RuntimeCall<RecordedTransferArguments>.self, from: item.call).args

        let assetId = call?.assetId.value ?? asset.identifier

        let peerId = accountId?.toHex() ?? peerAddress
        let feeDecimal: Decimal = historyFee(item.fee, precision: 18)

        let fee = AssetTransactionFee(
            identifier: WalletAssetId.xor.rawValue,
            assetId: WalletAssetId.xor.rawValue,
            amount: AmountDecimal(value: feeDecimal),
            context: nil
        )

        let amount: Decimal = {
            guard let call else { return .zero }
            guard let stored = call.reviewedPrecision else {
                // Older local rows have no tag. Preserve their original display convention.
                return Decimal.fromSubstrateAmount(call.amount, precision: asset.precision) ?? .zero
            }
            guard let precision = Int16(stored), String(precision) == stored,
                  (0...18).contains(precision),
                  WalletAssetPrecision.pinned(for: assetId).map({ Int16($0) == precision }) ?? true,
                  let value = Decimal.fromSubstrateAmount(call.amount, precision: precision),
                  value.exactTransferUnits(precision: precision) == call.amount else { return .zero }
            return value
        }()

        let type = item.sender == address ? TransactionType.outgoing :
            TransactionType.incoming

        return AssetTransactionData(
            transactionId: item.txHash,
            status: item.status.walletValue,
            assetId: assetId,
            peerId: peerId,
            peerFirstName: nil,
            peerLastName: nil,
            peerName: peerAddress,
            details: "",
            amount: AmountDecimal(value: amount),
            fees: [fee],
            timestamp: item.timestamp,
            type: type.rawValue,
            reason: nil,
            context: [TransactionContextKeys.extrinsicHash: item.txHash]
        )
    }

    private static func createLocalExtrinsic(
        from item: TransactionHistoryItem,
        address: String,
        networkType: SNAddressType,
        asset: WalletAsset,
        addressFactory: SS58AddressFactoryProtocol
    ) -> AssetTransactionData {
        let amount: Decimal = historyFee(item.fee, precision: asset.precision)

        let accountId = try? addressFactory.accountId(
            fromAddress: item.sender,
            type: networkType
        )

        let peerId = accountId?.toHex() ?? address

        return AssetTransactionData(
            transactionId: item.identifier,
            status: item.status.walletValue,
            assetId: asset.identifier,
            peerId: peerId,
            peerFirstName: item.callPath.moduleName,
            peerLastName: item.callPath.callName,
            peerName: "\(item.callPath.moduleName) \(item.callPath.callName)",
            details: "",
            amount: AmountDecimal(value: amount),
            fees: [],
            timestamp: item.timestamp,
            type: TransactionType.extrinsic.rawValue,
            reason: nil,
            context: [TransactionContextKeys.extrinsicHash: item.txHash]
        )
    }
}

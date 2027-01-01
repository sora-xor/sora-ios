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
import SSFUtils

extension TransactionHistoryItem {
    static func createFromSubscriptionResult(
        _ result: TransactionSubscriptionResult,
        address: String
    ) -> TransactionHistoryItem? {
        do {
            let processing = result.processingResult
            let extrinsic = processing.extrinsic
            guard extrinsic.signature != nil else { return nil }

            // The processor already verified which side belongs to this wallet
            // and formatted the other account using the same chain prefix.
            let sender: String
            let receiver: String
            if processing.callPath.isTransfer {
                guard let peer = processing.peerId else { return nil }
                sender = processing.isSentByAccount ? address : peer
                receiver = processing.isSentByAccount ? peer : address
            } else {
                guard processing.isSentByAccount else { return nil }
                sender = address
                receiver = ""
            }

            let encodedCall = try JSONEncoder.scaleCompatible().encode(extrinsic.call)

            return TransactionHistoryItem(
                sender: sender,
                receiver: receiver,
                status: processing.isSuccess ? .success : .failed,
                txHash: result.extrinsicHash.toHex(includePrefix: true),
                timestamp: Int64(Date().timeIntervalSince1970),
                fee: String(processing.fee ?? 0),
                blockNumber: result.blockNumber,
                txIndex: result.txIndex,
                callPath: processing.callPath,
                call: encodedCall
            )
        } catch {
            return nil
        }
    }
}

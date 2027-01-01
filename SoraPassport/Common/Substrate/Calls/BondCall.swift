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

import BigInt
import Foundation

// The SORA staking pallet takes a compact u128 and a reward destination.
// Controller is one of the reward destinations.
struct BondCall: Codable {
    let value: BigUInt
    let payee: RewardDestinationArg

    private enum CodingKeys: String, CodingKey {
        case value, payee, controller
    }

    init(value: BigUInt, payee: RewardDestinationArg) {
        self.value = value
        self.payee = payee
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        guard !fields.contains(.controller) else {
            throw DecodingError.dataCorruptedError(forKey: .controller, in: fields,
                                                    debugDescription: "Unsupported legacy staking controller")
        }
        let decimal = try fields.decode(String.self, forKey: .value)
        guard decimal.utf8.count <= 39, let amount = BigUInt(decimal, radix: 10),
              amount.bitWidth <= 128, String(amount) == decimal else {
            throw DecodingError.dataCorruptedError(forKey: .value, in: fields,
                                                    debugDescription: "Expected a decimal u128")
        }
        value = amount
        payee = try fields.decode(RewardDestinationArg.self, forKey: .payee)
    }

    func encode(to encoder: Encoder) throws {
        guard value.bitWidth <= 128 else {
            throw EncodingError.invalidValue(value, .init(codingPath: encoder.codingPath,
                                                           debugDescription: "Bond exceeds u128"))
        }
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(String(value), forKey: .value)
        try fields.encode(payee, forKey: .payee)
    }
}

enum RewardDestinationArg: Codable {
    case staked
    case stash
    case controller
    case account(Data)
    case none

    private enum Tag: String, Codable {
        case staked = "Staked"
        case stash = "Stash"
        case controller = "Controller"
        case account = "Account"
        case none = "None"
    }

    init(from decoder: Decoder) throws {
        var fields = try decoder.unkeyedContainer()
        let tag = try fields.decode(Tag.self)
        switch tag {
        case .staked: self = .staked
        case .stash: self = .stash
        case .controller: self = .controller
        case .none: self = .none
        case .account:
            let address = try fields.decode(Data.self)
            guard address.count == 32 else {
                throw DecodingError.dataCorruptedError(in: fields, debugDescription: "Expected AccountId32")
            }
            self = .account(address)
        }
        if tag != .account {
            // SSF may decode a fieldless variant as an empty struct.
            if try !fields.decodeNil() {
                let empty = try fields.decode([String: String].self)
                guard empty.isEmpty else {
                    throw DecodingError.dataCorruptedError(in: fields, debugDescription: "Unexpected reward payload")
                }
            }
        }
        guard fields.isAtEnd else {
            throw DecodingError.dataCorruptedError(in: fields, debugDescription: "Unexpected reward fields")
        }
    }

    func encode(to encoder: Encoder) throws {
        var fields = encoder.unkeyedContainer()
        switch self {
        case .staked: try fields.encode(Tag.staked)
        case .stash: try fields.encode(Tag.stash)
        case .controller: try fields.encode(Tag.controller)
        case .none: try fields.encode(Tag.none)
        case .account(let address):
            guard address.count == 32 else {
                throw EncodingError.invalidValue(address, .init(codingPath: fields.codingPath,
                                                                 debugDescription: "Expected AccountId32"))
            }
            try fields.encode(Tag.account)
            try fields.encode(address)
            return
        }
        try fields.encodeNil()
    }
}

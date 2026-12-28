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

struct NominateCall: Codable {
    let targets: [Data]

    private enum CodingKeys: String, CodingKey {
        case targets
    }

    init(targets: [Data]) {
        self.targets = targets
    }

    // The runtime expects Vec<AccountId32>. Check each boundary before SSF
    // concatenates the fixed arrays, even when their total length looks right.
    private var validTargets: Bool {
        UInt32(exactly: targets.count) != nil && targets.allSatisfy { $0.count == 32 }
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        targets = try fields.decode([Data].self, forKey: .targets)
        guard validTargets else {
            throw DecodingError.dataCorruptedError(forKey: .targets, in: fields,
                                                    debugDescription: "Expected a vector of AccountId32")
        }
    }

    func encode(to encoder: Encoder) throws {
        guard validTargets else {
            throw EncodingError.invalidValue(targets, .init(codingPath: encoder.codingPath,
                                                             debugDescription: "Expected a vector of AccountId32"))
        }
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(targets, forKey: .targets)
    }
}

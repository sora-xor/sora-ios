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

public final class ExplorePoolView: ExplorePairView {
    func configure(with model: ExplorePoolViewModel, rank: String) {
        let loading = model.poolId == nil
        configurePool(model, rank: rank, placeholder: loading && LitMotion.allowed ? .shimmer : .none)
        // A loaded pool without a rate gives the whole row to its name.
        showsRate = loading || !(model.apy ?? "").isEmpty
    }

    func configureForSupply(_ model: ExplorePoolViewModel) {
        configurePool(model, rank: "", placeholder: .none)
        showsRate = true
    }

    private func configurePool(_ model: ExplorePoolViewModel, rank: String, placeholder: SoramitsuLoadingPlaceholderType) {
        configurePair(rank: rank, base: model.baseAssetIcon, target: model.targetAssetIcon,
                      title: model.title, tvl: model.tvl, rate: model.apy, placeholder: placeholder)
    }
}

extension ExplorePoolView: ExploreRowDescribing {
    var spokenTexts: [String?] {
        [serialNumber.sora.text, titleLabel.sora.text, subtitleLabel.sora.text, amountUpLabel.sora.text]
    }
}

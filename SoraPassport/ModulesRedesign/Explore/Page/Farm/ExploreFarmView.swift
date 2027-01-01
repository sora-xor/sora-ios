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

public final class ExploreFarmView: ExplorePairView {
    public let rewardImageView = SoramitsuImageView()

    override init(frame: CGRect = .zero) {
        super.init(frame: frame)
        icons.addBadge(rewardImageView)
    }

    func configure(with model: ExploreFarmViewModel, rank: String) {
        let placeholder: SoramitsuLoadingPlaceholderType = model.farmId == nil && LitMotion.allowed ? .shimmer : .none
        configurePair(rank: rank, base: model.baseAssetIcon, target: model.targetAssetIcon,
                      title: model.title, tvl: model.tvl, rate: model.apr, placeholder: placeholder)
        rewardImageView.sora.picture = model.rewardAssetIcon.map { .logo(image: $0) }
        rewardImageView.sora.loadingPlaceholder.type = placeholder
    }
}

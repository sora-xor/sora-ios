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
import Combine
import UIKit

/// A list with its own table: what search shows its results in.
protocol ExplorePageViewModelProtocol {
    var snapshotPublisher: Published<ExplorePageSnapshot>.Publisher { get }
    var isNeedHeaders: Bool { get }
    func setup()
    func setSearchActive(_ active: Bool)
    func didSelect(with item: ExplorePageSectionItem?)
    func searchTextChanged(with text: String)
}

extension ExplorePageViewModelProtocol {
    func setSearchActive(_ active: Bool) {}
}

final class ExplorePageSection {
    var id = UUID()
    let items: [ExplorePageSectionItem]

    init(items: [ExplorePageSectionItem]) {
        self.items = items
    }
}

enum ExplorePageSectionItem: Hashable {
    case asset(ExploreAssetItem)
    case pool(ExplorePoolItem)
    case farm(ExploreFarmItem)
}

extension ExplorePageSection: Hashable {
    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }

    static func == (lhs: ExplorePageSection, rhs: ExplorePageSection) -> Bool {
        lhs.id == rhs.id
    }
}

typealias ExplorePageDataSource = UITableViewDiffableDataSource<ExplorePageSection, ExplorePageSectionItem>
typealias ExplorePageSnapshot = NSDiffableDataSourceSnapshot<ExplorePageSection, ExplorePageSectionItem>

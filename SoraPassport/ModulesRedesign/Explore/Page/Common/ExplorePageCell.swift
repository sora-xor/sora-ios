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

@MainActor
protocol ExploreRow: UIView {
    associatedtype Item
    init(frame: CGRect)
    func set(item: Item)
}

extension ExploreAssetView: ExploreRow {
    func set(item: ExploreAssetItem) {
        let model = item.assetViewModel
        serialNumber.sora.text = item.serialNumber
        assetImageView.sora.picture = model.icon.map { .logo(image: $0) }
        assetImageView.sora.loadingPlaceholder.type = model.icon == nil ? .shimmer : .none
        titleLabel.sora.text = model.title
        titleLabel.sora.loadingPlaceholder.type = model.title == nil ? .shimmer : .none
        subtitleLabel.sora.text = model.marketCap.value
        subtitleLabel.sora.loadingPlaceholder.type = model.marketCap.shimmerType
        amountUpLabel.sora.text = model.price
        amountUpLabel.sora.loadingPlaceholder.type = model.price == nil ? .shimmer : .none
        amountDownLabel.sora.attributedText = model.deltaPrice.value ?? nil
        amountDownLabel.sora.loadingPlaceholder.type = model.deltaPrice.shimmerType
    }
}

extension ExplorePoolView: ExploreRow {
    func set(item: ExplorePoolItem) {
        configure(with: item.poolViewModel, rank: item.serialNumber)
    }
}

extension ExploreFarmView: ExploreRow {
    func set(item: ExploreFarmItem) {
        configure(with: item.farmViewModel, rank: item.serialNumber)
    }
}

typealias ExploreAssetCell = ExplorePageCell<ExploreAssetView>
typealias ExplorePoolCell = ExplorePageCell<ExplorePoolView>
typealias ExploreFarmCell = ExplorePageCell<ExploreFarmView>

final class ExplorePageCell<Row: ExploreRow>: SoramitsuTableViewCell {
    private let row = Row(frame: .zero)
    private static var identifier: String { String(describing: Row.self) }

    static func register(in table: UITableView) {
        table.register(self, forCellReuseIdentifier: identifier)
    }

    static func dequeue(in table: UITableView, at indexPath: IndexPath, item: Row.Item) -> UITableViewCell {
        guard let cell = table.dequeueReusableCell(withIdentifier: identifier, for: indexPath) as? ExplorePageCell else {
            assertionFailure("Unexpected cell for \(identifier)")
            return UITableViewCell()
        }
        cell.set(item: item)
        return cell
    }

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        contentView.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 24),
            row.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            row.topAnchor.constraint(equalTo: contentView.topAnchor),
            row.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func set(item: Row.Item) {
        row.set(item: item)
    }
}

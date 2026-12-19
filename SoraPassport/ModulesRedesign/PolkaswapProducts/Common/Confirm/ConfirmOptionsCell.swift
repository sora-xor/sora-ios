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

final class ConfirmOptionsCell: SoramitsuTableViewCell {
    
    private lazy var optionsView: OptionsView = {
        let view = OptionsView()
        // The settings of the swap being confirmed, shown, not changed here.
        view.isEditable = false
        view.showsMarket = false
        return view
    }()
    
    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        setupView()
        setupConstraints()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setupView() {
        contentView.addSubview(optionsView)
    }

    override func willMeasure(forWidth width: CGFloat) {
        optionsView.prepare(forWidth: width - 32)
    }

    private func setupConstraints() {
        // The card of rows is as wide as the column and as tall as its rows.
        let bottom = optionsView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor)
        bottom.priority = UILayoutPriority(999)
        NSLayoutConstraint.activate([
            optionsView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            optionsView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
            optionsView.topAnchor.constraint(equalTo: contentView.topAnchor),
            bottom
        ])
    }
}

extension ConfirmOptionsCell: SoramitsuTableViewCellProtocol {
    func set(item: SoramitsuTableViewItemProtocol, context: SoramitsuTableViewContext?) {
        guard let item = item as? ConfirmOptionsItem else {
            assertionFailure("Incorect type of item")
            return
        }
        
        optionsView.slipageButton.sora.title = item.toleranceText
        optionsView.marketButton.sora.title = item.market?.displayTitle
        optionsView.showsMarket = item.market != nil
        willMeasure(forWidth: bounds.width)
    }
}


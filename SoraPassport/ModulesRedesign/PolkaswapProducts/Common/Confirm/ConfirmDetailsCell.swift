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

final class ConfirmDetailsCell: SoramitsuTableViewCell {
    
    
    private let stackView: SoramitsuStackView = {
        var view = SoramitsuStackView()
        view.sora.backgroundColor = .custom(uiColor: .white)
        view.sora.axis = .vertical
        view.sora.cornerRadius = .max
        view.sora.distribution = .fill
        view.sora.material = .solid
        view.spacing = 9
        view.layoutMargins = UIEdgeInsets(top: 14, left: 16, bottom: 14, right: 16)
        view.isLayoutMarginsRelativeArrangement = true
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
        contentView.addSubview(stackView)
    }

    private let inset: CGFloat = 16

    private func setupConstraints() {
        // The previous row height stays fixed until the table has measured an expansion.
        let bottom = stackView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor)
        bottom.priority = UILayoutPriority(999)
        NSLayoutConstraint.activate([
            stackView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: inset),
            stackView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -inset),
            stackView.topAnchor.constraint(equalTo: contentView.topAnchor),
            bottom
        ])
    }

    override func willMeasure(forWidth width: CGFloat) {
        let rowWidth = width - 2 * inset - stackView.layoutMargins.left - stackView.layoutMargins.right
        for view in stackView.arrangedSubviews {
            (view as? DetailView)?.prepareTransactionRow(forWidth: rowWidth)
            (view as? SwapQuoteDetailsView)?.prepareRows(forWidth: rowWidth)
        }
    }
}

extension ConfirmDetailsCell: SoramitsuTableViewCellProtocol {
    func set(item: SoramitsuTableViewItemProtocol, context: SoramitsuTableViewContext?) {
        guard let item = item as? ConfirmDetailsItem else {
            assertionFailure("Incorect type of item")
            return
        }

        stackView.arrangedSubviews.forEach { subview in
            stackView.removeArrangedSubview(subview)
            subview.removeFromSuperview()
        }
        
        let primary = item.detailViewModels.filter { !$0.isSecondaryQuoteDetail }
        let secondary = item.detailViewModels.filter(\.isSecondaryQuoteDetail)
        for (index, model) in primary.enumerated() {
            if index > 0 {
                let separator = SoramitsuView()
                separator.heightAnchor.constraint(equalToConstant: 1).isActive = true
                separator.sora.backgroundColor = .bgPage
                stackView.addArrangedSubview(separator)
            }
            stackView.addArrangedSubview(DetailView(transaction: model))
        }
        if !secondary.isEmpty {
            let disclosure = SwapQuoteDetailsView(expansion: item.quoteExpansion)
            disclosure.set(secondary)
            disclosure.onResize = { [weak table = context?.scrollView] in
                table?.performBatchUpdates(nil)
            }
            stackView.addArrangedSubview(disclosure)
        }
    }
}

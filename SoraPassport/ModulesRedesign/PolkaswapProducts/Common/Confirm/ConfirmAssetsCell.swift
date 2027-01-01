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

final class ConfirmAssetsCell: SoramitsuTableViewCell {
    
    private let stackView: SoramitsuStackView = {
        var view = SoramitsuStackView()
        view.sora.material = .glass
        view.sora.cornerRadius = .max
        view.sora.axis = .vertical
        view.sora.alignment = .fill
        view.spacing = 8
        return view
    }()

    private let firstAsset = ConfirmAssetView()
    private let secondAsset = ConfirmAssetView()
    private let operationImageView = UIImageView()
    /// The arrow's own round pad, over the line between the two amounts.
    private let operationPad = GlassView()
    private var imageBindings: [WalletImageBinding] = []

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        setupView()
        setupConstraints()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func prepareForReuse() {
        super.prepareForReuse()
        imageBindings.removeAll()
        firstAsset.imageView.image = nil
        secondAsset.imageView.image = nil
    }

    override func willMeasure(forWidth width: CGFloat) {
        firstAsset.prepare(forWidth: width - 32)
        secondAsset.prepare(forWidth: width - 32)
    }

    private func setupView() {
        let divider = UIView()
        divider.backgroundColor = Lit.rule
        divider.heightAnchor.constraint(equalToConstant: 1).isActive = true
        stackView.addArrangedSubviews(firstAsset, divider, secondAsset)
        operationImageView.translatesAutoresizingMaskIntoConstraints = false
        operationImageView.contentMode = .center
        operationImageView.tintColor = Lit.inkSecondary
        operationImageView.isAccessibilityElement = false
        operationPad.translatesAutoresizingMaskIntoConstraints = false
        operationPad.shape = .capsule
        operationPad.contentView.addSubview(operationImageView)
        contentView.addSubviews(stackView, operationPad)
        operationPad.centerYAnchor.constraint(equalTo: divider.centerYAnchor).isActive = true
    }

    private func setupConstraints() {
        NSLayoutConstraint.activate([
            stackView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            stackView.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            stackView.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            stackView.topAnchor.constraint(equalTo: contentView.topAnchor),
            
            operationPad.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            operationPad.widthAnchor.constraint(equalToConstant: 32),
            operationPad.heightAnchor.constraint(equalToConstant: 32),
            operationImageView.centerXAnchor.constraint(equalTo: operationPad.centerXAnchor),
            operationImageView.centerYAnchor.constraint(equalTo: operationPad.centerYAnchor)
        ])
    }
}

extension ConfirmAssetsCell: SoramitsuTableViewCellProtocol {
    func set(item: SoramitsuTableViewItemProtocol, context: SoramitsuTableViewContext?) {
        guard let item = item as? ConfirmAssetsItem else {
            assertionFailure("Incorect type of item")
            return
        }
        
        imageBindings.removeAll(keepingCapacity: true)
        for (view, model) in [(firstAsset, item.firstAssetImageModel), (secondAsset, item.secondAssetImageModel)] {
            imageBindings.append(WalletImageBinding(model.imageViewModel, to: view.imageView,
                                                     placeholder: PortfolioGlyphs.emptyTokenImage()))
            view.symbolLabel.sora.text = model.symbol
            view.amountLabel.sora.text = model.amountText
            view.isAccessibilityElement = true
            view.accessibilityLabel = "\(model.amountText) \(model.symbol)"
        }
        let isSwap = item.operationImageName == "Wallet/swapArrow"
        operationImageView.image = isSwap ? UIImage(systemName: "arrow.down") : UIImage(named: item.operationImageName)
        operationPad.isHidden = operationImageView.image == nil
        firstAsset.accessibilityLabel = [isSwap ? R.string.localizable.swapWantFrom(preferredLanguages: .currentLocale) : nil,
                                         firstAsset.accessibilityLabel].compactMap { $0 }.joined(separator: ", ")
        secondAsset.accessibilityLabel = [isSwap ? R.string.localizable.swapWantTo(preferredLanguages: .currentLocale) : nil,
                                          secondAsset.accessibilityLabel].compactMap { $0 }.joined(separator: ", ")
    }
}


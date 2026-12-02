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
import UIKit
import SoraUIKit

final class BalanceDetailsViewController: SoramitsuViewController {

    private let stackView: SoramitsuStackView = {
        var view = SoramitsuStackView()
        view.sora.backgroundColor = .bgSurface
        view.sora.axis = .vertical
        view.sora.distribution = .fill
        view.sora.cornerRadius = .max
        view.sora.shadow = .small
        view.layoutMargins = UIEdgeInsets(top: 24, left: 24, bottom: 24, right: 24)
        view.isLayoutMarginsRelativeArrangement = true
        view.spacing = 0
        return view
    }()
    

    var viewModels: [BalanceDetailViewModel]

    init(viewModels: [BalanceDetailViewModel]) {
        self.viewModels = viewModels
        super.init()
    }

    required init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        setupView()
        setupConstraints()
        
        for (index, model) in viewModels.enumerated() {
            let view = BalanceDetailView()
            view.viewModel = model
            view.heightAnchor.constraint(equalToConstant: 48).isActive = true
            stackView.addArrangedSubview(view)
            
            if index != viewModels.count - 1 {
                let view = SoramitsuView()
                view.heightAnchor.constraint(equalToConstant: 24).isActive = true
                
                if index != 0 {
                    let separatorView = SoramitsuView()
                    separatorView.sora.backgroundColor = .fgOutline
                    view.addSubview(separatorView)
                    separatorView.heightAnchor.constraint(equalToConstant: 1).isActive = true
                    separatorView.centerXAnchor.constraint(equalTo: view.centerXAnchor).isActive = true
                    separatorView.centerYAnchor.constraint(equalTo: view.centerYAnchor).isActive = true
                    separatorView.leadingAnchor.constraint(equalTo: view.leadingAnchor).isActive = true
                }

                stackView.addArrangedSubview(view)
            }
        }
    }

    private func setupView() {
        soramitsuView.sora.backgroundColor = .custom(uiColor: .clear)
        view.addSubview(stackView)
    }

    /// The panel with its margins, under the card's grabber. A card's height does not count the bottom safe area.
    func fittedHeight(width: CGFloat) -> CGFloat {
        loadViewIfNeeded()
        let panel = stackView.systemLayoutSizeFitting(CGSize(width: width - 32, height: 0),
                                                      withHorizontalFittingPriority: .required,
                                                      verticalFittingPriority: .fittingSizeLevel).height
        return 28 + panel + 16
    }

    private func setupConstraints() {
        NSLayoutConstraint.activate([
            stackView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            stackView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            stackView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -16),
        ])
    }
}

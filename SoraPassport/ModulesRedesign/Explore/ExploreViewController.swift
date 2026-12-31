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
import SoraFoundation
import SoraKeystore
import SoraUIKit
import UIKit

final class ExploreViewController: SoramitsuViewController, ControllerBackedProtocol {

    let home: ExploreHomeViewModelProtocol
    var searchViewModel: ExplorePageViewModelProtocol
    var wireframe: ExploreWireframeProtocol?
    var showPredictionMarkets: (@MainActor () -> Void)?
    let debouncer = Debouncer(interval: 0.8)

    private let searchController = UISearchController(searchResultsController: nil)
    private var cancellables: Set<AnyCancellable> = []

    private(set) lazy var homeView: ExploreHomeView = {
        let view = ExploreHomeView()
        view.openPredictionMarkets = { [weak self] in self?.openPredictionMarkets() }
        view.createPool = { [weak self] in self?.wireframe?.showLiquidity(on: self) }
        if let source = home.comparisonSource {
            view.compare = { [weak self] in
                guard let self else { return }
                let sheet = ExploreComparisonSheet(title: WalletUX.text("Compare tokens"))
                sheet.source = source
                sheet.onPool = { [weak self] in self?.home.select(pool: $0) }
                sheet.present(from: self)
            }
        }
        view.selectToken = { [weak self] in self?.home.select(token: $0) }
        view.selectPool = { [weak self] in self?.home.select(pool: $0) }
        return view
    }()

    private lazy var searchView: ExplorePageView = {
        let view = ExplorePageView()
        view.isHidden = true
        return view
    }()

    init(home: ExploreHomeViewModelProtocol, searchViewModel: ExplorePageViewModelProtocol) {
        self.home = home
        self.searchViewModel = searchViewModel
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        setupView()
        home.contentPublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] content in self?.homeView.show(content) }
            .store(in: &cancellables)
        home.setup()
        searchViewModel.setSearchActive(false)
        searchView.viewModel = searchViewModel
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        homeView.showsPredictionMarkets = SettingsManager.shared.polkamarktEnabled
    }

    private func setupView() {
        searchController.searchBar.placeholder = R.string.localizable.search(preferredLanguages: .currentLocale)
        searchController.searchResultsUpdater = self
        searchController.delegate = self
        searchController.obscuresBackgroundDuringPresentation = false
        updateSearchBar()
        navigationItem.searchController = searchController
        navigationItem.hidesSearchBarWhenScrolling = false

        // Clear: the tab bar controller draws the aurora behind every tab.
        soramitsuView.sora.backgroundColor = .custom(uiColor: .clear)
        homeView.showsPredictionMarkets = SettingsManager.shared.polkamarktEnabled
        view.addSubview(homeView)
        view.addSubview(searchView)

        NSLayoutConstraint.activate([
            homeView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            homeView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            homeView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            homeView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            searchView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            searchView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            // The results are only shown while the search field has the keyboard up: they end above it,
            // or the last of them could never be reached.
            searchView.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
            searchView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
        ])

        SoramitsuUI.updates.addObserver(self)
    }

    private func openPredictionMarkets() {
        guard SettingsManager.shared.polkamarktEnabled else { return }
        showPredictionMarkets?()
    }

    private func updateSearchBar() {
        let color = SoramitsuUI.shared.theme == .light ? UIColor(hex: "#3C3C43", alpha: 0.6) : .white

        searchController.searchBar.searchTextField.attributedPlaceholder = NSAttributedString(
            string: R.string.localizable.search(preferredLanguages: .currentLocale),
            attributes: [NSAttributedString.Key.foregroundColor: color]
        )
        searchController.searchBar.setLeftImage(R.image.magnifyingglass()!, with: 8, tintColor: color)
        searchController.searchBar.searchTextField.textColor = Lit.ink
    }
}

extension ExploreViewController: Localizable {
    func applyLocalization() {
        let languages = localizationManager?.preferredLocalizations
        navigationItem.title = R.string.localizable.commonExplore(preferredLanguages: languages)
        if isViewLoaded {
            homeView.updateTexts()
        }
    }
}

extension ExploreViewController: UISearchResultsUpdating {
    func updateSearchResults(for searchController: UISearchController) {
        debouncer.perform { [weak self] in
            self?.searchViewModel.searchTextChanged(with: searchController.searchBar.text?.lowercased() ?? "")
        }
    }
}

extension ExploreViewController: UISearchControllerDelegate {
    func willPresentSearchController(_ searchController: UISearchController) {
        debouncer.cancel()
        searchViewModel.searchTextChanged(with: searchController.searchBar.text ?? "")
        searchViewModel.setSearchActive(true)
        searchView.isHidden = false
        homeView.isHidden = true
    }

    func willDismissSearchController(_: UISearchController) {
        debouncer.cancel()
        searchViewModel.setSearchActive(false)
        searchView.isHidden = true
        homeView.isHidden = false
    }
}

extension ExploreViewController: SoramitsuObserver {
    func styleDidChange(options: UpdateOptions) {
        updateSearchBar()
    }
}

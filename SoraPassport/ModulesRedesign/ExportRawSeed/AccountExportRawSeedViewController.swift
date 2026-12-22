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
import SoraFoundation
import SoraUIKit
import Anchorage

final class AccountExportRawSeedViewController: SoramitsuViewController, ControllerBackedProtocol {

    var presenter: AccountExportRawSeedPresenterProtocol!
    var onSecretShown: (() -> Void)?
    private var hasSeed = false
    private var rawSeed = ""
    private var revealed = false
    private var hideTimer: Timer?
    private let scrollView = UIScrollView()
    private lazy var revealButton: WalletNeonButton = {
        let button = WalletSafeMode.button(.secondary, title: R.string.localizable.commonShow(preferredLanguages: .currentLocale))
        button.accessibilityIdentifier = "wallet-raw-seed-reveal"
        button.addTarget(self, action: #selector(toggleReveal), for: .touchUpInside)
        return button
    }()
    private var backupPath = ""
    private let pathLabel = UILabel()
    private let copyPathButton = WalletSafeMode.button(.tertiary, title: WalletUX.text("Copy derivation path"))

    private var containerView: SoramitsuView = {
        SoramitsuView().then {
            $0.sora.backgroundColor = .bgSurface
            $0.sora.material = .solid
            $0.sora.cornerRadius = .max
            $0.layer.masksToBounds = true
            $0.sora.shadow = .default
        }
    }()

    private var stackView: SoramitsuStackView = {
        SoramitsuStackView().then {
            $0.sora.axis = .vertical
            $0.spacing = 24
            $0.layer.cornerRadius = 0
            $0.sora.distribution = .fill
        }
    }()

    private var titleLabel: SoramitsuLabel = {
        SoramitsuLabel().then {
            $0.sora.font = FontType.textM
            $0.sora.dynamicTextStyle = .body
            $0.sora.textColor = .fgPrimary
            $0.numberOfLines = 0
        }
    }()

    private var descriptionLabel: SoramitsuLabel = {
        SoramitsuLabel().then {
            $0.sora.font = FontType.mono
            $0.sora.dynamicTextStyle = .body
            $0.sora.lineBreakMode = .byCharWrapping
            $0.accessibilityIdentifier = "wallet-raw-seed-value"
            $0.sora.textColor = .fgPrimary
            $0.numberOfLines = 0
        }
    }()

    /// Only where no raw seed is on this iPhone. The seed itself is never put on the clipboard:
    /// malware on a compromised phone reads it (see `WalletSecretCopy`).
    private var exportJSONButton: SoramitsuButton = {
        SoramitsuButton(size: .large, type: .tonal(.tertiary)).then {
            $0.addTarget(nil, action: #selector(exportJSONTapped), for: .touchUpInside)
            $0.sora.cornerRadius = .circle
        }
    }()

    override func viewDidLoad() {
        super.viewDidLoad()
        soramitsuView.sora.backgroundColor = .bgPage
        configure()
        // Also when the scene moves to another screen (a phone folded or unfolded).
        [UIApplication.willResignActiveNotification, UIScreen.capturedDidChangeNotification,
         UIApplication.userDidTakeScreenshotNotification, WalletDisplay.screenDidChangeNotification].forEach {
            NotificationCenter.default.addObserver(self, selector: #selector(hideSeed), name: $0, object: nil)
        }
        presenter.exportRawSeed()
    }

    func set(rawSeed: String, derivationPath: String) {
        backupPath = derivationPath
        self.rawSeed = rawSeed
        hasSeed = !rawSeed.isEmpty
        hideSeed()
    }

    deinit { hideTimer?.invalidate(); NotificationCenter.default.removeObserver(self) }

    override func viewWillDisappear(_ animated: Bool) {
        hideSeed()
        super.viewWillDisappear(animated)
    }

    @objc private func toggleReveal() {
        if revealed { hideSeed(); return }
        guard hasSeed, UIApplication.shared.applicationState == .active,
              !(view.window?.windowScene?.screen.isCaptured ?? UIScreen.main.isCaptured) else { return }
        revealed = true
        onSecretShown?()
        updateVisibility()
        hideTimer?.invalidate()
        let timer = Timer(timeInterval: 60, repeats: false) { [weak self] _ in self?.hideSeed() }
        hideTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    @objc private func hideSeed() {
        revealed = false
        hideTimer?.invalidate(); hideTimer = nil
        updateVisibility()
    }

    private func updateVisibility() {
        descriptionLabel.sora.text = hasSeed ? (revealed ? rawSeed : nil) : WalletUX.text(
            "No matching raw seed is available on this iPhone. Use JSON export to back up a verified signing key.")
        descriptionLabel.isHidden = hasSeed && !revealed
        pathLabel.text = revealed ? WalletUX.text("Also save this derivation path:") + "\n" + backupPath : nil
        pathLabel.isHidden = !revealed || backupPath.isEmpty
        copyPathButton.isHidden = !revealed || !WalletSecretCopy.allowsCopying(derivationPath: backupPath)
        exportJSONButton.isHidden = hasSeed
        exportJSONButton.sora.title = WalletUX.text("Export JSON")
        revealButton.isHidden = !hasSeed
        revealButton.setTitle(revealed ? R.string.localizable.commonHide(preferredLanguages: .currentLocale) : R.string.localizable.commonShow(preferredLanguages: .currentLocale), for: .normal)
    }

    private func configure() {
        navigationItem.backButtonTitle = ""
        navigationItem.largeTitleDisplayMode = .never
        navigationItem.title = R.string.localizable.commonRawSeed(preferredLanguages: languages)
        // A raw seed restores the SORA key only: the wallet's Ethereum account (HASHI bridge) comes from the
        // recovery phrase, and nothing else brings it back.
        titleLabel.sora.text = R.string.localizable.mnemonicText(preferredLanguages: languages)
            + "\n\n" + HashiBridgeL10n.exportLeavesEthereumOut

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollView)
        scrollView.addSubview(containerView)

        pathLabel.numberOfLines = 0
        pathLabel.textColor = .label
        pathLabel.font = .preferredFont(forTextStyle: .body)
        pathLabel.adjustsFontForContentSizeCategory = true
        copyPathButton.tintColor = Lit.lacquerText
        pathLabel.isHidden = true
        copyPathButton.setTitle(WalletUX.text("Copy derivation path"), for: .normal)
        copyPathButton.addTarget(self, action: #selector(copyPath), for: .touchUpInside)
        copyPathButton.isHidden = true
        stackView.removeArrangedSubviews()
        containerView.addSubview(stackView)
        stackView.addArrangedSubviews([
            titleLabel,
            revealButton,
            descriptionLabel,
            exportJSONButton,
            pathLabel,
            copyPathButton
        ])
        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            containerView.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            containerView.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -16)
        ])
        // 16 from each side on a phone; a readable column in the middle of a wider window.
        WalletDisplay.pinReadable(containerView, inScroll: scrollView, margin: 16)
        stackView.do {
            $0.horizontalAnchors == containerView.horizontalAnchors + 24
            $0.verticalAnchors == containerView.verticalAnchors + 24
        }
    }

    @objc private func copyPath() {
        guard revealed, WalletSecretCopy.allowsCopying(derivationPath: backupPath) else { return }
        UIPasteboard.general.setItems([["public.utf8-plain-text": backupPath]],
            options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(45)])
    }

    @objc
    private func exportJSONTapped() {
        guard !hasSeed else { return }
        presenter.exportJSON()
    }
}

extension AccountExportRawSeedViewController: Localizable {
    private var languages: [String]? {
        localizationManager?.preferredLocalizations
    }

    func applyLocalization() {
        if isViewLoaded { updateVisibility() }
    }
}

extension AccountExportRawSeedViewController: AccountExportRawSeedViewProtocol {}

extension AccountExportRawSeedViewController: WalletSecretRevealing {}

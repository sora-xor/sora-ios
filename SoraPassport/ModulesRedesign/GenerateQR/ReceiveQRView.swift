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
import SSFUtils
import UIKit

struct ReceiveQRViewModel {
    let name: String
    let address: String
    let qrImage: UIImage?
    var shareHandler: (() -> Void)?
    var scanQRHandler: (() -> Void)?
    var accountTapHandler: (() -> Void)?
    var avatar: UIImage?
    var notice: String?
    var amount: SendAssetViewModel?
    var isGenerating = false
    var retryHandler: (() -> Void)?
    var showFullAddress: (() -> Void)?
}

/// The QR always has a square, opaque white quiet zone, including in short windows.
final class ReceiveQRView: SoramitsuView {
    private let generator = PolkadotIconGenerator()
    private let stack = UIStackView()
    private let identity = UIStackView()
    private let actions = UIStackView()
    private let showFull = UIButton(type: .system)
    private let codeCard = SoramitsuView()
    private let code = UIImageView()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let placeholder = UIStackView()
    private let unavailable = UIImageView(image: UIImage(systemName: "exclamationmark.circle",
        withConfiguration: UIImage.SymbolConfiguration(pointSize: 32, weight: .medium)))
    private let status = SoramitsuLabel()
    private let retry = UIButton(type: .system)
    private let account = SoramitsuControl()
    private let avatar = UIImageView()
    private let name = SoramitsuLabel()
    private let address = UILabel()
    private lazy var addressWidth = address.widthAnchor.constraint(lessThanOrEqualToConstant: 240)
    private let heading = UIStackView()
    private let copyRow = UIStackView()
    private let copyTitle = SoramitsuLabel()
    private let copyIcon = UIImageView(image: UIImage(systemName: "doc.on.doc"))
    private let notice = SoramitsuLabel()
    private let amount = SendAssetView()
    let shareButton = SoramitsuButton()
    private let scanButton = SoramitsuButton(type: .bleached(.primary))
    private lazy var scanWidth = scanButton.widthAnchor.constraint(equalTo: scanButton.heightAnchor)
    private var resetCopy: DispatchWorkItem?
    private lazy var square = codeCard.heightAnchor.constraint(equalTo: codeCard.widthAnchor)
    private lazy var sizing = WalletCodeSide(card: codeCard, square: square)

    var viewModel: ReceiveQRViewModel? {
        didSet {
            guard let model = viewModel else {
                resetCopy?.cancel()
                resetCopy = nil
                spinner.stopAnimating()
                code.image = nil
                stack.isHidden = true
                return
            }
            stack.isHidden = false
            let canCopy = model.accountTapHandler != nil && !model.address.isEmpty
            if oldValue?.address != model.address || !canCopy {
                resetCopy?.cancel()
                resetCopy = nil
                showCopied(false)
            }
            // Accounts without a nickname may use the address as their display name.
            let trimmed = model.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let nickname = trimmed == model.address ? "" : trimmed
            name.sora.text = nickname
            heading.isHidden = nickname.isEmpty
            copyRow.isHidden = !canCopy
            showFull.isHidden = model.showFullAddress == nil
            codeCard.isHidden = !showFull.isHidden
            identity.layoutMargins.top = codeCard.isHidden ? 18 : 0
            updateAddress()
            account.accessibilityLabel = [nickname, address.text ?? model.address].filter { !$0.isEmpty }.joined(separator: ", ")
            account.accessibilityHint = canCopy ? WalletUX.text("Copy address") : nil
            account.accessibilityTraits = canCopy ? .button : .staticText
            avatar.image = model.avatar ?? (try? generator.generateFromAddress(model.address)
                .imageWithFillColor(.white, size: CGSize(width: 40, height: 40), contentScale: UIScreen.main.scale))
            avatar.isHidden = avatar.image == nil || nickname.isEmpty
            let newImage = model.qrImage != nil && code.image !== model.qrImage
            code.image = model.qrImage
            let loading = model.isGenerating && model.qrImage == nil
            let canRetry = !loading && model.qrImage == nil && model.retryHandler != nil
            if loading { spinner.startAnimating() } else { spinner.stopAnimating() }
            placeholder.isHidden = model.qrImage != nil
            unavailable.isHidden = loading
            status.sora.text = loading ? WalletUX.text("Creating QR code…") : WalletUX.text("QR unavailable")
            if newImage { LitMotion.rise(code, by: 6) }
            notice.sora.text = model.notice
            notice.isHidden = model.notice?.isEmpty ?? true
            identity.layoutMargins.bottom = notice.isHidden && canCopy ? 4 : 16
            amount.isHidden = model.amount == nil
            amount.setupView(with: model.amount)
            // Keep Scan in the same place through generation, failure and retry.
            retry.isHidden = !canRetry
            let showShare = !canRetry && (loading || model.shareHandler != nil)
            shareButton.sora.isEnabled = !loading && model.shareHandler != nil
            updateActionTitles()
            if !showShare {
                shareButton.removeFromSuperview()
            } else if shareButton.superview == nil {
                actions.insertArrangedSubview(shareButton, at: 0)
            }
            if model.scanQRHandler == nil {
                scanButton.removeFromSuperview()
            } else if scanButton.superview == nil {
                actions.addArrangedSubview(scanButton)
            }
            actions.isHidden = !showShare && !canRetry && model.scanQRHandler == nil
            let compact = model.scanQRHandler != nil && (showShare || canRetry)
            scanWidth.isActive = compact
            scanButton.sora.title = compact ? nil : R.string.localizable.commomScanQr(preferredLanguages: .currentLocale)
        }
    }

    override init(frame: CGRect = .zero) {
        super.init(frame: frame)
        sora.backgroundColor = .custom(uiColor: .clear)
        sora.clipsToBounds = false
        stack.isHidden = true
        stack.axis = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        identity.axis = .vertical
        identity.backgroundColor = .white
        identity.layer.cornerCurve = .continuous
        identity.layer.cornerRadius = Lit.sheetRadius
        // The screen already positions the card inside its safe area.
        // Letting the stack adjust its own margins can keep changing the
        // card's height while UIKit lays out the navigation bar.
        identity.insetsLayoutMarginsFromSafeArea = false
        identity.isLayoutMarginsRelativeArrangement = true
        identity.layoutMargins = UIEdgeInsets(top: 0, left: 0, bottom: 4, right: 0)
        showFull.setTitle(WalletUX.text("Show full address"), for: .normal)
        showFull.tintColor = Lit.lacquerText
        showFull.accessibilityIdentifier = "receive.address.full"
        showFull.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).prioritized(.defaultHigh).isActive = true
        showFull.addAction(UIAction { [weak self] _ in self?.viewModel?.showFullAddress?() }, for: .touchUpInside)
        [amount, codeCard, account, showFull, notice].forEach(identity.addArrangedSubview)
        actions.spacing = 10
        actions.distribution = .fill
        [identity, actions].forEach(stack.addArrangedSubview)
        let bottom = stack.bottomAnchor.constraint(equalTo: bottomAnchor)
        bottom.priority = UILayoutPriority(999)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor), bottom,
            stack.leadingAnchor.constraint(equalTo: leadingAnchor), stack.trailingAnchor.constraint(equalTo: trailingAnchor)
        ])

        codeCard.sora.backgroundColor = .custom(uiColor: .white)
        codeCard.sora.material = .solid
        codeCard.sora.cornerRadius = .max
        code.translatesAutoresizingMaskIntoConstraints = false
        code.contentMode = .scaleAspectFit
        code.layer.magnificationFilter = .nearest
        code.layer.minificationFilter = .nearest
        code.isAccessibilityElement = false
        code.accessibilityIdentifier = "receive.code"
        codeCard.addSubview(code)
        spinner.hidesWhenStopped = true
        spinner.isAccessibilityElement = false
        spinner.accessibilityIdentifier = "receive.generating"
        spinner.color = Lit.inkSecondary
        unavailable.tintColor = Lit.inkSecondary
        unavailable.isAccessibilityElement = false
        placeholder.axis = .vertical
        placeholder.alignment = .center
        placeholder.spacing = 12
        placeholder.translatesAutoresizingMaskIntoConstraints = false
        [spinner, unavailable, status].forEach(placeholder.addArrangedSubview)
        codeCard.addSubview(placeholder)
        square.priority = UILayoutPriority(999)
        let insetHeight = code.heightAnchor.constraint(equalTo: codeCard.heightAnchor, constant: -48)
        insetHeight.priority = UILayoutPriority(998)
        NSLayoutConstraint.activate([
            square,
            placeholder.leadingAnchor.constraint(equalTo: codeCard.leadingAnchor, constant: 16),
            placeholder.trailingAnchor.constraint(equalTo: codeCard.trailingAnchor, constant: -16),
            placeholder.centerYAnchor.constraint(equalTo: codeCard.centerYAnchor),
            code.centerXAnchor.constraint(equalTo: codeCard.centerXAnchor),
            code.centerYAnchor.constraint(equalTo: codeCard.centerYAnchor),
            insetHeight,
            code.widthAnchor.constraint(equalTo: code.heightAnchor)
        ])

        setupAccount()
        for label in [status, notice] {
            label.sora.font = FontType.textS
            label.sora.textColor = .fgSecondary
            label.sora.numberOfLines = 0
            label.sora.alignment = .center
        }
        notice.accessibilityIdentifier = "receive.notice"
        notice.sora.contentInsets = SoramitsuInsets(top: 4, left: 16, bottom: 0, right: 16)
        status.sora.dynamicTextStyle = .body
        status.sora.dynamicTextMaximumPointSize = 22
        notice.sora.dynamicTextStyle = .footnote
        notice.sora.dynamicTextMaximumPointSize = 22
        retry.isHidden = true
        retry.accessibilityIdentifier = "receive.retry"
        retry.tintColor = .white
        retry.backgroundColor = Lit.lacquerRed
        retry.layer.cornerCurve = .continuous
        retry.layer.cornerRadius = Lit.controlRadius
        retry.titleLabel?.numberOfLines = 0
        retry.titleLabel?.textAlignment = .center
        retry.setTitle(WalletUX.text("Retry QR code"), for: .normal)
        retry.heightAnchor.constraint(greaterThanOrEqualToConstant: LayoutCanvas.primaryButtonHeight)
            .prioritized(UILayoutPriority(999)).isActive = true
        retry.addAction(UIAction { [weak self] _ in
            guard let self, !retry.isHidden else { return }
            viewModel?.retryHandler?()
        }, for: .touchUpInside)
        actions.addArrangedSubview(retry)
        shareButton.accessibilityIdentifier = "receive.share"
        scanButton.accessibilityIdentifier = "receive.scan"
        configure(shareButton, title: R.string.localizable.commonShare(preferredLanguages: .currentLocale),
                  primary: true)
        shareButton.sora.addHandler(for: .touchUpInside) { [weak self] in self?.viewModel?.shareHandler?() }
        configure(scanButton, title: R.string.localizable.commomScanQr(preferredLanguages: .currentLocale),
                  symbol: "qrcode.viewfinder", primary: false)
        scanButton.sora.addHandler(for: .touchUpInside) { [weak self] in self?.viewModel?.scanQRHandler?() }
    }

    private func setupAccount() {
        account.sora.backgroundColor = .custom(uiColor: .clear)
        account.isAccessibilityElement = true
        account.accessibilityIdentifier = "receive.account"
        account.sora.addHandler(for: .touchUpInside) { [weak self] in
            guard let self, !copyRow.isHidden else { return }
            viewModel?.accountTapHandler?()
        }

        name.sora.textColor = .fgPrimary
        name.sora.font = FontType.textBoldM
        name.sora.dynamicTextStyle = .headline
        name.sora.dynamicTextMaximumPointSize = 24
        name.sora.numberOfLines = 0
        name.sora.alignment = .center
        address.accessibilityIdentifier = "receive.address"
        address.numberOfLines = 0
        address.lineBreakMode = .byCharWrapping
        address.textAlignment = .center
        address.semanticContentAttribute = .forceLeftToRight
        copyIcon.tintColor = Lit.lacquerText
        copyIcon.contentMode = .scaleAspectFit
        copyTitle.sora.textColor = .custom(uiColor: Lit.lacquerText)
        copyTitle.sora.font = FontType.textBoldS
        copyTitle.sora.dynamicTextStyle = .subheadline
        copyTitle.sora.dynamicTextMaximumPointSize = 21
        copyTitle.sora.alignment = .center
        copyTitle.sora.numberOfLines = 0
        copyTitle.accessibilityIdentifier = "receive.copy-title"
        copyRow.alignment = .center
        copyRow.spacing = 6
        copyRow.addArrangedSubview(copyIcon)
        copyRow.addArrangedSubview(copyTitle)
        avatar.contentMode = .scaleAspectFit

        heading.addArrangedSubview(avatar)
        heading.addArrangedSubview(name)
        heading.spacing = 8
        heading.alignment = .center
        let column = UIStackView(arrangedSubviews: [heading, address, copyRow])
        column.axis = .vertical
        column.setCustomSpacing(6, after: heading)
        column.alignment = .center
        column.isUserInteractionEnabled = false
        column.translatesAutoresizingMaskIntoConstraints = false
        account.addSubview(column)
        let avatarWidth = avatar.widthAnchor.constraint(equalToConstant: 24)
        let copyWidth = copyIcon.widthAnchor.constraint(equalToConstant: 18)
        [avatarWidth, copyWidth].forEach { $0.priority = UILayoutPriority(999) }
        NSLayoutConstraint.activate([
            column.leadingAnchor.constraint(equalTo: account.leadingAnchor, constant: 16),
            column.trailingAnchor.constraint(equalTo: account.trailingAnchor, constant: -16),
            column.topAnchor.constraint(equalTo: account.topAnchor),
            column.bottomAnchor.constraint(equalTo: account.bottomAnchor),
            addressWidth,
            avatarWidth, avatar.heightAnchor.constraint(equalTo: avatar.widthAnchor),
            copyWidth, copyIcon.heightAnchor.constraint(equalTo: copyIcon.widthAnchor),
            copyRow.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).prioritized(.defaultHigh),
            account.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
        ])
    }

    // The compact ML-DSA preview is display-only. Copy and Share use the
    // original address held by the view model.
    private func updateAddress() {
        guard let model = viewModel else { return }
        let value = model.showFullAddress != nil ? NexusAddressPresentation.summary(model.address) : model.address
        let font = UIFontMetrics(forTextStyle: .body).scaledFont(
            for: .monospacedSystemFont(ofSize: 14, weight: .regular),
            maximumPointSize: 22, compatibleWith: traitCollection)
        let styled = NSMutableAttributedString(string: value, attributes: [
            .font: font, .foregroundColor: Lit.inkSecondary
        ])
        if value.count > 12 {
            let bold = UIFont.monospacedSystemFont(ofSize: font.pointSize, weight: .bold)
            for range in [value.startIndex..<value.index(value.startIndex, offsetBy: 4),
                          value.index(value.endIndex, offsetBy: -4)..<value.endIndex] {
                styled.addAttributes([.font: bold, .foregroundColor: Lit.lacquerText],
                                     range: NSRange(range, in: value))
            }
        }
        address.font = font
        address.attributedText = styled
        balanceAddress(width: bounds.width)
    }

    private func balanceAddress(width: CGFloat) {
        guard let value = address.text, !value.isEmpty, let font = address.font, width > 32 else { return }
        let advance = ("0000000000" as NSString).size(withAttributes: [.font: font]).width / 10
        // Cap line length even on a tablet. A long address should never end
        // with a handful of characters stranded on a line of their own.
        let capacity = max(1, min(32, Int((width - 32) / advance)))
        let lines = (value.count + capacity - 1) / capacity
        let columns = (value.count + lines - 1) / lines
        let limit = ceil(CGFloat(columns) * advance)
        if addressWidth.constant != limit { addressWidth.constant = limit }
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory {
            updateAddress()
            updateActionTitles()
        }
    }

    private func updateActionTitles() {
        let base = FontType.buttonM
        let font = UIFontMetrics(forTextStyle: .body).scaledFont(for: base.font, maximumPointSize: 22,
                                                                 compatibleWith: traitCollection)
        retry.titleLabel?.font = font
        // The foreground of an attributed title overrides the button's disabled tint.
        shareButton.sora.attributedText = SoramitsuTextItem(
            text: R.string.localizable.commonShare(preferredLanguages: .currentLocale),
            fontData: base.scaled(by: font.pointSize / base.font.pointSize),
            textColor: shareButton.isEnabled ? .fgInverted : .fgSecondary, alignment: .center)
    }

    private func configure(_ button: SoramitsuButton, title: String, symbol: String? = nil, primary: Bool) {
        let color: SoramitsuColor = primary ? .fgInverted : .accentPrimary
        button.sora.tintColor = color
        if let symbol { button.sora.leftImage = UIImage(systemName: symbol) }
        button.sora.title = title
        button.sora.material = .glass
        button.sora.imageSize = 24
        button.sora.horizontalOffset = 8
        button.sora.cornerRadius = .large
        button.sora.backgroundColor = primary ? .accentPrimary : .custom(uiColor: .white)
        button.accessibilityLabel = title
        let height = button.heightAnchor.constraint(greaterThanOrEqualToConstant: primary ? 56 : 48)
        height.priority = UILayoutPriority(999)
        height.isActive = true
    }

    private func showCopied(_ copied: Bool) {
        copyTitle.sora.text = WalletUX.text(copied ? "Copied" : "Copy address")
        copyIcon.image = UIImage(systemName: copied ? "checkmark.circle.fill" : "doc.on.doc")
    }

    func addressCopied(_ value: String, resetAfter delay: TimeInterval = 1.5) {
        guard viewModel?.address == value, !copyRow.isHidden else { return }
        resetCopy?.cancel()
        showCopied(true)
        LitMotion.rise(copyIcon, by: 4)
        UIAccessibility.post(notification: .announcement, argument: R.string.localizable.commonCopied(preferredLanguages: .currentLocale))
        let reset = DispatchWorkItem { [weak self] in
            self?.showCopied(false)
            self?.resetCopy = nil
        }
        resetCopy = reset
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: reset)
    }

    func sizeCode(width: CGFloat) {
        balanceAddress(width: width)
        let spacing: CGFloat = width < 310 ? 8 : 12
        if stack.spacing != spacing { stack.spacing = spacing }
        sizing.update(columnWidth: codeCard.isHidden ? 0 : width, canvas: WalletDisplay.canvas(for: self))
    }

    override func layoutSubviews() {
        sizeCode(width: bounds.width)
        super.layoutSubviews()
    }
}

// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

import SoraUIKit
import UIKit

/// What the Send form waits for. Its one button says it, and does the next thing about it.
enum SendStep: Equatable {
    /// The network is still being asked what may be sent.
    case checking
    /// The network could not be asked; the form says why.
    case blocked
    case needsRecipient
    case needsAmount
    case notEnough(String)
    case balanceUnavailable
    case ready
    /// The exact fee is being read for the review.
    case reviewing

    var title: String {
        switch self {
        case .checking:
            return WalletUX.text("Checking…")
        case .blocked:
            return R.string.localizable.commonRetry(preferredLanguages: .currentLocale)
        case .needsRecipient:
            return R.string.localizable.selectRecipient(preferredLanguages: .currentLocale)
        case .needsAmount:
            return R.string.localizable.commonEnterAmount(preferredLanguages: .currentLocale)
        case let .notEnough(symbol):
            return WalletUX.format("Not enough %@", symbol)
        case .balanceUnavailable:
            return WalletUX.balanceUnavailableText
        case .ready, .reviewing:
            return R.string.localizable.review(preferredLanguages: .currentLocale)
        }
    }

    var isBusy: Bool { self == .checking || self == .reviewing }

    /// The step is something the person can do here and now.
    var isActionable: Bool {
        switch self {
        case .ready, .needsRecipient, .needsAmount, .blocked: return true
        case .checking, .notEnough, .balanceUnavailable, .reviewing: return false
        }
    }
}

/// The Send form's one button: cut red glass once the send can be reviewed, a soft pad that says what is
/// missing until then.
final class SendStepButton: UIView {
    let button: SoramitsuButton = {
        let button = SoramitsuButton()
        button.sora.horizontalOffset = LayoutCanvas.pageMargin
        button.sora.cornerRadius = .circle
        return button
    }()

    let spinner: UIActivityIndicatorView = {
        let spinner = UIActivityIndicatorView(style: .medium)
        spinner.hidesWhenStopped = true
        spinner.isUserInteractionEnabled = false
        spinner.translatesAutoresizingMaskIntoConstraints = false
        return spinner
    }()

    private(set) var step: SendStep = .needsRecipient
    var onTap: ((SendStep) -> Void)?

    override init(frame: CGRect = .zero) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        addSubview(button)
        addSubview(spinner)
        NSLayoutConstraint.activate([
            button.leadingAnchor.constraint(equalTo: leadingAnchor),
            button.trailingAnchor.constraint(equalTo: trailingAnchor),
            button.topAnchor.constraint(equalTo: topAnchor),
            button.bottomAnchor.constraint(equalTo: bottomAnchor),
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: LayoutCanvas.primaryButtonHeight),
            spinner.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20),
            spinner.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
        button.accessibilityIdentifier = "send.step"
        button.sora.addHandler(for: .touchUpInside) { [weak self] in
            guard let self else { return }
            onTap?(step)
        }
        render()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(_ step: SendStep) {
        guard step != self.step else { return }
        self.step = step
        if window != nil, LitMotion.allowed {
            UIView.transition(with: self, duration: 0.2, options: [.transitionCrossDissolve, .allowUserInteraction,
                                                                  .beginFromCurrentState], animations: render)
        } else {
            render()
        }
    }

    private func render() {
        let isReview = step == .ready || step == .reviewing
        button.sora.isEnabled = true
        // Until everything is there the button is a pad in ink; the red glass is what sends money on.
        button.sora.backgroundColor = isReview ? .additionalPolkaswap : .bgSurface
        button.sora.glows = isReview
        let color: SoramitsuColor
        switch step {
        case .ready, .reviewing: color = .bgSurface
        case .notEnough: color = .statusError
        case .needsRecipient, .needsAmount, .blocked: color = .accentPrimary
        case .checking, .balanceUnavailable: color = .fgSecondary
        }
        button.sora.attributedText = SoramitsuTextItem(text: step.title, fontData: FontType.buttonM,
                                                       textColor: color, alignment: .center)
        button.isUserInteractionEnabled = step.isActionable
        button.accessibilityTraits = step.isActionable ? .button : [.button, .notEnabled]
        button.accessibilityLabel = step.title
        spinner.color = isReview ? .white : Lit.inkTertiary
        if step.isBusy { spinner.startAnimating() } else { spinner.stopAnimating() }
    }
}

/// "Network fee  0.0007 XOR", once it is known.
final class SendFeeRow: UIView {
    private let titleLabel: SoramitsuLabel = {
        let label = SoramitsuLabel()
        label.sora.font = FontType.textS
        label.sora.textColor = .fgSecondary
        label.sora.dynamicTextStyle = .footnote
        label.sora.dynamicTextMaximumPointSize = 22
        label.sora.text = R.string.localizable.networkFee(preferredLanguages: .currentLocale)
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        return label
    }()

    let valueLabel: SoramitsuLabel = {
        let label = SoramitsuLabel()
        label.sora.font = FontType.textS
        label.sora.textColor = .fgPrimary
        label.sora.alignment = .right
        label.sora.dynamicTextStyle = .footnote
        label.sora.dynamicTextMaximumPointSize = 22
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.7
        return label
    }()

    override init(frame: CGRect = .zero) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        let row = UIStackView(arrangedSubviews: [titleLabel, valueLabel])
        row.spacing = 12
        row.alignment = .firstBaseline
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        let bottom = row.bottomAnchor.constraint(equalTo: bottomAnchor)
        bottom.priority = UILayoutPriority(999)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            row.topAnchor.constraint(equalTo: topAnchor),
            bottom
        ])
        isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(_ fee: String?) {
        valueLabel.sora.text = fee ?? ""
        isHidden = fee?.isEmpty ?? true
    }
}

/// One network the form can send on, as its pill shows it.
struct SendNetworkOption: Equatable {
    let network: NetworkId
    let title: String
    let tag: String?
}

/// The networks the wallet can send on, side by side at the top of the form. Shown only when there is a
/// real choice.
final class SendNetworkPills: UIView {
    var onSelect: ((NetworkId) -> Void)?
    private(set) var options: [SendNetworkOption] = []
    private(set) var selected: NetworkId?
    private(set) var pills: [SendNetworkPill] = []

    private let well = LitWellLayer()
    private let row: UIStackView = {
        let row = UIStackView()
        row.distribution = .fillEqually
        row.spacing = 4
        row.translatesAutoresizingMaskIntoConstraints = false
        return row
    }()

    override init(frame: CGRect = .zero) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        layer.insertSublayer(well, at: 0)
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            row.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4)
        ])
        isHidden = true
        accessibilityIdentifier = "send.networks"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        well.cornerRadiusValue = min(24, bounds.height / 2)
        well.frame = bounds
        CATransaction.commit()
    }

    func show(_ options: [SendNetworkOption], selected: NetworkId) {
        self.options = options
        self.selected = selected
        pills.forEach { $0.removeFromSuperview() }
        pills = options.map { option in
            let pill = SendNetworkPill(option)
            pill.isSelected = option.network == selected
            pill.addAction(UIAction { [weak self] _ in
                guard let self, option.network != self.selected else { return }
                onSelect?(option.network)
            }, for: .touchUpInside)
            row.addArrangedSubview(pill)
            return pill
        }
        isHidden = options.count < 2
    }

    var isLocked = false {
        didSet {
            isUserInteractionEnabled = !isLocked
            pills.filter { !$0.isSelected }.forEach { $0.alpha = isLocked ? 0.5 : 1 }
        }
    }
}

final class SendNetworkPill: UIControl {
    let option: SendNetworkOption
    private let plate = LitPlateLayer()
    private let titleLabel: SoramitsuLabel = {
        let label = SoramitsuLabel()
        label.sora.font = FontType.textBoldS
        label.sora.dynamicTextStyle = .footnote
        label.sora.dynamicTextMaximumPointSize = 22
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.7
        return label
    }()
    private let tagLabel: SoramitsuLabel = {
        let label = SoramitsuLabel()
        label.sora.font = FontType.textBoldXS
        label.sora.textColor = .statusWarning
        label.sora.dynamicTextStyle = .footnote
        label.sora.dynamicTextMaximumPointSize = 18
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.7
        return label
    }()

    init(_ option: SendNetworkOption) {
        self.option = option
        super.init(frame: .zero)
        plate.material = .pad
        plate.elevation = 4
        layer.insertSublayer(plate, at: 0)
        titleLabel.sora.text = option.title
        tagLabel.sora.text = option.tag ?? ""
        tagLabel.isHidden = option.tag == nil
        let row = UIStackView(arrangedSubviews: [titleLabel, tagLabel])
        row.spacing = 6
        row.alignment = .firstBaseline
        row.isUserInteractionEnabled = false
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.centerXAnchor.constraint(equalTo: centerXAnchor),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
            row.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 8),
            row.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: 6),
            heightAnchor.constraint(greaterThanOrEqualToConstant: 40)
        ])
        isAccessibilityElement = true
        accessibilityLabel = [option.title, option.tag].compactMap { $0 }.joined(separator: ", ")
        accessibilityIdentifier = "send.network.\(option.network.rawValue)"
        apply()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override var isSelected: Bool { didSet { apply() } }

    override var isHighlighted: Bool {
        didSet { if isHighlighted != oldValue { LitMotion.press(self, pressed: isHighlighted, scale: 0.97) } }
    }

    private func apply() {
        plate.isHidden = !isSelected
        titleLabel.sora.textColor = isSelected ? .fgPrimary : .fgSecondary
        accessibilityTraits = isSelected ? [.button, .selected] : .button
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        plate.cornerRadiusValue = min(20, bounds.height / 2)
        plate.frame = bounds
        CATransaction.commit()
    }
}

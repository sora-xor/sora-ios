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
    case invalidPrecision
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
        case .ready, .reviewing, .invalidPrecision:
            return R.string.localizable.review(preferredLanguages: .currentLocale)
        }
    }

    var isBusy: Bool { self == .checking || self == .reviewing }

    /// The step is something the person can do here and now.
    var isActionable: Bool {
        switch self {
        case .ready, .needsRecipient, .needsAmount, .blocked: return true
        case .checking, .notEnough, .invalidPrecision, .balanceUnavailable, .reviewing: return false
        }
    }
}

/// The next action stays in reach while the keyboard is open.
final class SendStepButton: UIView {
    let button: SoramitsuButton = {
        let button = SoramitsuButton()
        button.sora.horizontalOffset = LayoutCanvas.pageMargin
        button.sora.material = .glass
        button.sora.cornerRadius = .large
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
        let active = step.isActionable || isReview
        button.sora.backgroundColor = active ? .accentPrimary : .bgSurfaceVariant
        let color: SoramitsuColor
        switch step {
        case .ready, .reviewing, .needsRecipient, .needsAmount, .blocked: color = .fgInverted
        case .notEnough: color = .statusError
        case .checking, .balanceUnavailable, .invalidPrecision: color = .fgSecondary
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

/// Keep the original fee or quote next to Review if it would fall below
/// the viewport. Measure from the preceding row so moving it cannot change
/// the decision on the next layout pass.
final class ReviewSummaryLayout {
    private var pending = false

    func update(_ summary: UIView, after preceding: UIView, in form: UIStackView,
                scroll: UIScrollView, bar: UIStackView, onMove: @escaping () -> Void) {
        guard !pending, !summary.isHidden, summary.superview != nil else { return }
        pending = true
        // The controller finishes its layout before the nested scroll view has
        // its new insets and before a refreshed quote has its final height.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            defer { self.pending = false }
            guard let root = bar.superview, summary.superview != nil, !summary.isHidden else { return }
            root.layoutIfNeeded()
            if self.place(summary, after: preceding, in: form, scroll: scroll, bar: bar) {
                root.setNeedsLayout()
                root.layoutIfNeeded()
                onMove()
            }
        }
    }

    private func place(_ summary: UIView, after preceding: UIView, in form: UIStackView,
                       scroll: UIScrollView, bar: UIStackView) -> Bool {
        guard let index = form.arrangedSubviews.firstIndex(of: preceding),
              scroll.bounds.width > 0 else { return false }
        let pinned = summary.superview === bar
        let height = summary.bounds.height
        guard height > 0 else { return false }
        let inset = scroll.adjustedContentInset
        let room = scroll.bounds.height - inset.top - inset.bottom + (pinned ? height + bar.spacing : 0)
        let last = form.arrangedSubviews[...index].last { !$0.isHidden }
        let bottom = (last?.frame.maxY ?? 0) + form.spacing + height
        // Keep enough of the form available to edit the active amount.
        let shouldPin = bottom + 8 > room && room - height - bar.spacing >= 140
        guard shouldPin != pinned else { return false }
        summary.removeFromSuperview()
        if shouldPin {
            bar.insertArrangedSubview(summary, at: 0)
        } else {
            form.insertArrangedSubview(summary, at: index + 1)
            // On iOS 26, inserting after a hidden warning can leave the old spacing
            // constraints in place. Rebuild the arrangement so the quote gets its own row.
            if preceding.isHidden { form.rearranging {} }
        }
        return true
    }
}

/// "Network fee  0.0007 XOR", once it is known.
final class SendFeeRow: UIView {
    private let row = UIStackView()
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
        label.sora.numberOfLines = 0
        label.sora.lineBreakMode = .byCharWrapping
        return label
    }()

    override init(frame: CGRect = .zero) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        accessibilityIdentifier = "send.network-fee"
        row.addArrangedSubview(titleLabel)
        row.addArrangedSubview(valueLabel)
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

    func prepare(forWidth width: CGFloat) {
        guard !isHidden, width > 32 else { return }
        let unrestricted = CGSize(width: 10_000, height: 10_000)
        let amount = ceil(valueLabel.sizeThatFits(unrestricted).width)
        let available = width - 32
        let stacked = ceil(titleLabel.sizeThatFits(unrestricted).width) + 12 + amount > available
        let lines = amount > available ? 0 : 1
        if valueLabel.numberOfLines != lines { valueLabel.sora.numberOfLines = lines }
        guard (row.axis == .vertical) != stacked else { return }
        row.rearranging {
            // Baseline alignment only applies to the horizontal arrangement.
            row.alignment = .fill
            row.spacing = stacked ? 0 : 12
            row.axis = stacked ? .vertical : .horizontal
            if !stacked { row.alignment = .firstBaseline }
        }
        valueLabel.sora.alignment = stacked ? .left : .right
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
        backgroundColor = Lit.page
        layer.cornerRadius = Lit.controlRadius + 3
        layer.cornerCurve = .continuous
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

    func show(_ options: [SendNetworkOption], selected: NetworkId) {
        self.options = options
        self.selected = selected
        pills.forEach { $0.removeFromSuperview() }
        pills = options.map { option in
            let pill = SendNetworkPill(option)
            pill.isSelected = option.network == selected
            pill.addAction(UIAction { [weak self, weak pill] _ in
                guard let self, let pill, !self.isLocked, !self.isHidden,
                      self.pills.contains(where: { $0 === pill }), option.network != self.selected else { return }
                onSelect?(option.network)
            }, for: .touchUpInside)
            row.addArrangedSubview(pill)
            return pill
        }
        isHidden = options.count < 2
        applyLock()
    }

    var isLocked = false {
        didSet { applyLock() }
    }

    private func applyLock() {
        isUserInteractionEnabled = !isLocked
        for pill in pills {
            pill.isEnabled = !isLocked
            pill.alpha = isLocked && !pill.isSelected ? 0.5 : 1
        }
    }
}

final class SendNetworkPill: UIControl {
    let option: SendNetworkOption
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
        layer.cornerRadius = Lit.controlRadius
        layer.cornerCurve = .continuous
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
            heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
        ])
        isAccessibilityElement = true
        accessibilityLabel = [option.title, option.tag].compactMap { $0 }.joined(separator: ", ")
        accessibilityIdentifier = "send.network.\(option.network.rawValue)"
        apply()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override var isSelected: Bool { didSet { apply() } }
    override var isEnabled: Bool { didSet { apply() } }

    override var isHighlighted: Bool {
        didSet { if isHighlighted != oldValue { LitMotion.press(self, pressed: isHighlighted, scale: 0.97) } }
    }

    private func apply() {
        backgroundColor = isSelected ? .white : .clear
        titleLabel.sora.textColor = isSelected ? .fgPrimary : .fgSecondary
        accessibilityTraits = isSelected ? [.button, .selected] : .button
        if !isEnabled { accessibilityTraits.insert(.notEnabled) }
    }
}

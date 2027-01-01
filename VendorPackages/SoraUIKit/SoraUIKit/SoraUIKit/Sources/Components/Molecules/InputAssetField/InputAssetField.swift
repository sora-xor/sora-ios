import UIKit

/// A token and an amount of it, in a card. From the top: what the amount is for ("You pay") beside the
/// balance held, with a button for all of it; the token on a pad that opens the token picker beside the
/// amount being typed; and the amount's value under it. Both cards of a pair are built the same way, so
/// they are the same size and line up. At the accessibility text sizes each row stacks, so nothing is cut.
public final class InputAssetField: UIControl, Molecule {
    
    private struct Constants {
        static let assetImageSize: CGFloat = 28
        static let padHeight: CGFloat = 44
        static let side: CGFloat = 16
    }

    public let sora: InputAssetFieldConfiguration<InputAssetField>

    let containerView: SoramitsuView = {
        let view = SoramitsuView()
        view.sora.cornerRadius = .max
        view.sora.material = .glass
        view.layer.cornerCurve = .continuous
        view.sora.borderWidth = 1
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()
    
    /// What the amount is for: "You pay", "You receive". Hidden while it has no text.
    public let titleLabel: SoramitsuLabel = {
        let label = SoramitsuLabel()
        label.sora.textColor = .fgSecondary
        label.sora.font = FontType.textBoldS
        label.sora.dynamicTextStyle = .footnote
        label.sora.dynamicTextMaximumPointSize = 24
        label.sora.isHidden = true
        // Not required: stacked over the balance at the largest sizes, the title is as wide as the card.
        label.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        return label
    }()

    let assetImageView: SoramitsuImageView = {
        let view = SoramitsuImageView()
        view.translatesAutoresizingMaskIntoConstraints = false
        view.sora.tintColor = .fgSecondary
        view.isUserInteractionEnabled = false
        return view
    }()

    /// The token's symbol and a chevron, drawn on the pad. The pad takes the taps.
    public let choiceButton: SoramitsuButton = {
        let button = SoramitsuButton()
        button.sora.backgroundColor = .custom(uiColor: .clear)
        button.sora.horizontalOffset = 0
        button.sora.imageSize = 16
        button.sora.tintColor = .fgSecondary
        button.isUserInteractionEnabled = false
        button.isAccessibilityElement = false
        button.titleLabel.sora.dynamicTextStyle = .title3
        button.titleLabel.sora.dynamicTextMaximumPointSize = 30
        button.translatesAutoresizingMaskIntoConstraints = false
        return button
    }()
    
    /// The icon, symbol and chevron share one tap target.
    public let tokenPad = InputAssetTokenPad()

    /// The balance held, after its label: "Balance 0.468 ($0.51)".
    public let fullFiatAmountLabel: SoramitsuLabel = {
        let label = SoramitsuLabel()
        label.sora.textColor = .fgSecondary
        label.sora.font = FontType.textXS
        label.sora.alignment = .right
        label.sora.dynamicTextStyle = .footnote
        label.sora.dynamicTextMaximumPointSize = 22
        label.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        // Let the fiat equivalent wrap below the balance before the digits become too small to read.
        label.sora.numberOfLines = 0
        label.sora.lineBreakMode = .byWordWrapping
        return label
    }()

    /// All of the balance. Shown once tapping it does something.
    public let maxButton: InputAssetMaxButton = {
        let button = InputAssetMaxButton()
        button.isHidden = true
        return button
    }()
    
    public lazy var textField: SoramitsuTextField = {
        let textField = SoramitsuTextField()
        textField.translatesAutoresizingMaskIntoConstraints = false
        textField.sora.textColor = .fgPrimary
        textField.sora.font = FontType.displayL
        textField.sora.placeholderFont = FontType.displayL
        textField.sora.placeholderColor = .custom(uiColor: Lit.inkTertiary)
        textField.adjustsFontSizeToFitWidth = true
        textField.minimumFontSize = 12
        textField.sora.dynamicTextStyle = .title2
        textField.sora.dynamicTextMaximumPointSize = 34
        textField.textAlignment = .left
        textField.setContentHuggingPriority(.defaultLow, for: .horizontal)
        textField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        textField.sora.addHandler(for: .editingDidBegin) { [weak self] in
            self?.sora.state = .focused
        }
        textField.sora.addHandler(for: .editingDidEnd) { [weak self] in
            self?.sora.state = .default
        }
        return textField
    }()

    public let inputedFiatAmountLabel: SoramitsuLabel = {
        let label = SoramitsuLabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.sora.textColor = .fgSecondary
        label.sora.font = FontType.textXS
        label.sora.alignment = .left
        label.sora.dynamicTextStyle = .footnote
        label.sora.dynamicTextMaximumPointSize = 22
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.7
        return label
    }()

    private let column = UIStackView()
    private let headerRow = UIStackView()
    let balanceRow = UIStackView()
    private let mainRow = UIStackView()
    /// Keeps the balance at the far side of the header when the title is short or missing.
    private let headerSpacer = UIView()
    private var isStacked: Bool?

    init(style: SoramitsuStyle) {
        sora = InputAssetFieldConfiguration(style: style, state: .default)
        super.init(frame: .zero)
        sora.owner = self
        setup()
    }

    @available(*, unavailable)
    required init?(coder aDecoder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @available(*, unavailable)
    public override init(frame: CGRect) { fatalError("init(coder:) has not been implemented") }

    public override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory {
            applyTextSize()
        }
    }

    public override func didMoveToWindow() {
        super.didMoveToWindow()
        applyTextSize()
    }

    /// "Max" is a small pill at the card's edge: a touch within a finger's reach of it is its own, though
    /// that reaches past the header row it stands in.
    public override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if !maxButton.isHidden, maxButton.isEnabled, isUserInteractionEnabled, !isHidden, alpha > 0.01,
           self.point(inside: point, with: event),
           maxButton.point(inside: convert(point, to: maxButton), with: event) {
            return maxButton
        }
        return super.hitTest(point, with: event)
    }

    /// The header keeps its line while there is a title or a balance to show in it.
    func updateHeader() {
        let hasBalance = !(fullFiatAmountLabel.text ?? "").isEmpty
        fullFiatAmountLabel.isHidden = !hasBalance
        balanceRow.isHidden = !hasBalance && maxButton.isHidden
        headerRow.isHidden = titleLabel.isHidden && balanceRow.isHidden
    }
}

private extension InputAssetField {
    func setup() {
        translatesAutoresizingMaskIntoConstraints = false
        // The card is a group: its title, balance, token and amount are each read on their own.
        isAccessibilityElement = false
        // The glass card casts its shadow outside the field.
        sora.clipsToBounds = false
        
        sora.addHandler(for: .touchUpInside) { [weak self] in
            self?.textField.becomeFirstResponder()
        }

        addSubview(containerView)

        // The token pad: icon, symbol, chevron.
        tokenPad.translatesAutoresizingMaskIntoConstraints = false
        tokenPad.addSubview(assetImageView)
        tokenPad.addSubview(choiceButton)
        tokenPad.setContentHuggingPriority(.required, for: .horizontal)
        tokenPad.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        choiceButton.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        // 48 points, and more when the symbol's text needs it: the button's own inset (999) outranks this, and
        // this outranks the height a large button would otherwise ask for (990).
        let padHeight = tokenPad.heightAnchor.constraint(equalToConstant: Constants.padHeight)
        padHeight.priority = UILayoutPriority(995)
        // The symbol ends before the pad does, or where the pad is as wide as its row, stays at its start.
        let padEnd = choiceButton.trailingAnchor.constraint(equalTo: tokenPad.trailingAnchor, constant: -10)
        padEnd.priority = UILayoutPriority(760)
        NSLayoutConstraint.activate([
            padHeight,
            assetImageView.leadingAnchor.constraint(equalTo: tokenPad.leadingAnchor, constant: 8),
            assetImageView.centerYAnchor.constraint(equalTo: tokenPad.centerYAnchor),
            assetImageView.heightAnchor.constraint(equalToConstant: Constants.assetImageSize),
            assetImageView.widthAnchor.constraint(equalToConstant: Constants.assetImageSize),
            choiceButton.leadingAnchor.constraint(equalTo: assetImageView.trailingAnchor, constant: 8),
            choiceButton.topAnchor.constraint(equalTo: tokenPad.topAnchor),
            choiceButton.bottomAnchor.constraint(equalTo: tokenPad.bottomAnchor),
            choiceButton.trailingAnchor.constraint(lessThanOrEqualTo: tokenPad.trailingAnchor, constant: -10),
            padEnd
        ])

        // The amount keeps room to be typed and read whatever stands beside it: a long token name gets
        // smaller, then is cut, before the amount is squeezed to a lone digit.
        let amountRoom = textField.widthAnchor.constraint(greaterThanOrEqualToConstant: LayoutCanvas.minimumFieldWidth)
        amountRoom.priority = UILayoutPriority(995)
        amountRoom.isActive = true

        headerSpacer.setContentHuggingPriority(UILayoutPriority(1), for: .horizontal)
        headerSpacer.setContentCompressionResistancePriority(UILayoutPriority(1), for: .horizontal)

        balanceRow.alignment = .center
        balanceRow.spacing = 6
        balanceRow.addArrangedSubview(fullFiatAmountLabel)
        balanceRow.addArrangedSubview(maxButton)

        headerRow.spacing = 8
        headerRow.addArrangedSubview(titleLabel)
        headerRow.addArrangedSubview(headerSpacer)
        headerRow.addArrangedSubview(balanceRow)

        mainRow.spacing = 8
        mainRow.addArrangedSubview(textField)
        mainRow.addArrangedSubview(tokenPad)

        column.axis = .vertical
        column.alignment = .fill
        column.spacing = 2
        column.translatesAutoresizingMaskIntoConstraints = false
        column.addArrangedSubview(headerRow)
        column.addArrangedSubview(mainRow)
        column.addArrangedSubview(inputedFiatAmountLabel)
        column.setCustomSpacing(6, after: headerRow)
        containerView.addSubview(column)

        // The header and the value keep their line when they have nothing to say, so a card without a
        // price is as tall as the one beside it.
        let headerLine = headerRow.heightAnchor.constraint(greaterThanOrEqualToConstant: 24)
        // Below required: a header hidden in its stack is made zero high.
        headerLine.priority = UILayoutPriority(999)
        let valueLine = inputedFiatAmountLabel.heightAnchor.constraint(greaterThanOrEqualToConstant: 14)
        valueLine.priority = UILayoutPriority(999)

        NSLayoutConstraint.activate([
            containerView.topAnchor.constraint(equalTo: topAnchor),
            containerView.leadingAnchor.constraint(equalTo: leadingAnchor),
            containerView.centerXAnchor.constraint(equalTo: centerXAnchor),
            containerView.centerYAnchor.constraint(equalTo: centerYAnchor),
            
            column.topAnchor.constraint(equalTo: containerView.topAnchor, constant: 12),
            column.leadingAnchor.constraint(equalTo: containerView.leadingAnchor, constant: Constants.side),
            column.trailingAnchor.constraint(equalTo: containerView.trailingAnchor, constant: -Constants.side),
            column.bottomAnchor.constraint(equalTo: containerView.bottomAnchor, constant: -12),
            headerLine,
            valueLine
        ])
        updateHeader()
        applyTextSize()
    }

    /// Side by side at the ordinary text sizes; one under the other at the accessibility sizes, where a
    /// symbol, an amount and a balance each need the card's whole width.
    func applyTextSize() {
        let stacked = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        guard stacked != isStacked else { return }
        isStacked = stacked
        headerRow.axis = stacked ? .vertical : .horizontal
        headerRow.alignment = stacked ? .fill : .center
        headerSpacer.isHidden = stacked
        balanceRow.axis = stacked ? .vertical : .horizontal
        balanceRow.alignment = stacked ? .leading : .center
        mainRow.axis = stacked ? .vertical : .horizontal
        mainRow.alignment = stacked ? .fill : .center
        fullFiatAmountLabel.sora.alignment = stacked ? .left : .right
        inputedFiatAmountLabel.sora.numberOfLines = stacked ? 0 : 1
        titleLabel.sora.numberOfLines = stacked ? 0 : 1
        setNeedsLayout()
    }
}

/// The token selector: a soft pad raised from the glass, or bare on it when the token is fixed.
public final class InputAssetTokenPad: UIControl {
    private let plate = LitPlateLayer()

    /// Whether it stands out as something to press.
    public var isRaised = true { didSet { plate.isHidden = !isRaised } }

    public override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        plate.material = .pad
        plate.elevation = 6
        layer.insertSublayer(plate, at: 0)
        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // A pill, until large text makes it taller than a line.
        plate.cornerRadiusValue = min(bounds.height, 48) / 2
        plate.frame = bounds
        CATransaction.commit()
    }

    public override var isHighlighted: Bool {
        didSet {
            guard isHighlighted != oldValue else { return }
            plate.isPressedIn = isHighlighted
            LitMotion.press(self, pressed: isHighlighted)
        }
    }
}

/// "Max" in a small pill: red ink on a light ground, with a finger's room around it.
public final class InputAssetMaxButton: UIControl {
    public let label: UILabel = {
        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.textColor = Lit.lacquerText
        label.textAlignment = .center
        label.adjustsFontForContentSizeCategory = false
        return label
    }()

    public var title: String? {
        didSet {
            label.text = title
            accessibilityLabel = title
            invalidateIntrinsicContentSize()
        }
    }

    public override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = Lit.lacquerText.withAlphaComponent(0.07)
        addSubview(label)
        // Below required where a hidden Max, which its stack makes zero high, would otherwise disagree.
        let top = label.topAnchor.constraint(equalTo: topAnchor, constant: 4)
        let bottom = label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4)
        let height = heightAnchor.constraint(greaterThanOrEqualToConstant: 24)
        [top, bottom, height].forEach { $0.priority = UILayoutPriority(999) }
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            top, bottom, height
        ])
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        isAccessibilityElement = true
        accessibilityTraits = .button
        applyFont()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func applyFont() {
        let base = UIFont.systemFont(ofSize: 12, weight: .semibold)
        label.font = UIFontMetrics(forTextStyle: .footnote).scaledFont(for: base, maximumPointSize: 22,
                                                                       compatibleWith: traitCollection)
    }

    public override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory {
            applyFont()
        }
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = bounds.height / 2
    }

    /// The pill is small; what a finger may land on is at least 44 points each way.
    public override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        let dx = min(0, (bounds.width - 44) / 2)
        let dy = min(0, (bounds.height - 44) / 2)
        return bounds.insetBy(dx: dx, dy: dy).contains(point)
    }

    public override var isHighlighted: Bool {
        didSet { alpha = isHighlighted ? 0.55 : 1 }
    }
}


public extension InputAssetField {

    convenience init() {
        let sora = SoramitsuUI.shared
        self.init(style: sora.style)
    }
}

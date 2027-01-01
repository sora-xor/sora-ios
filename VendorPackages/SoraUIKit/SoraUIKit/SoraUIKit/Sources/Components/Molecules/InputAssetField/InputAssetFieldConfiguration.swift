import UIKit

public final class InputAssetFieldConfiguration<Type: InputAssetField>: SoramitsuControlConfiguration<Type> {
    public var state: InputFieldState = .default {
        didSet {
            updateView()
        }
    }

    public var assetImage: UIImage? {
        didSet {
            owner?.assetImageView.image = assetImage
        }
    }
    
    public var assetSymbol: String? {
        didSet {
            owner?.choiceButton.sora.attributedText = SoramitsuTextItem(text: assetSymbol ?? "",
                                                                        fontData: FontType.textBoldM,
                                                                        textColor: .fgPrimary,
                                                                        alignment: .left)
            owner?.tokenPad.accessibilityLabel = assetSymbol
            updateAmountAccessibility()
        }
    }
    
    public var assetArrow: UIImage? {
        didSet {
            owner?.choiceButton.sora.rightImage = assetArrow
            owner?.tokenPad.isRaised = assetArrow != nil
        }
    }
    
    /// What the amount is for, above the token: "You pay", "You receive". Nil or empty shows no title.
    public var fieldTitle: String? {
        didSet {
            let title = fieldTitle ?? ""
            owner?.titleLabel.sora.text = title
            owner?.titleLabel.sora.isHidden = title.isEmpty
            owner?.updateHeader()
            updateAmountAccessibility()
        }
    }

    /// The word before the balance: "Balance". Nil shows the balance text alone.
    public var balanceTitle: String? {
        didSet { updateBalanceText() }
    }

    /// The balance held, as text ("0.468 ($0.51)"). The card writes its `balanceTitle` before it.
    public var fullFiatText: String? {
        didSet { updateBalanceText() }
    }

    /// The title of the button for all of the balance ("Max"), and what an assistive technology says it does.
    public var maxTitle: String? {
        didSet {
            owner?.maxButton.title = maxTitle
            updateMaxButton()
        }
    }

    public var maxAccessibilityHint: String? {
        didSet { owner?.maxButton.accessibilityHint = maxAccessibilityHint }
    }

    /// What an assistive technology says tapping the token does ("Select token").
    public var assetChoiceAccessibilityHint: String? {
        didSet { owner?.tokenPad.accessibilityHint = assetChoiceAccessibilityHint }
    }

    public var text: String? {
        didSet {
            owner?.textField.sora.attributedText = SoramitsuTextItem(text: text ?? "",
                                                                     fontData: FontType.displayL,
                                                                     textColor: .fgPrimary,
                                                                     alignment: .left)
        }
    }
    
    public var inputedFiatAmountText: String? {
        didSet {
            owner?.inputedFiatAmountLabel.sora.text = inputedFiatAmountText
        }
    }
    
    /// Using all of the balance. Setting it shows the "Max" button beside the balance; the balance itself
    /// can be tapped too.
    public var balanceTapHandler: (() -> Void)? {
        didSet {
            guard let owner else { return }
            let on = balanceTapHandler != nil
            owner.fullFiatAmountLabel.isUserInteractionEnabled = on
            if on, !isMaxWired {
                isMaxWired = true
                owner.maxButton.addTarget(self, action: #selector(balanceTapped), for: .touchUpInside)
                owner.fullFiatAmountLabel.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(balanceTapped)))
            }
            updateMaxButton()
        }
    }

    /// The button is there once it has a word on it, and can be pressed once it does something. A card with
    /// a title for Max and nothing for it to do (the side received) keeps its room, unseen, so that two cards
    /// of a pair stay the same height at every text size.
    private func updateMaxButton() {
        guard let button = owner?.maxButton else { return }
        let isUsable = balanceTapHandler != nil
        button.isHidden = (maxTitle ?? "").isEmpty
        button.alpha = isUsable ? 1 : 0
        button.isEnabled = isUsable
        button.isAccessibilityElement = isUsable
        owner?.updateHeader()
    }

    public var assetChoiceHandler: (() -> Void)? {
        didSet {
            guard let owner, !isChoiceWired else { return }
            isChoiceWired = true
            owner.tokenPad.addTarget(self, action: #selector(choice), for: .touchUpInside)
        }
    }

    private var isMaxWired = false
    private var isChoiceWired = false

    init(style: SoramitsuStyle, state: InputFieldState) {
        self.state = state
        super.init(style: style)
    }

    public override func styleDidChange(options: UpdateOptions) {
        super.styleDidChange(options: options)

        if options.contains(.palette) {
            updateView()
        }
    }
    
    @objc private func balanceTapped() {
        guard let button = owner?.maxButton else { return }
        UIView.animate(withDuration: 0.12, animations: { button.transform = CGAffineTransform(scaleX: 1.08, y: 1.08) }) { _ in
            UIView.animate(withDuration: 0.25, delay: 0, usingSpringWithDamping: 0.6, initialSpringVelocity: 0) {
                button.transform = .identity
            }
        }
        balanceTapHandler?()
    }

    @objc private func choice() {
        assetChoiceHandler?()
    }

    private func updateBalanceText() {
        let balance = fullFiatText ?? ""
        let title = balanceTitle ?? ""
        owner?.fullFiatAmountLabel.sora.text = balance.isEmpty || title.isEmpty ? balance : title + " " + balance
        owner?.updateHeader()
    }

    /// The amount field is read with what it is for and its token: "You pay, CERES".
    private func updateAmountAccessibility() {
        let parts = [fieldTitle, assetSymbol].compactMap { $0 }.filter { !$0.isEmpty }
        owner?.textField.accessibilityLabel = parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    func updateView() {
        let outline: UIColor
        switch state {
        // The caret and the keyboard say most of it; a hard line round soft glass says it too loudly.
        case .focused: outline = UIAccessibility.isDarkerSystemColorsEnabled ? Lit.outline : Lit.ink.withAlphaComponent(0.22)
        case .fail, .success: outline = style.palette.color(state.borderColor)
        case .default, .disabled: outline = .clear
        }
        owner?.containerView.layer.borderColor = outline.cgColor
    }
}

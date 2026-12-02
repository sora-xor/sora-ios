// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

import SoraUIKit
import SSFUtils
import UIKit

/// Who the money goes to, in one card of the Send form. Empty, it is a field with Paste and Scan and,
/// under it, the user's other accounts and recent recipients. With a recipient it folds to their
/// picture and address; tapping that, or its clear button, opens the field again.
final class SendRecipientCard: SoramitsuView {
    /// The text of the field changed.
    var onText: ((String) -> Void)?
    var onScan: (() -> Void)?
    /// The chosen recipient was taken back.
    var onClear: (() -> Void)?
    /// The card's height changes; the form animates it.
    var onLayoutChange: ((_ changes: @escaping () -> Void) -> Void)?

    private(set) var address = ""

    private let titleLabel: SoramitsuLabel = {
        let label = SoramitsuLabel()
        label.sora.font = FontType.textBoldS
        label.sora.textColor = .fgSecondary
        label.sora.dynamicTextStyle = .footnote
        label.sora.dynamicTextMaximumPointSize = 24
        label.sora.text = R.string.localizable.recipientAddress(preferredLanguages: .currentLocale)
        return label
    }()

    let textField: SoramitsuTextField = {
        let field = SoramitsuTextField()
        field.translatesAutoresizingMaskIntoConstraints = false
        field.sora.font = FontType.textM
        field.sora.textColor = .fgPrimary
        field.sora.placeholderColor = .fgSecondary
        field.sora.placeholder = R.string.localizable.selectAccountAddress1(preferredLanguages: .currentLocale)
        field.sora.lineBreakMode = .byTruncatingMiddle
        field.autocorrectionType = .no
        field.autocapitalizationType = .none
        field.spellCheckingType = .no
        // Addresses are ASCII: a Japanese input method turned typed letters into kana.
        field.keyboardType = .asciiCapable
        field.returnKeyType = .done
        field.clearButtonMode = .never
        field.semanticContentAttribute = .forceLeftToRight
        field.accessibilityIdentifier = "send.recipient.field"
        field.accessibilityLabel = R.string.localizable.recipientAddress(preferredLanguages: .currentLocale)
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }()

    /// The system's own Paste button: it pastes without the "would like to paste" question.
    private(set) lazy var pasteButton: UIPasteControl = {
        let configuration = UIPasteControl.Configuration()
        configuration.displayMode = .iconOnly
        configuration.cornerStyle = .capsule
        // The pad under it is the button's body, as under Scan.
        configuration.baseBackgroundColor = Lit.padLit
        configuration.baseForegroundColor = Lit.lacquerText
        let control = UIPasteControl(configuration: configuration)
        control.target = self
        control.translatesAutoresizingMaskIntoConstraints = false
        control.accessibilityIdentifier = "send.recipient.paste"
        return control
    }()

    /// Scan while the field is empty, clear once it has text.
    private(set) lazy var fieldAction: SendRoundButton = {
        let button = SendRoundButton()
        button.accessibilityIdentifier = "send.recipient.scan"
        button.addTarget(self, action: #selector(fieldActionTapped), for: .touchUpInside)
        return button
    }()

    private(set) lazy var pastePad: SendPadView = {
        let pad = SendPadView()
        pad.addSubview(pasteButton)
        NSLayoutConstraint.activate([
            pad.widthAnchor.constraint(equalToConstant: 48),
            pad.heightAnchor.constraint(equalToConstant: 48),
            pasteButton.leadingAnchor.constraint(equalTo: pad.leadingAnchor, constant: 3),
            pasteButton.trailingAnchor.constraint(equalTo: pad.trailingAnchor, constant: -3),
            pasteButton.topAnchor.constraint(equalTo: pad.topAnchor, constant: 3),
            pasteButton.bottomAnchor.constraint(equalTo: pad.bottomAnchor, constant: -3)
        ])
        return pad
    }()

    private let fieldRow = UIStackView()
    private let well = SendWellView()
    private let column = UIStackView()
    private let rowsStack = UIStackView()
    private(set) lazy var chosenView: SendRecipientRowView = {
        let view = SendRecipientRowView(trailing: .clear)
        view.accessibilityIdentifier = "send.recipient.chosen"
        view.addTarget(self, action: #selector(chosenTapped), for: .touchUpInside)
        return view
    }()

    private(set) var rows: [SendRecipientRow] = []
    private(set) var errorText: String?

    override init(frame: CGRect = .zero) {
        super.init(frame: frame)
        pasteConfiguration = UIPasteConfiguration(forAccepting: NSString.self)
        setUp()
        updateFieldAction()
    }

    private func setUp() {
        translatesAutoresizingMaskIntoConstraints = false
        sora.backgroundColor = .bgSurface
        sora.cornerRadius = .max
        sora.shadow = .small
        clipsToBounds = false

        well.translatesAutoresizingMaskIntoConstraints = false
        well.addSubview(textField)
        NSLayoutConstraint.activate([
            well.heightAnchor.constraint(greaterThanOrEqualToConstant: 48),
            textField.leadingAnchor.constraint(equalTo: well.leadingAnchor, constant: 14),
            textField.trailingAnchor.constraint(equalTo: well.trailingAnchor, constant: -10),
            textField.topAnchor.constraint(equalTo: well.topAnchor),
            textField.bottomAnchor.constraint(equalTo: well.bottomAnchor)
        ])
        well.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(wellTapped)))

        fieldRow.axis = .horizontal
        fieldRow.alignment = .center
        fieldRow.spacing = 8
        fieldRow.addArrangedSubview(well)
        fieldRow.addArrangedSubview(pastePad)
        fieldRow.addArrangedSubview(fieldAction)

        rowsStack.axis = .vertical
        rowsStack.spacing = 2
        rowsStack.isHidden = true
        chosenView.isHidden = true

        column.axis = .vertical
        column.spacing = 10
        column.translatesAutoresizingMaskIntoConstraints = false
        column.addArrangedSubview(titleLabel)
        column.addArrangedSubview(fieldRow)
        column.addArrangedSubview(chosenView)
        column.addArrangedSubview(rowsStack)
        addSubview(column)
        let bottom = column.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -16)
        // A card folding while its rows leave is for a moment shorter than they are.
        bottom.priority = UILayoutPriority(999)
        NSLayoutConstraint.activate([
            column.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            column.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            column.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            bottom
        ])

        textField.addTarget(self, action: #selector(textChanged), for: .editingChanged)
        textField.addTarget(self, action: #selector(doneTapped), for: .editingDidEndOnExit)
    }

    // MARK: Field

    func focus() {
        if address.isEmpty { textField.becomeFirstResponder() }
    }

    func setText(_ text: String) {
        textField.text = text
        textChanged()
    }

    @objc private func wellTapped() { textField.becomeFirstResponder() }
    @objc private func doneTapped() { textField.resignFirstResponder() }

    @objc private func textChanged() {
        errorText = nil
        updateFieldAction()
        onText?(textField.text ?? "")
    }

    @objc private func fieldActionTapped() {
        if textField.text?.isEmpty ?? true {
            textField.resignFirstResponder()
            onScan?()
        } else {
            setText("")
        }
    }

    private func updateFieldAction() {
        let isEmpty = textField.text?.isEmpty ?? true
        fieldAction.image = UIImage(systemName: isEmpty ? "qrcode.viewfinder" : "xmark",
                                    withConfiguration: UIImage.SymbolConfiguration(pointSize: isEmpty ? 20 : 15, weight: .semibold))
        fieldAction.accessibilityLabel = isEmpty
            ? R.string.localizable.commonScanQr(preferredLanguages: .currentLocale) : WalletUX.text("Clear search")
        // Nothing to paste over: with text in the field the room is the text's.
        pastePad.isHidden = !isEmpty
    }

    // MARK: Paste

    override func paste(itemProviders: [NSItemProvider]) {
        guard let provider = itemProviders.first(where: { $0.canLoadObject(ofClass: NSString.self) }) else { return }
        _ = provider.loadObject(ofClass: NSString.self) { [weak self] value, _ in
            guard let text = value as? String else { return }
            DispatchQueue.main.async { self?.pasted(text) }
        }
    }

    /// A copied address often brings a line break or a space with it.
    func pasted(_ text: String) {
        guard address.isEmpty else { return }
        setText(text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    // MARK: Recipient

    /// Folds the card to a recipient, or opens the field when there is none.
    func show(address: String, name: String?, image: UIImage?) {
        let changed = address != self.address
        self.address = address
        let chosen = !address.isEmpty
        if chosen {
            chosenView.set(address: address, name: name, image: image)
            textField.resignFirstResponder()
            textField.text = ""
            errorText = nil
            updateFieldAction()
        }
        let layout = { [self] in
            fieldRow.isHidden = chosen
            chosenView.isHidden = !chosen
            rowsStack.isHidden = chosen || rowsStack.arrangedSubviews.isEmpty
            fieldRow.alpha = chosen ? 0 : 1
            chosenView.alpha = chosen ? 1 : 0
            rowsStack.alpha = chosen ? 0 : 1
        }
        guard changed, window != nil, let onLayoutChange else { return layout() }
        onLayoutChange(layout)
        if chosen {
            LitMotion.rise(chosenView, by: 8)
            UISelectionFeedbackGenerator().selectionChanged()
        }
    }

    @objc private func chosenTapped() {
        onClear?()
    }

    // MARK: Rows

    func show(rows: [SendRecipientRow]) {
        errorText = nil
        self.rows = rows
        rebuildRows()
    }

    /// Why the recipient cannot be used, in red under the field.
    func show(error: String) {
        errorText = error
        rebuildRows()
        UIAccessibility.post(notification: .announcement, argument: error)
    }

    private func rebuildRows() {
        var views: [UIView] = []
        if let errorText {
            views.append(SendRecipientNoteView(SendRecipientNote(text: errorText, isError: true)))
        }
        for row in rows {
            switch row {
            case let .choice(choice):
                let view = SendRecipientRowView(trailing: .none)
                view.set(address: choice.address, name: choice.name, image: choice.image)
                view.accessibilityIdentifier = "send.recipient.row"
                view.addAction(UIAction { _ in choice.select() }, for: .touchUpInside)
                views.append(view)
            case let .note(note):
                if errorText == nil || note.action != nil { views.append(SendRecipientNoteView(note)) }
            }
        }
        let layout = { [self] in
            rowsStack.arrangedSubviews.forEach {
                rowsStack.removeArrangedSubview($0)
                $0.removeFromSuperview()
            }
            views.forEach(rowsStack.addArrangedSubview)
            rowsStack.isHidden = views.isEmpty || !address.isEmpty
        }
        guard window != nil, let onLayoutChange else { return layout() }
        onLayoutChange(layout)
    }
}

/// A round soft pad with a glyph: Scan, clear.
final class SendRoundButton: UIControl {
    private let plate = LitPlateLayer()
    private let imageView = UIImageView()

    var image: UIImage? {
        didSet { imageView.image = image }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        plate.material = .pad
        plate.elevation = 5
        layer.insertSublayer(plate, at: 0)
        imageView.tintColor = Lit.lacquerText
        imageView.contentMode = .center
        imageView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(imageView)
        isAccessibilityElement = true
        accessibilityTraits = .button
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 48),
            heightAnchor.constraint(equalToConstant: 48),
            imageView.centerXAnchor.constraint(equalTo: centerXAnchor),
            imageView.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        plate.cornerRadiusValue = bounds.height / 2
        plate.frame = bounds
        CATransaction.commit()
    }

    override var isHighlighted: Bool {
        didSet {
            guard isHighlighted != oldValue else { return }
            plate.isPressedIn = isHighlighted
            LitMotion.press(self, pressed: isHighlighted, scale: 0.94)
        }
    }
}

/// A round soft pad under something that takes the taps itself.
final class SendPadView: UIView {
    private let plate = LitPlateLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        plate.material = .pad
        plate.elevation = 5
        layer.insertSublayer(plate, at: 0)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        plate.cornerRadiusValue = bounds.height / 2
        plate.frame = bounds
        CATransaction.commit()
    }
}

/// The let-in bed an address is typed in.
final class SendWellView: UIView {
    private let well = LitWellLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.insertSublayer(well, at: 0)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        well.cornerRadiusValue = bounds.height / 2
        well.frame = bounds
        CATransaction.commit()
    }
}

/// A recipient: their picture, their name when it is one of the user's own accounts, and the address.
final class SendRecipientRowView: UIControl {
    enum Trailing { case none, clear }

    private static let generator = PolkadotIconGenerator()

    let avatarView: UIImageView = {
        let view = UIImageView()
        view.translatesAutoresizingMaskIntoConstraints = false
        view.contentMode = .scaleAspectFill
        view.tintColor = Lit.inkTertiary
        view.layer.cornerRadius = 18
        view.clipsToBounds = true
        return view
    }()

    let titleLabel: SoramitsuLabel = {
        let label = SoramitsuLabel()
        label.sora.font = FontType.textBoldM
        label.sora.textColor = .fgPrimary
        label.sora.dynamicTextStyle = .body
        label.sora.dynamicTextMaximumPointSize = 28
        label.lineBreakMode = .byTruncatingMiddle
        return label
    }()

    let subtitleLabel: SoramitsuLabel = {
        let label = SoramitsuLabel()
        label.sora.font = FontType.textXS
        label.sora.textColor = .fgSecondary
        label.sora.dynamicTextStyle = .footnote
        label.sora.dynamicTextMaximumPointSize = 22
        label.lineBreakMode = .byTruncatingMiddle
        label.semanticContentAttribute = .forceLeftToRight
        return label
    }()

    private let clearView: UIImageView = {
        let view = UIImageView(image: UIImage(systemName: "xmark.circle.fill"))
        view.tintColor = Lit.inkTertiary
        view.contentMode = .center
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()

    init(trailing: Trailing) {
        super.init(frame: .zero)
        let texts = UIStackView(arrangedSubviews: [titleLabel, subtitleLabel])
        texts.axis = .vertical
        texts.spacing = 1
        texts.isUserInteractionEnabled = false
        let row = UIStackView(arrangedSubviews: [avatarView, texts])
        row.alignment = .center
        row.spacing = 12
        row.isUserInteractionEnabled = false
        row.translatesAutoresizingMaskIntoConstraints = false
        if trailing == .clear {
            row.addArrangedSubview(clearView)
            clearView.widthAnchor.constraint(equalToConstant: 28).isActive = true
            accessibilityHint = WalletUX.text("Clear search")
        }
        addSubview(row)
        let height = heightAnchor.constraint(greaterThanOrEqualToConstant: 52)
        height.priority = UILayoutPriority(998)
        let bottom = row.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -4)
        bottom.priority = UILayoutPriority(998)
        NSLayoutConstraint.activate([
            avatarView.widthAnchor.constraint(equalToConstant: 36),
            avatarView.heightAnchor.constraint(equalToConstant: 36),
            row.leadingAnchor.constraint(equalTo: leadingAnchor),
            row.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
            row.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: 4),
            bottom,
            height
        ])
        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func set(address: String, name: String?, image: UIImage?) {
        let name = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let short = SendAddress.short(address)
        titleLabel.sora.text = name.isEmpty ? short : name
        titleLabel.semanticContentAttribute = name.isEmpty ? .forceLeftToRight : .unspecified
        subtitleLabel.sora.text = short
        subtitleLabel.isHidden = name.isEmpty
        avatarView.image = image ?? Self.identicon(address)
        accessibilityLabel = name.isEmpty ? address : "\(name), \(address)"
    }

    static func identicon(_ address: String, side: CGFloat = 36) -> UIImage? {
        try? generator.generateFromAddress(address)
            .imageWithFillColor(.white, size: CGSize(width: side, height: side), contentScale: UIScreen.main.scale)
    }

    override var isHighlighted: Bool {
        didSet { alpha = isHighlighted ? 0.55 : 1 }
    }
}

/// One line under the field, with what can be done about it beside it.
final class SendRecipientNoteView: UIView {
    private(set) var button: SoramitsuButton?
    let label: SoramitsuLabel = {
        let label = SoramitsuLabel()
        label.sora.font = FontType.textS
        label.sora.numberOfLines = 0
        label.sora.lineBreakMode = .byWordWrapping
        label.sora.dynamicTextStyle = .footnote
        label.sora.dynamicTextMaximumPointSize = 24
        return label
    }()

    init(_ note: SendRecipientNote) {
        super.init(frame: .zero)
        label.sora.text = note.text
        label.sora.textColor = note.isError ? .statusError : .fgSecondary
        let row = UIStackView(arrangedSubviews: [label])
        row.alignment = .center
        row.spacing = 12
        row.translatesAutoresizingMaskIntoConstraints = false
        if let title = note.actionTitle, let action = note.action {
            let button = SoramitsuButton(size: .small, type: .bleached(.primary))
            button.sora.title = title
            button.sora.cornerRadius = .circle
            button.sora.horizontalOffset = 16
            button.setContentHuggingPriority(.required, for: .horizontal)
            button.setContentCompressionResistancePriority(.required, for: .horizontal)
            button.accessibilityIdentifier = "send.recipient.note.action"
            button.sora.addHandler(for: .touchUpInside) { action() }
            self.button = button
            row.addArrangedSubview(button)
        }
        addSubview(row)
        let bottom = row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4)
        bottom.priority = UILayoutPriority(999)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor),
            row.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            bottom
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
}

// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

import SoraUIKit
import SSFUtils
import UIKit

/// Who the money goes to, in one card of the Send form. Empty, it is a field with Paste and Scan and,
/// under it, the user's other accounts and recent recipients. With a recipient it folds to their
/// picture and address. The row reveals the full address. Only the clear button removes it.
final class SendRecipientCard: SoramitsuView {
    /// The text of the field changed.
    var onText: ((String) -> Void)?
    var onScan: (@MainActor () -> Void)?
    /// The chosen recipient was taken back.
    var onClear: (() -> Void)?
    var copyAddress: (String) -> Void = { UIPasteboard.general.string = $0 }
    /// The card's height changes; the form animates it.
    var onLayoutChange: ((_ changes: @escaping () -> Void) -> Void)?

    private(set) var address = ""
    private var pendingPaste: UUID?

    private let titleLabel: SoramitsuLabel = {
        let label = SoramitsuLabel()
        label.sora.font = FontType.textBoldS
        label.sora.textColor = .fgSecondary
        label.sora.dynamicTextStyle = .footnote
        label.sora.dynamicTextMaximumPointSize = 24
        label.sora.text = R.string.localizable.commonRecipient(preferredLanguages: .currentLocale)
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
        // White, not clear: iOS 27 draws a clear one as a solid black disc.
        configuration.baseBackgroundColor = .white
        configuration.baseForegroundColor = Lit.lacquerText
        let control = UIPasteControl(configuration: configuration)
        // The icon shares a 44-point target with the adjacent scan button.
        // At accessibility sizes the system glyph otherwise outgrows its frame.
        control.maximumContentSizeCategory = .large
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

    private let fieldRow = UIStackView()
    private let column = UIStackView()
    private let rowsStack = UIStackView()
    private(set) lazy var chosenView: SendRecipientRowView = {
        let view = SendRecipientRowView(trailing: .disclosure)
        view.accessibilityIdentifier = "send.recipient.chosen"
        view.addTarget(self, action: #selector(chosenTapped), for: .touchUpInside)
        return view
    }()

    private(set) lazy var clearRecipientButton: UIButton = {
        let button = UIButton(type: .system)
        button.setPreferredSymbolConfiguration(UIImage.SymbolConfiguration(pointSize: 19), forImageIn: .normal)
        button.setImage(UIImage(systemName: "xmark.circle.fill"), for: .normal)
        button.imageView?.contentMode = .scaleAspectFit
        button.tintColor = Lit.inkTertiary
        button.accessibilityIdentifier = "send.recipient.remove"
        button.accessibilityLabel = WalletUX.text("Clear recipient")
        button.addTarget(self, action: #selector(clearRecipient), for: .touchUpInside)
        button.widthAnchor.constraint(equalToConstant: 44).isActive = true
        return button
    }()

    private(set) lazy var selectedRow = UIStackView(arrangedSubviews: [chosenView, clearRecipientButton])
    private var copyReset: DispatchWorkItem?
    private(set) lazy var copyButton: UIButton = {
        var configuration = UIButton.Configuration.plain()
        configuration.imagePadding = 6
        configuration.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 14)
        configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var styled = attributes
            styled.font = UIFontMetrics(forTextStyle: .body).scaledFont(for: FontType.textM.font, maximumPointSize: 24)
            return styled
        }
        let button = UIButton(configuration: configuration)
        button.tintColor = Lit.lacquerText
        button.accessibilityIdentifier = "send.recipient.copy"
        button.addTarget(self, action: #selector(copyTapped), for: .touchUpInside)
        let minimum = button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
        minimum.priority = .defaultHigh
        minimum.isActive = true
        button.isHidden = true
        return button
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
        sora.material = .glass
        sora.cornerRadius = .max
        layer.cornerCurve = .continuous

        fieldRow.axis = .horizontal
        fieldRow.alignment = .center
        fieldRow.spacing = 0
        fieldRow.addArrangedSubview(textField)
        fieldRow.addArrangedSubview(pasteButton)
        fieldRow.addArrangedSubview(fieldAction)
        let pasteWidth = pasteButton.widthAnchor.constraint(equalToConstant: 44)
        pasteWidth.priority = UILayoutPriority(999)
        NSLayoutConstraint.activate([
            pasteWidth, pasteButton.heightAnchor.constraint(equalToConstant: 44),
            textField.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
        ])

        rowsStack.axis = .vertical
        rowsStack.spacing = 2
        rowsStack.isHidden = true
        // Hide the whole horizontal row. Hiding a child as well would give it
        // zero width while its avatar and the clear button still need room.
        selectedRow.isHidden = true
        setCopyFeedback(false)

        column.axis = .vertical
        column.spacing = 4
        column.translatesAutoresizingMaskIntoConstraints = false
        column.addArrangedSubview(titleLabel)
        column.addArrangedSubview(fieldRow)
        column.addArrangedSubview(selectedRow)
        column.addArrangedSubview(copyButton)
        column.addArrangedSubview(rowsStack)
        addSubview(column)
        let bottom = column.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10)
        // A card folding while its rows leave is for a moment shorter than they are.
        bottom.priority = UILayoutPriority(999)
        NSLayoutConstraint.activate([
            column.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            column.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            column.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            bottom
        ])

        textField.addTarget(self, action: #selector(updateFocus), for: [.editingDidBegin, .editingDidEnd])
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

    @objc private func updateFocus() {
        layer.borderWidth = textField.isFirstResponder ? 1 : 0
        layer.borderColor = Lit.outline.cgColor
    }
    @objc private func doneTapped() { textField.resignFirstResponder() }

    @objc private func textChanged() {
        pendingPaste = nil
        errorText = nil
        updateFieldAction()
        onText?(textField.text ?? "")
    }

    @objc private func fieldActionTapped() {
        pendingPaste = nil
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
        pasteButton.isHidden = !isEmpty
    }

    // MARK: Paste

    override func paste(itemProviders: [NSItemProvider]) {
        let id = UUID()
        pendingPaste = id
        guard let provider = itemProviders.first(where: { $0.canLoadObject(ofClass: NSString.self) }) else { return }
        _ = provider.loadObject(ofClass: NSString.self) { [weak self] value, _ in
            guard let text = value as? String else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, pendingPaste == id else { return }
                pendingPaste = nil
                pasted(text)
            }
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
        if changed {
            pendingPaste = nil
            copyReset?.cancel()
            setCopyFeedback(false)
        }
        self.address = address
        let chosen = !address.isEmpty
        let expanded = chosen && !changed && chosenView.isShowingAddress
        if chosen {
            chosenView.set(address: address, name: name, image: image, showFullAddress: expanded)
            textField.resignFirstResponder()
            textField.text = ""
            errorText = nil
            updateFieldAction()
        } else {
            chosenView.showAddress(false)
        }
        let layout = { [self] in
            fieldRow.isHidden = chosen
            selectedRow.isHidden = !chosen
            copyButton.isHidden = !expanded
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
        guard isUserInteractionEnabled, !address.isEmpty else { return }
        let expand = !chosenView.isShowingAddress
        if expand { window?.endEditing(true) }
        let changes = { [self] in
            chosenView.showAddress(expand)
            copyButton.isHidden = !expand
        }
        if let onLayoutChange { onLayoutChange(changes) } else { changes() }
    }

    @objc private func clearRecipient() {
        guard isUserInteractionEnabled, !address.isEmpty else { return }
        onClear?()
    }

    @objc private func copyTapped() {
        guard isUserInteractionEnabled, !address.isEmpty, chosenView.isShowingAddress else { return }
        copyAddress(address)
        copyReset?.cancel()
        setCopyFeedback(true)
        UIAccessibility.post(notification: .announcement, argument: WalletUX.text("Copied"))
        let reset = DispatchWorkItem { [weak self] in self?.setCopyFeedback(false) }
        copyReset = reset
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: reset)
    }

    private func setCopyFeedback(_ copied: Bool) {
        var configuration = copyButton.configuration
        configuration?.title = WalletUX.text(copied ? "Copied" : "Copy address")
        configuration?.image = UIImage(systemName: copied ? "checkmark" : "doc.on.doc")
        copyButton.configuration = configuration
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
        if !rows.isEmpty && errorText == nil {
            let divider = UIView()
            divider.backgroundColor = Lit.rule
            divider.heightAnchor.constraint(equalToConstant: 1).isActive = true
            views.append(divider)
        }
        // Different recipients can have the same first and last eight characters.
        let addresses = Set(rows.compactMap { $0.choice?.address })
        let byPreview = Dictionary(grouping: addresses, by: SendAddress.short)
        for row in rows {
            switch row {
            case let .choice(choice):
                let view = SendRecipientRowView(trailing: .none)
                let matches = byPreview[SendAddress.short(choice.address)]?.count ?? 0
                view.set(address: choice.address, name: choice.name, image: choice.image, showFullAddress: matches > 1)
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

/// Scan and clear use the same target at the end of the input.
final class SendRoundButton: UIButton {
    var image: UIImage? {
        didSet { setImage(image, for: .normal) }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        tintColor = Lit.lacquerText
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 44),
            heightAnchor.constraint(equalToConstant: 44)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
}

/// A recipient: their picture, their name when it is one of the user's own accounts, and the address.
final class SendRecipientRowView: UIControl {
    enum Trailing { case none, disclosure }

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

    private let disclosure: UIImageView = {
        let view = UIImageView()
        view.tintColor = Lit.inkTertiary
        view.contentMode = .scaleAspectFit
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()

    let fullAddress: UILabel = {
        let label = UILabel()
        label.font = UIFontMetrics(forTextStyle: .footnote)
            .scaledFont(for: .monospacedSystemFont(ofSize: 13, weight: .medium), maximumPointSize: 24)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = WalletUX.foreground
        label.semanticContentAttribute = .forceLeftToRight
        label.textAlignment = .left
        label.numberOfLines = 0
        label.lineBreakMode = .byCharWrapping
        label.isHidden = true
        return label
    }()

    private var hasName = false
    var isShowingAddress: Bool { !fullAddress.isHidden }

    init(trailing: Trailing) {
        super.init(frame: .zero)
        let texts = UIStackView(arrangedSubviews: [titleLabel, subtitleLabel, fullAddress])
        texts.axis = .vertical
        texts.spacing = 1
        texts.isUserInteractionEnabled = false
        let row = UIStackView(arrangedSubviews: [avatarView, texts])
        row.alignment = .center
        row.spacing = trailing == .disclosure ? 8 : 12
        row.isUserInteractionEnabled = false
        row.translatesAutoresizingMaskIntoConstraints = false
        if trailing == .disclosure {
            row.addArrangedSubview(disclosure)
            row.setCustomSpacing(4, after: texts)
            disclosure.widthAnchor.constraint(equalToConstant: 14).isActive = true
        }
        addSubview(row)
        let height = heightAnchor.constraint(greaterThanOrEqualToConstant: 52)
        height.priority = UILayoutPriority(998)
        // Centering gives both edges the same inset. Let the inset collapse
        // when the form hides the selected recipient.
        let bottom = row.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -4)
        bottom.priority = UILayoutPriority(998)
        NSLayoutConstraint.activate([
            avatarView.widthAnchor.constraint(equalToConstant: 36),
            avatarView.heightAnchor.constraint(equalToConstant: 36),
            row.leadingAnchor.constraint(equalTo: leadingAnchor),
            row.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
            bottom,
            height
        ])
        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func set(address: String, name: String?, image: UIImage?, showFullAddress: Bool = false) {
        let name = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let short = SendAddress.short(address)
        hasName = !name.isEmpty
        titleLabel.sora.text = name.isEmpty ? short : name
        titleLabel.semanticContentAttribute = name.isEmpty ? .forceLeftToRight : .unspecified
        subtitleLabel.sora.text = short
        fullAddress.text = address
        showAddress(showFullAddress)
        avatarView.image = image ?? Self.identicon(address) ?? UIImage(systemName: "person.crop.circle")
        accessibilityLabel = name.isEmpty ? address : "\(name), \(address)"
    }

    func showAddress(_ show: Bool) {
        fullAddress.isHidden = !show
        subtitleLabel.isHidden = !hasName || show
        titleLabel.isHidden = !hasName && show
        guard disclosure.superview != nil else { return }
        disclosure.image = UIImage(systemName: show ? "chevron.up" : "chevron.down")
        accessibilityValue = WalletUX.text(show ? "Expanded" : "Collapsed")
        accessibilityHint = WalletUX.text(show ? "Hide full address" : "Show full address")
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
            let button = SoramitsuButton(size: .small, type: .text(.primary))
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

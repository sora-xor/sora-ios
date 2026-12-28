import UIKit

public final class SoramitsuTextField: UITextField, Atom {

	public let sora: SoramitsuTextFieldConfiguration<SoramitsuTextField>

    /// True while a paste is changing the text (the editing-changed handlers run inside it): what was pasted
    /// was written somewhere else, perhaps in another notation, and is read more strictly than what was typed.
    public private(set) var isPasting = false

    public override func paste(_ sender: Any?) {
        isPasting = true
        defer { isPasting = false }
        super.paste(sender)
    }

    public override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if sora.dynamicTextStyle != nil,
           previousTraitCollection?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory {
            sora.updateForContentSizeCategory()
        }
    }

	init(style: SoramitsuStyle) {
		sora = SoramitsuTextFieldConfiguration(style: style)
		super.init(frame: .zero)
        sora.owner = self
	}

	@available(*, unavailable)
	required init?(coder aDecoder: NSCoder) { fatalError("init(coder:) has not been implemented") }
	@available(*, unavailable)
	public override init(frame: CGRect) { fatalError("init(coder:) has not been implemented") }
}

extension SoramitsuTextField: UITextFieldDelegate {
    override public func caretRect(for position: UITextPosition) -> CGRect {
        var rect = super.caretRect(for: position)
        // Twenty points tall on the text's own middle: from its top it stood high beside a large amount.
        rect.origin.y += (rect.height - 20) / 2
        rect.size.height = 20
        return rect
    }
}

public extension SoramitsuTextField {

	convenience init() {
		self.init(style: SoramitsuUI.shared.style)
	}

	convenience init(configurator: (SoramitsuTextFieldConfiguration<SoramitsuTextField>) -> Void) {
		self.init(style: SoramitsuUI.shared.style)
		configurator(sora)
	}
}

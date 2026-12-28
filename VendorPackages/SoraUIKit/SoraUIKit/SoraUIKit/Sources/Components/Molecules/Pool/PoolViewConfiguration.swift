import UIKit

public final class PoolViewConfiguration<Type: PoolView>: SoramitsuControlConfiguration<Type> {

    public var mode: WalletViewMode {
        didSet {
            updateView()
        }
    }

    public var isFavorite: Bool = false {
        didSet {
            owner?.favoriteButton.sora.image = isFavorite ? favoriteButtonImage : unfavoriteButtonImage
        }
    }

    public var firstPoolImage: UIImage? {
        didSet {
            owner?.firstCurrencyImageView.image = firstPoolImage
        }
    }

    public var secondPoolImage: UIImage? {
        didSet {
            owner?.secondCurrencyImageView.image = secondPoolImage
        }
    }

    public var rewardTokenImage: UIImage? {
        didSet {
            owner?.rewardImageView.image = rewardTokenImage
        }
    }

    public var titleText: String = "" {
        didSet {
            owner?.titleLabel.sora.text = titleText
            owner?.refitAmounts()
        }
    }

    public var subtitleText: String = "" {
        didSet {
            owner?.subtitleLabel.sora.text = subtitleText
            owner?.subtitleLabel.sora.isHidden = subtitleText.isEmpty
        }
    }

    public var upAmountText: String = "" {
        didSet {
            owner?.amountUpLabel.sora.text = upAmountText
            owner?.amountUpLabel.sora.isHidden = upAmountText.isEmpty
            owner?.refitAmounts()
        }
    }

    public var downAmountText: String = "" {
        didSet {
            owner?.amountDownLabel.sora.text = downAmountText
            owner?.amountDownLabel.sora.isHidden = downAmountText.isEmpty
        }
    }

    public var favoriteButtonImage: UIImage?
    public var unfavoriteButtonImage: UIImage?
    public var unvisibilityButtonImage: UIImage?

    init(style: SoramitsuStyle, mode: WalletViewMode) {
        self.mode = mode
        super.init(style: style)
        updateView()
    }

    func updateView() {
        owner?.favoriteButton.sora.isHidden = mode == .view
        owner?.amountStackView.isHidden = mode == .edit
        owner?.updateNameColumn(editing: mode == .edit)
        owner?.refitAmounts()

        owner?.favoriteButton.sora.image = isFavorite ? favoriteButtonImage : unfavoriteButtonImage
        owner?.stackView.layoutMargins = mode.insets
        owner?.stackView.isUserInteractionEnabled = mode == .edit
        owner?.isUserInteractionEnabled = mode == .edit
    }

    public override func styleDidChange(options: UpdateOptions) {
        super.styleDidChange(options: options)

        if options.contains(.palette) {
            retrigger(self, \.titleText)
            retrigger(self, \.subtitleText)
            retrigger(self, \.upAmountText)
            // Only a value line written as plain text is written again. One set as attributed text (a
            // holding's dollar value and change) redraws itself in the new colours, and a row that has
            // none yet (no price read) must not be emptied and hidden: its value would stay hidden when
            // the price arrives.
            if owner?.amountDownLabel.sora.attributedText == nil, !downAmountText.isEmpty {
                retrigger(self, \.downAmountText)
            }
        }
    }
}

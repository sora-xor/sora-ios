import Foundation
import UIKit

public final class PoolView: UIControl, Molecule {
    
    public let sora: PoolViewConfiguration<PoolView>
    public var isRightToLeft: Bool = false {
        didSet {
            setupSemantics()
        }
    }
    
    // MARK: - UI
    
    let stackView: UIStackView = {
        let stackView = UIStackView()
        stackView.translatesAutoresizingMaskIntoConstraints = false
        stackView.axis = .horizontal
        stackView.spacing = 0
        // Centred, so the icons keep their size when an edited row grows past 40 points.
        stackView.alignment = .center
        stackView.isUserInteractionEnabled = false
        return stackView
    }()
    
    public let favoriteButton: ImageButton = {
        let view = ImageButton(size: CGSize(width: 40, height: 40))
        view.isHidden = true
        return view
    }()
    
    let currenciesView: SoramitsuView = {
        let view = SoramitsuView()
        view.heightAnchor.constraint(equalToConstant: 40).isActive = true
        view.widthAnchor.constraint(equalToConstant: 64).isActive = true
        view.sora.isUserInteractionEnabled = false
        return view
    }()
    
    public let firstCurrencyImageView: SoramitsuImageView = {
        let view = SoramitsuImageView()
        view.translatesAutoresizingMaskIntoConstraints = false
        view.heightAnchor.constraint(equalToConstant: 40).isActive = true
        view.widthAnchor.constraint(equalToConstant: 40).isActive = true
        view.isUserInteractionEnabled = false
        view.sora.loadingPlaceholder.type = .shimmer
        view.sora.loadingPlaceholder.shimmerview.sora.cornerRadius = .circle
        return view
    }()
    
    public let secondCurrencyImageView: SoramitsuImageView = {
        let view = SoramitsuImageView()
        view.translatesAutoresizingMaskIntoConstraints = false
        view.heightAnchor.constraint(equalToConstant: 40).isActive = true
        view.widthAnchor.constraint(equalToConstant: 40).isActive = true
        view.isUserInteractionEnabled = false
        view.sora.loadingPlaceholder.type = .shimmer
        view.sora.loadingPlaceholder.shimmerview.sora.cornerRadius = .circle
        return view
    }()
    
    let rewardViewContainter: SoramitsuView = {
        let view = SoramitsuView()
        view.translatesAutoresizingMaskIntoConstraints = false
        view.sora.backgroundColor = .bgPage
        view.sora.cornerRadius = .circle
        view.sora.isUserInteractionEnabled = false
        view.heightAnchor.constraint(equalToConstant: 22).isActive = true
        view.widthAnchor.constraint(equalToConstant: 22).isActive = true
        return view
    }()
    
    public let rewardImageView: SoramitsuImageView = {
        let view = SoramitsuImageView()
        view.translatesAutoresizingMaskIntoConstraints = false
        view.heightAnchor.constraint(equalToConstant: 18).isActive = true
        view.widthAnchor.constraint(equalToConstant: 18).isActive = true
        view.sora.cornerRadius = .circle
        view.sora.borderColor = .bgPage
        view.sora.isUserInteractionEnabled = false
        view.sora.backgroundColor = .additionalPolkaswap
        view.sora.loadingPlaceholder.type = .shimmer
        view.sora.loadingPlaceholder.shimmerview.sora.cornerRadius = .circle
        return view
    }()
    
    let infoStackView: UIStackView = {
        let stackView = UIStackView()
        stackView.translatesAutoresizingMaskIntoConstraints = false
        stackView.axis = .vertical
        stackView.spacing = 4
        stackView.isUserInteractionEnabled = false
        stackView.distribution = .fillEqually
        return stackView
    }()
    
    public let titleLabel: SoramitsuLabel = {
        let label = SoramitsuLabel()
        label.sora.font = FontType.textM
        label.sora.textColor = .fgPrimary
        label.sora.isUserInteractionEnabled = false
        // The pair stays whole on one line: long amounts move under it (`fitAmounts(toWidth:)`). Only a
        // pair wider than the row itself wraps, at its hyphen, instead of being cut.
        label.sora.numberOfLines = 2
        label.sora.lineBreakMode = .byWordWrapping
        label.setContentCompressionResistancePriority(.required, for: .vertical)
        // It holds its width ahead of the amounts and leaves the spare width to them.
        label.setContentCompressionResistancePriority(.defaultHigh + 2, for: .horizontal)
        label.setContentHuggingPriority(.defaultLow + 1, for: .horizontal)
        label.sora.loadingPlaceholder.type = .shimmer
        label.sora.loadingPlaceholder.shimmerview.sora.cornerRadius = .small
        return label
    }()
    
    public let subtitleLabel: SoramitsuLabel = {
        let label = SoramitsuLabel()
        label.sora.font = FontType.textBoldXS
        label.sora.textColor = .fgSecondary
        label.sora.isHidden = true
        label.sora.isUserInteractionEnabled = false
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.7
        label.setContentHuggingPriority(.defaultLow, for: .horizontal)
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.sora.loadingPlaceholder.type = .shimmer
        label.sora.loadingPlaceholder.shimmerview.sora.cornerRadius = .small
        return label
    }()
    
    let amountStackView: UIStackView = {
        let stackView = UIStackView()
        stackView.translatesAutoresizingMaskIntoConstraints = false
        stackView.axis = .vertical
        // The amounts may take two lines, the value line under them its own height.
        stackView.distribution = .fill
        stackView.spacing = 4
        stackView.isUserInteractionEnabled = false
        stackView.setContentHuggingPriority(.defaultLow, for: .horizontal)
        stackView.setContentCompressionResistancePriority(.required, for: .horizontal)
        return stackView
    }()
    
    /// The row's number: the pooled token amounts, one per line ("2 XOR" over "5 VAL"), in the type
    /// of asset amounts. `fitAmounts(toWidth:)` decides where they stand and how large they are drawn,
    /// so neither they nor the pair are ever cut.
    public let amountUpLabel: SoramitsuLabel = {
        let label = SoramitsuLabel()
        label.sora.font = FontType.amountM
        label.sora.textColor = .fgPrimary
        label.sora.alignment = .right
        // A net under the fit: should the row ever give the amounts less than the fit counted on,
        // they get smaller instead of being cut.
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = RowAmountFit.smallestScale
        label.sora.numberOfLines = 0
        label.setContentCompressionResistancePriority(.required, for: .vertical)
        label.setContentCompressionResistancePriority(.defaultHigh + 1, for: .horizontal)
        label.setContentHuggingPriority(.defaultLow, for: .horizontal)
        label.sora.loadingPlaceholder.type = .shimmer
        label.sora.loadingPlaceholder.shimmerview.sora.cornerRadius = .small
        return label
    }()
    
    /// The least width the name column keeps beside a long amount (see `keepNameWidth(atLeast:)`).
    /// Not required, so it can never make the row's layout unsatisfiable on a narrow phone.
    private lazy var infoMinimumWidth: NSLayoutConstraint = {
        let constraint = infoStackView.widthAnchor.constraint(greaterThanOrEqualToConstant: 0)
        constraint.priority = UILayoutPriority(999)
        return constraint
    }()

    /// The name column keeps at least `width` (the symbol's, say) however long the amount is.
    public func keepNameWidth(atLeast width: CGFloat) {
        infoMinimumWidth.constant = max(0, ceil(width))
    }

    /// Editing hides the amount column and the amounts move to the lines under the pair: they wrap
    /// rather than being cut, on as many lines as they need, and the row grows to hold them. Out of
    /// editing the column is the usual two equal lines, unless the amounts stand under the pair.
    func updateNameColumn(editing: Bool) {
        let distribution: UIStackView.Distribution = editing || amountFit.placement == .under ? .fill : .fillEqually
        if infoStackView.distribution != distribution { infoStackView.distribution = distribution }
        let lines = editing ? 0 : 1
        if subtitleLabel.sora.numberOfLines != lines { subtitleLabel.sora.numberOfLines = lines }
        let lineBreak: NSLineBreakMode = editing ? .byWordWrapping : .byTruncatingTail
        if subtitleLabel.sora.lineBreakMode != lineBreak { subtitleLabel.sora.lineBreakMode = lineBreak }
        // The pair always keeps its lines; the amounts' line only while it is shown.
        subtitleLabel.setContentCompressionResistancePriority(editing ? .required : .defaultHigh, for: .vertical)
    }

    // MARK: - Amounts that are never cut

    /// Where the amounts stand and how large they are drawn at the width last given.
    public private(set) var amountFit = RowAmountFit(placement: .beside, scale: 1, text: "")
    private var fitWidth: CGFloat = 0
    private var fitInputs: [String] = []

    private static let iconsWidth: CGFloat = 64
    private static let iconsSpacing: CGFloat = 8
    private static let columnSpacing: CGFloat = 8
    private static let favoriteWidth: CGFloat = 40
    private static let favoriteSpacing: CGFloat = 16

    /// The width the pair and the amounts share in a row `width` points wide.
    private func textWidth(inRow width: CGFloat) -> CGFloat {
        let favorite = favoriteButton.isHidden ? 0 : Self.favoriteWidth + Self.favoriteSpacing
        return width - favorite - Self.iconsWidth - Self.iconsSpacing
    }

    private func textWidth(of label: UILabel) -> CGFloat {
        guard !label.isHidden, let text = label.attributedText, text.length > 0 else { return 0 }
        return ceil(text.size().width)
    }

    /// Fits the amounts into a row `width` points wide: beside the pair while both fit whole, under it
    /// when they do not (`RowAmountFit`). A row lays itself out with this; a table cell calls it with
    /// the width it is being measured for, so the height it reports is the fitted row's.
    public func fitAmounts(toWidth width: CGFloat) {
        guard width > 0 else { return }
        let amounts = sora.upAmountText
        let editing = sora.mode == .edit
        // The width the pair and the amounts share is part of what was fitted: the favourite button
        // takes its share of the row in some modes.
        let row = textWidth(inRow: width)
        let inputs = [amounts, titleLabel.text ?? "", amountDownLabel.attributedText?.string ?? "",
                      amountDownLabel.isHidden ? "hidden" : "", editing ? "edit" : "", isRightToLeft ? "rtl" : "",
                      String(describing: row)]
        guard width != fitWidth || inputs != fitInputs || amountUpLabel.sora.text != amountFit.text else { return }
        fitWidth = width
        fitInputs = inputs
        // Editing shows no amount column: the amounts are the lines under the pair.
        let name = textWidth(of: titleLabel)
        let fit = editing
            ? RowAmountFit(placement: .beside, scale: 1, text: amounts)
            : RowAmountFit.fit(amounts: amounts, font: FontType.amountM, value: textWidth(of: amountDownLabel),
                               name: name, row: row, spacing: Self.columnSpacing)
        // The widths the lines may wrap at, set outright: a label that wraps works out its own from the
        // width it was last laid out at, and one laid out narrow before the fit would keep that narrow
        // width (a pair broken at its hyphen beside amounts that have room to spare).
        let amountsWidth = fit.placement == .under ? row : max(0, row - name - Self.columnSpacing)
        titleLabel.preferredMaxLayoutWidth = max(0, row)
        subtitleLabel.preferredMaxLayoutWidth = max(0, row)
        amountUpLabel.preferredMaxLayoutWidth = amountsWidth
        amountDownLabel.preferredMaxLayoutWidth = amountsWidth
        apply(fit)
    }

    /// Fits the amounts again at the width last given, after the row's texts changed.
    public func refitAmounts() {
        fitAmounts(toWidth: fitWidth)
    }

    private func apply(_ fit: RowAmountFit) {
        let moved = fit.placement != amountFit.placement
        amountFit = fit
        if moved {
            amountStackView.removeFromSuperview()
            switch fit.placement {
            case .beside: stackView.addArrangedSubview(amountStackView)
            case .under: infoStackView.addArrangedSubview(amountStackView)
            }
            NSLayoutConstraint.deactivate(fit.placement == .under ? valueBeside : valueUnder)
            NSLayoutConstraint.activate(fit.placement == .under ? valueUnder : valueBeside)
        }
        let font = FontType.amountM.scaled(by: fit.scale)
        if amountUpLabel.sora.font.font != font.font { amountUpLabel.sora.font = font }
        if amountUpLabel.sora.text != fit.text { amountUpLabel.sora.text = fit.text }
        let lineBreak: NSLineBreakMode = fit.breaksInsideNumbers ? .byCharWrapping : .byTruncatingTail
        if amountUpLabel.sora.lineBreakMode != lineBreak { amountUpLabel.sora.lineBreakMode = lineBreak }
        updateNameColumn(editing: sora.mode == .edit)
        setupSemantics()
    }

    public override func layoutSubviews() {
        // Before the row's own layout, so it is laid out once, fitted.
        fitAmounts(toWidth: bounds.width)
        super.layoutSubviews()
    }

    /// The value line at the trailing edge, under amounts that stand beside the pair.
    private lazy var valueBeside: [NSLayoutConstraint] = [
        // The line under the amounts widens the column instead of running into the name.
        amountDownLabel.leadingAnchor.constraint(greaterThanOrEqualTo: amountDownView.leadingAnchor),
        amountDownLabel.trailingAnchor.constraint(equalTo: amountDownView.trailingAnchor)
    ]
    /// The value line at the leading edge, under amounts that stand under the pair.
    private lazy var valueUnder: [NSLayoutConstraint] = [
        amountDownLabel.leadingAnchor.constraint(equalTo: amountDownView.leadingAnchor),
        amountDownLabel.trailingAnchor.constraint(lessThanOrEqualTo: amountDownView.trailingAnchor)
    ]

    public let amountDownView: SoramitsuView = {
        let view = SoramitsuView()
        view.sora.backgroundColor = .custom(uiColor: .clear)
        return view
    }()
    
    /// Under the amounts: their dollar value and the change, smaller.
    public let amountDownLabel: SoramitsuLabel = {
        let label = SoramitsuLabel()
        label.sora.font = FontType.textBoldXS
        label.sora.textColor = .statusSuccess
        label.sora.alignment = .right
        label.sora.text = " "
        // It keeps its line under two lines of amounts, and its width beside the pair (the fit counts
        // on it). Under the pair a value wider than the row wraps instead of running out of it; not
        // required, so a hidden column (editing) can fold it away.
        label.sora.numberOfLines = 0
        label.setContentHuggingPriority(.defaultLow, for: .horizontal)
        label.setContentCompressionResistancePriority(UILayoutPriority(999), for: .horizontal)
        label.setContentCompressionResistancePriority(.required, for: .vertical)
        return label
    }()

    init(style: SoramitsuStyle, mode: WalletViewMode = .view) {
        sora = PoolViewConfiguration(style: style, mode: mode)
        super.init(frame: .zero)
        sora.owner = self
        setup()
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

private extension PoolView {
    func setup() {
        translatesAutoresizingMaskIntoConstraints = false
        
        addSubview(stackView)
        
        currenciesView.addSubview(firstCurrencyImageView)
        rewardViewContainter.addSubviews(rewardImageView)
        
        currenciesView.addSubview(secondCurrencyImageView)
        currenciesView.addSubview(rewardViewContainter)
        
        infoStackView.addArrangedSubview(titleLabel)
        infoStackView.addArrangedSubview(subtitleLabel)
        
        amountStackView.addArrangedSubview(amountUpLabel)
        amountStackView.addArrangedSubview(amountDownView)
        
        amountDownView.addSubview(amountDownLabel)
        
        stackView.addArrangedSubview(favoriteButton)
        stackView.setCustomSpacing(16, after: favoriteButton)
        // The button's fixed width is not required: the row hides it out of selection and editing, and a
        // hidden arranged view is folded to no width, which a required 40 points would fight.
        let fixedWidth = favoriteButton.constraints.filter {
            $0.firstItem === favoriteButton && $0.firstAttribute == .width && $0.secondItem == nil
        }
        NSLayoutConstraint.deactivate(fixedWidth)
        fixedWidth.forEach { $0.priority = UILayoutPriority(999) }
        NSLayoutConstraint.activate(fixedWidth)
        stackView.addArrangedSubview(currenciesView)
        stackView.setCustomSpacing(8, after: currenciesView)
        stackView.addArrangedSubview(infoStackView)
        stackView.setCustomSpacing(8, after: infoStackView)
        stackView.addArrangedSubview(amountStackView)

        infoMinimumWidth.isActive = true
        // At least 40 points; taller for two lines of amounts over their value, or amounts under the
        // pair. A least height, not a height to keep: kept, it would be held ahead of the value line
        // and squeeze that line out under two amounts.
        let rowHeight = stackView.heightAnchor.constraint(greaterThanOrEqualToConstant: 40)
        rowHeight.priority = UILayoutPriority(999)
        NSLayoutConstraint.activate([
            stackView.leadingAnchor.constraint(equalTo: leadingAnchor),
            stackView.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            stackView.centerXAnchor.constraint(equalTo: centerXAnchor),
            stackView.centerYAnchor.constraint(equalTo: centerYAnchor),
            rowHeight,
            
            firstCurrencyImageView.leadingAnchor.constraint(equalTo: currenciesView.leadingAnchor),
            firstCurrencyImageView.centerYAnchor.constraint(equalTo: currenciesView.centerYAnchor),
            firstCurrencyImageView.topAnchor.constraint(equalTo: currenciesView.topAnchor),
            secondCurrencyImageView.leadingAnchor.constraint(equalTo: firstCurrencyImageView.leadingAnchor, constant: 24),
            secondCurrencyImageView.centerYAnchor.constraint(equalTo: currenciesView.centerYAnchor),
            secondCurrencyImageView.trailingAnchor.constraint(equalTo: currenciesView.trailingAnchor),
            rewardImageView.trailingAnchor.constraint(equalTo: secondCurrencyImageView.trailingAnchor),
            rewardImageView.bottomAnchor.constraint(equalTo: secondCurrencyImageView.bottomAnchor),

            rewardViewContainter.centerXAnchor.constraint(equalTo: rewardImageView.centerXAnchor),
            rewardViewContainter.centerYAnchor.constraint(equalTo: rewardImageView.centerYAnchor),
            
            amountDownLabel.topAnchor.constraint(equalTo: amountDownView.topAnchor),
            amountDownLabel.bottomAnchor.constraint(equalTo: amountDownView.bottomAnchor)
        ])
        NSLayoutConstraint.activate(valueBeside)
    }
    
    private func setupSemantics() {
        let alignment: NSTextAlignment = isRightToLeft ? .right : .left
        let reversedAlignment: NSTextAlignment = isRightToLeft ? .left : .right
        // Amounts under the pair read from the same edge as the pair.
        let amountAlignment = amountFit.placement == .under ? alignment : reversedAlignment
        if titleLabel.sora.alignment != alignment { titleLabel.sora.alignment = alignment }
        if subtitleLabel.sora.alignment != alignment { subtitleLabel.sora.alignment = alignment }
        if amountUpLabel.sora.alignment != amountAlignment { amountUpLabel.sora.alignment = amountAlignment }
        if amountDownLabel.sora.alignment != amountAlignment { amountDownLabel.sora.alignment = amountAlignment }
    }
}

public extension PoolView {
    
    convenience init(mode: WalletViewMode = .view) {
        let sora = SoramitsuUI.shared
        self.init(style: sora.style, mode: mode)
    }
}

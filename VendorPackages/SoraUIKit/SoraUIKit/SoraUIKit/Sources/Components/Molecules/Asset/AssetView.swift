import Foundation
import UIKit

public final class AssetView: UIView, Molecule {
    
    public let sora: AssetViewConfiguration<AssetView>
    public var isRightToLeft: Bool = false {
        didSet {
            setupSemantics()
        }
    }
    
    // MARK: - UI
    
    public let stackView: UIStackView = {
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
    
    public let assetImageView: SoramitsuImageView = {
        let view = SoramitsuImageView()
        view.translatesAutoresizingMaskIntoConstraints = false
        view.heightAnchor.constraint(equalToConstant: 40).isActive = true
        view.widthAnchor.constraint(equalToConstant: 40).isActive = true
        view.isUserInteractionEnabled = false
        view.sora.loadingPlaceholder.type = .shimmer
        view.sora.loadingPlaceholder.shimmerview.sora.cornerRadius = .circle
        return view
    }()
    
    public let infoStackView: UIStackView = {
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
        label.sora.loadingPlaceholder.type = .shimmer
        label.sora.loadingPlaceholder.shimmerview.sora.cornerRadius = .small
        return label
    }()
    
    public let amountStackView: UIStackView = {
        let stackView = UIStackView()
        stackView.translatesAutoresizingMaskIntoConstraints = false
        stackView.axis = .vertical
        stackView.distribution = .fillEqually
        stackView.spacing = 4
        stackView.isUserInteractionEnabled = false
        stackView.setContentCompressionResistancePriority(.required, for: .horizontal)
        return stackView
    }()
    
    /// The row's number: the token amount, in the type of asset amounts.
    public let amountUpLabel: SoramitsuLabel = {
        let label = SoramitsuLabel()
        label.sora.font = FontType.amountM
        label.sora.textColor = .fgPrimary
        label.sora.alignment = .right
        // The amount is never cut: it keeps its width ahead of the name, which gives way down to
        // `keepNameWidth(atLeast:)`; past that the amount gets smaller, down to 0.7.
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.7
        label.setContentCompressionResistancePriority(.defaultHigh + 1, for: .horizontal)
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

    /// Editing hides the amount column and the amount moves to the line under the name: that line
    /// then wraps rather than being cut, on as many lines as it needs, and the row grows to hold it.
    /// Out of editing the column is the usual two equal lines.
    func updateNameColumn(editing: Bool) {
        infoStackView.distribution = editing ? .fill : .fillEqually
        subtitleLabel.sora.numberOfLines = editing ? 0 : 1
        subtitleLabel.sora.lineBreakMode = editing ? .byWordWrapping : .byTruncatingTail
        let vertical: UILayoutPriority = editing ? .required : .defaultHigh
        titleLabel.setContentCompressionResistancePriority(vertical, for: .vertical)
        subtitleLabel.setContentCompressionResistancePriority(vertical, for: .vertical)
    }

    public let amountDownView: SoramitsuView = {
        let view = SoramitsuView()
        view.sora.backgroundColor = .custom(uiColor: .clear)
        return view
    }()
    
    /// Under the amount: its dollar value and the price change, smaller.
    public let amountDownLabel: SoramitsuLabel = {
        let label = SoramitsuLabel()
        label.sora.font = FontType.textBoldXS
        label.sora.textColor = .statusSuccess
        label.sora.alignment = .right
        label.sora.text = " "
        // It keeps its width; not required, so the column hidden while editing can fold it away.
        label.setContentCompressionResistancePriority(UILayoutPriority(999), for: .horizontal)
        label.sora.loadingPlaceholder.type = .shimmer
        label.sora.loadingPlaceholder.shimmerview.sora.cornerRadius = .small
        return label
    }()
    
    public let actionsStackView: UIStackView = {
        let stackView = UIStackView()
        stackView.translatesAutoresizingMaskIntoConstraints = false
        stackView.axis = .horizontal
        stackView.spacing = 4
        stackView.isHidden = true
        return stackView
    }()
        
    public let dragDropImageView: UIImageView = {
        let view = UIImageView()
        view.translatesAutoresizingMaskIntoConstraints = false
        view.heightAnchor.constraint(equalToConstant: 32).isActive = true
        view.widthAnchor.constraint(equalToConstant: 32).isActive = true
        view.isHidden = true
        return view
    }()
    
    public let tappableArea: SoramitsuControl = {
        let view = SoramitsuControl()
        view.sora.isHidden = true
        return view
    }()
    
    init(style: SoramitsuStyle, mode: WalletViewMode = .view) {
        sora = AssetViewConfiguration(style: style, mode: mode)
        super.init(frame: .zero)
        sora.owner = self
        setup()
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

private extension AssetView {
    func setup() {
        translatesAutoresizingMaskIntoConstraints = false

        addSubview(stackView)
        addSubview(tappableArea)
        
        infoStackView.addArrangedSubview(titleLabel)
        infoStackView.addArrangedSubview(subtitleLabel)
        
        amountStackView.addArrangedSubview(amountUpLabel)
        amountStackView.addArrangedSubview(amountDownView)
        
        amountDownView.addSubview(amountDownLabel)
        
        actionsStackView.addArrangedSubview(dragDropImageView)
        
        stackView.addArrangedSubview(favoriteButton)
        stackView.setCustomSpacing(16, after: favoriteButton)
        stackView.addArrangedSubview(assetImageView)
        stackView.setCustomSpacing(8, after: assetImageView)
        stackView.addArrangedSubview(infoStackView)
        stackView.setCustomSpacing(8, after: infoStackView)
        stackView.addArrangedSubview(amountStackView)
        stackView.addArrangedSubview(actionsStackView)

        infoMinimumWidth.isActive = true
        // 40 points, taller only for an edited row whose amount takes two lines.
        let rowHeight = stackView.heightAnchor.constraint(equalToConstant: 40)
        rowHeight.priority = UILayoutPriority(999)
        NSLayoutConstraint.activate([
            tappableArea.leadingAnchor.constraint(equalTo: leadingAnchor),
            tappableArea.topAnchor.constraint(equalTo: topAnchor),
            tappableArea.centerXAnchor.constraint(equalTo: centerXAnchor),
            tappableArea.centerYAnchor.constraint(equalTo: centerYAnchor),
            
            stackView.leadingAnchor.constraint(equalTo: leadingAnchor),
            stackView.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            stackView.centerXAnchor.constraint(equalTo: centerXAnchor),
            stackView.centerYAnchor.constraint(equalTo: centerYAnchor),
            rowHeight,
            
            // The line under the amount widens the column instead of running into the name.
            amountDownLabel.leadingAnchor.constraint(greaterThanOrEqualTo: amountDownView.leadingAnchor),
            amountDownLabel.trailingAnchor.constraint(equalTo: amountDownView.trailingAnchor),
            amountDownLabel.centerYAnchor.constraint(equalTo: amountDownView.centerYAnchor)
        ])
    }
    
    private func setupSemantics() {
        let alignment: NSTextAlignment = isRightToLeft ? .right : .left
        let reversedAlignment: NSTextAlignment = isRightToLeft ? .left : .right
        titleLabel.sora.alignment = alignment
        subtitleLabel.sora.alignment = alignment
        amountUpLabel.sora.alignment = reversedAlignment
        amountDownLabel.sora.alignment = reversedAlignment
    }
}

public extension AssetView {
    
    convenience init(mode: WalletViewMode = .view) {
        let sora = SoramitsuUI.shared
        self.init(style: sora.style, mode: mode)
    }
}

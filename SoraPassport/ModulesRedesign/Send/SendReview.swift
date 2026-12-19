// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

import SoraUIKit
import UIKit

/// What is about to be sent, and to whom: the review's picture. SORA2 and the other networks show the
/// same one.
final class SendReviewItem: NSObject {
    let imageViewModel: WalletImageViewModelProtocol?
    let symbol: String
    let amount: String
    let fiat: String
    let recipient: String
    let recipientName: String?
    /// Shown instead of the address's identicon, for addresses of networks that have none.
    let recipientImage: UIImage?

    init(imageViewModel: WalletImageViewModelProtocol?, symbol: String, amount: String, fiat: String,
         recipient: String, recipientName: String? = nil, recipientImage: UIImage? = nil) {
        self.imageViewModel = imageViewModel
        self.symbol = symbol
        self.amount = amount
        self.fiat = fiat
        self.recipient = recipient
        self.recipientName = recipientName
        self.recipientImage = recipientImage
    }
}

extension SendReviewItem: SoramitsuTableViewItemProtocol {
    var cellType: AnyClass { SendReviewCell.self }
    var backgroundColor: SoramitsuColor { .custom(uiColor: .clear) }
    var clipsToBounds: Bool { false }
}

final class SendReviewCell: SoramitsuTableViewCell {
    let reviewView = SendReviewView()
    private var bindingID = UUID()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        contentView.addSubview(reviewView)
        NSLayoutConstraint.activate([
            reviewView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            reviewView.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            reviewView.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            reviewView.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 8)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func willMeasure(forWidth width: CGFloat) {
        reviewView.prepare(forWidth: width - 32)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        bindingID = UUID()
        reviewView.assetImageView.image = nil
    }
}

extension SendReviewCell: SoramitsuTableViewCellProtocol {
    func set(item: SoramitsuTableViewItemProtocol, context: SoramitsuTableViewContext?) {
        guard let item = item as? SendReviewItem else {
            assertionFailure("Incorect type of item")
            return
        }
        let bindingID = UUID()
        self.bindingID = bindingID
        reviewView.assetImageView.image = item.imageViewModel?.image
        item.imageViewModel?.loadImage { [weak self] icon, _ in
            guard let self, self.bindingID == bindingID else { return }
            reviewView.assetImageView.image = icon
        }
        reviewView.set(item)
    }
}

final class SendReviewView: SoramitsuView {
    private var amount = ""
    private var symbol = ""
    private let tokenLabel = SoramitsuLabel()

    let assetImageView: UIImageView = {
        let view = UIImageView()
        view.translatesAutoresizingMaskIntoConstraints = false
        view.contentMode = .scaleAspectFit
        return view
    }()

    let amountLabel: SoramitsuLabel = {
        let label = SoramitsuLabel()
        label.sora.font = FontType.displayL
        label.sora.textColor = .fgPrimary
        label.sora.alignment = .center
        label.sora.dynamicTextStyle = .title1
        label.sora.dynamicTextMaximumPointSize = 44
        label.adjustsFontSizeToFitWidth = true
        label.sora.lineBreakMode = .byCharWrapping
        label.sora.numberOfLines = 1
        label.minimumScaleFactor = 0.58
        label.accessibilityIdentifier = "send.review.amount"
        return label
    }()

    let fiatLabel: SoramitsuLabel = {
        let label = SoramitsuLabel()
        label.sora.font = FontType.textS
        label.sora.textColor = .fgSecondary
        label.sora.alignment = .center
        label.sora.dynamicTextStyle = .footnote
        label.sora.dynamicTextMaximumPointSize = 22
        label.sora.numberOfLines = 0
        label.sora.lineBreakMode = .byCharWrapping
        return label
    }()

    let avatarView: UIImageView = {
        let view = UIImageView()
        view.translatesAutoresizingMaskIntoConstraints = false
        view.contentMode = .scaleAspectFill
        view.tintColor = Lit.inkTertiary
        view.layer.cornerRadius = 16
        view.clipsToBounds = true
        return view
    }()

    let nameLabel: SoramitsuLabel = {
        let label = SoramitsuLabel()
        label.sora.font = FontType.textBoldM
        label.sora.textColor = .fgPrimary
        label.sora.dynamicTextStyle = .body
        label.sora.dynamicTextMaximumPointSize = 28
        label.sora.alignment = .center
        label.sora.numberOfLines = 0
        return label
    }()

    let addressLabel: UILabel = {
        let label = UILabel()
        label.numberOfLines = 0
        label.textAlignment = .center
        label.lineBreakMode = .byWordWrapping
        label.semanticContentAttribute = .forceLeftToRight
        label.accessibilityIdentifier = "send.review.address"
        return label
    }()

    override init(frame: CGRect = .zero) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        sora.backgroundColor = .custom(uiColor: .clear)

        tokenLabel.sora.font = FontType.textBoldM
        tokenLabel.sora.textColor = .fgPrimary
        tokenLabel.sora.dynamicTextStyle = .body
        tokenLabel.sora.dynamicTextMaximumPointSize = 28
        tokenLabel.sora.numberOfLines = 0
        tokenLabel.sora.lineBreakMode = .byCharWrapping
        tokenLabel.isHidden = true
        tokenLabel.isAccessibilityElement = false
        let token = UIStackView(arrangedSubviews: [assetImageView, tokenLabel])
        token.alignment = .center
        token.spacing = 8
        let recipient = UIStackView(arrangedSubviews: [avatarView, nameLabel])
        recipient.alignment = .center
        recipient.spacing = 8
        let divider = UIView()
        divider.backgroundColor = Lit.rule
        let column = UIStackView(arrangedSubviews: [
            centred(token), amountLabel, fiatLabel, divider, centred(recipient), addressLabel
        ])
        column.axis = .vertical
        column.spacing = 6
        column.translatesAutoresizingMaskIntoConstraints = false
        column.setCustomSpacing(16, after: fiatLabel)
        column.setCustomSpacing(16, after: divider)
        column.setCustomSpacing(10, after: column.arrangedSubviews[4])
        addSubview(column)
        NSLayoutConstraint.activate([
            assetImageView.widthAnchor.constraint(equalToConstant: 44),
            assetImageView.heightAnchor.constraint(equalTo: assetImageView.widthAnchor),
            avatarView.widthAnchor.constraint(equalToConstant: 32),
            avatarView.heightAnchor.constraint(equalTo: avatarView.widthAnchor),
            divider.heightAnchor.constraint(equalToConstant: 1),
            column.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            column.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            column.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            column.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4)
        ])
    }

    private func centred(_ view: UIView) -> UIView {
        let row = UIView()
        row.addSubview(view)
        view.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            view.centerXAnchor.constraint(equalTo: row.centerXAnchor),
            view.leadingAnchor.constraint(greaterThanOrEqualTo: row.leadingAnchor),
            view.topAnchor.constraint(equalTo: row.topAnchor),
            view.bottomAnchor.constraint(equalTo: row.bottomAnchor)
        ])
        return row
    }

    override func layoutSubviews() {
        prepare(forWidth: bounds.width)
        super.layoutSubviews()
    }

    // Give a precise amount the entire line before reducing its size. If it still
    // cannot fit, the table measures a taller row with all digits visible.
    func prepare(forWidth width: CGFloat) {
        let room = width - 16
        guard room > 0, !amount.isEmpty else { return }
        let style = FontType.displayL
        let font = UIFontMetrics(forTextStyle: .title1)
            .scaledFont(for: style.font, maximumPointSize: 44, compatibleWith: traitCollection)
        let scale = font.pointSize / style.font.pointSize
        let full = "\(amount) \(symbol)"
        let separate = RowAmountFit.width(of: full, font: style) * scale * 0.8 > room
        let text = separate ? amount : full
        let wrap = RowAmountFit.width(of: text, font: style) * scale * amountLabel.minimumScaleFactor > room
        if tokenLabel.isHidden == separate { tokenLabel.isHidden = !separate }
        if amountLabel.sora.text != text { amountLabel.sora.text = text }
        if wrap != (amountLabel.numberOfLines == 0) {
            amountLabel.sora.font = wrap ? FontType.displayM : FontType.displayL
            amountLabel.sora.numberOfLines = wrap ? 0 : 1
            amountLabel.adjustsFontSizeToFitWidth = !wrap
        }
    }

    func set(_ item: SendReviewItem) {
        amount = item.amount
        symbol = item.symbol
        tokenLabel.sora.text = symbol
        amountLabel.sora.text = "\(amount) \(symbol)"
        amountLabel.accessibilityLabel = amountLabel.sora.text
        prepare(forWidth: bounds.width)
        fiatLabel.sora.text = item.fiat
        fiatLabel.isHidden = item.fiat.isEmpty
        let name = item.recipientName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        nameLabel.sora.text = name == item.recipient ? "" : name
        nameLabel.isHidden = name.isEmpty || name == item.recipient
        avatarView.image = item.recipientImage ?? SendRecipientRowView.identicon(item.recipient, side: 48)
        let metrics = UIFontMetrics(forTextStyle: .body)
        addressLabel.attributedText = SendAddress.grouped(
            item.recipient,
            font: metrics.scaledFont(for: .monospacedSystemFont(ofSize: 15, weight: .regular), maximumPointSize: 24),
            color: Lit.inkSecondary, endColor: Lit.lacquerText,
            boldFont: metrics.scaledFont(for: .monospacedSystemFont(ofSize: 15, weight: .bold), maximumPointSize: 24))
        addressLabel.accessibilityLabel = item.recipient
    }
}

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
        reviewView.assetImageView.image = nil
        item.imageViewModel?.loadImage { [weak self] icon, _ in
            guard let self, self.bindingID == bindingID else { return }
            reviewView.assetImageView.image = icon
        }
        reviewView.set(item)
    }
}

final class SendReviewView: SoramitsuView {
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
        // Every digit of an amount about to be sent is shown, however many there are: the line gets smaller.
        label.sora.numberOfLines = 1
        label.minimumScaleFactor = 0.35
        label.accessibilityIdentifier = "send.review.amount"
        return label
    }()

    let fiatLabel: SoramitsuLabel = {
        let label = SoramitsuLabel()
        label.sora.font = FontType.textS
        label.sora.textColor = .fgSecondary
        label.sora.alignment = .center
        return label
    }()

    let pathView = SendPathView()

    let avatarView: UIImageView = {
        let view = UIImageView()
        view.translatesAutoresizingMaskIntoConstraints = false
        view.contentMode = .scaleAspectFill
        view.tintColor = Lit.inkTertiary
        view.layer.cornerRadius = 24
        view.clipsToBounds = true
        return view
    }()

    let nameLabel: SoramitsuLabel = {
        let label = SoramitsuLabel()
        label.sora.font = FontType.headline2
        label.sora.textColor = .fgPrimary
        label.sora.alignment = .center
        label.sora.numberOfLines = 2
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
        sora.backgroundColor = .bgSurface
        sora.cornerRadius = .max
        sora.shadow = .small

        let column = UIStackView(arrangedSubviews: [
            centred(assetImageView), amountLabel, fiatLabel, centred(pathView), centred(avatarView),
            nameLabel, addressLabel
        ])
        column.axis = .vertical
        column.spacing = 4
        column.translatesAutoresizingMaskIntoConstraints = false
        column.setCustomSpacing(12, after: column.arrangedSubviews[0])
        column.setCustomSpacing(10, after: fiatLabel)
        column.setCustomSpacing(10, after: column.arrangedSubviews[3])
        column.setCustomSpacing(10, after: column.arrangedSubviews[4])
        addSubview(column)
        NSLayoutConstraint.activate([
            assetImageView.widthAnchor.constraint(equalToConstant: 52),
            assetImageView.heightAnchor.constraint(equalToConstant: 52),
            avatarView.widthAnchor.constraint(equalToConstant: 48),
            avatarView.heightAnchor.constraint(equalToConstant: 48),
            pathView.widthAnchor.constraint(equalToConstant: 24),
            pathView.heightAnchor.constraint(equalToConstant: 38),
            column.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            column.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20),
            column.topAnchor.constraint(equalTo: topAnchor, constant: 20),
            column.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -20)
        ])
    }

    private func centred(_ view: UIView) -> UIView {
        let row = UIView()
        row.addSubview(view)
        view.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            view.centerXAnchor.constraint(equalTo: row.centerXAnchor),
            view.topAnchor.constraint(equalTo: row.topAnchor),
            view.bottomAnchor.constraint(equalTo: row.bottomAnchor)
        ])
        return row
    }

    func set(_ item: SendReviewItem) {
        amountLabel.sora.text = "\(item.amount) \(item.symbol)"
        fiatLabel.sora.text = item.fiat
        fiatLabel.isHidden = item.fiat.isEmpty
        let name = item.recipientName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        nameLabel.sora.text = name
        nameLabel.isHidden = name.isEmpty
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

/// The way the money goes, from the token down to the recipient: a line with a light running along it.
/// Still with Reduce Motion, and while it cannot be seen.
final class SendPathView: UIView {
    private let line = CAGradientLayer()
    private let light = CAGradientLayer()
    private let head = CAShapeLayer()

    override init(frame: CGRect = .zero) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        line.colors = [Lit.lacquerRed.withAlphaComponent(0.12).cgColor, Lit.lacquerRed.withAlphaComponent(0.55).cgColor]
        light.colors = [Lit.lacquerBright.withAlphaComponent(0).cgColor, Lit.lacquerBright.cgColor,
                        Lit.inlay.cgColor, Lit.lacquerBright.cgColor, Lit.lacquerBright.withAlphaComponent(0).cgColor]
        head.strokeColor = Lit.lacquerRed.withAlphaComponent(0.75).cgColor
        head.fillColor = nil
        head.lineWidth = 2
        head.lineCap = .round
        head.lineJoin = .round
        layer.addSublayer(line)
        layer.addSublayer(light)
        layer.addSublayer(head)
        NotificationCenter.default.addObserver(self, selector: #selector(restart),
                                               name: UIApplication.willEnterForegroundNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(restart),
                                               name: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let x = bounds.midX
        line.frame = CGRect(x: x - 1, y: 0, width: 2, height: bounds.height)
        line.cornerRadius = 1
        light.frame = CGRect(x: x - 1.5, y: 0, width: 3, height: 18)
        light.cornerRadius = 1.5
        let path = UIBezierPath()
        path.move(to: CGPoint(x: x - 5, y: bounds.maxY - 6))
        path.addLine(to: CGPoint(x: x, y: bounds.maxY - 1))
        path.addLine(to: CGPoint(x: x + 5, y: bounds.maxY - 6))
        head.path = path.cgPath
        CATransaction.commit()
        restart()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        restart()
    }

    var isMoving: Bool { light.animation(forKey: "send.path") != nil }

    @objc private func restart() {
        light.removeAnimation(forKey: "send.path")
        light.removeAnimation(forKey: "send.path.fade")
        guard window != nil, LitMotion.allowed, bounds.height > 0 else {
            light.opacity = 0
            return
        }
        light.opacity = 1
        let run = CABasicAnimation(keyPath: "position.y")
        run.fromValue = -6
        run.toValue = bounds.height + 2
        run.timingFunction = CAMediaTimingFunction(name: .easeIn)
        run.duration = 0.9
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [0, 1, 1, 0]
        fade.keyTimes = [0, 0.2, 0.8, 1]
        fade.duration = 0.9
        let group = CAAnimationGroup()
        group.animations = [run, fade]
        group.duration = 1.7
        group.repeatCount = .infinity
        light.add(group, forKey: "send.path")
    }
}

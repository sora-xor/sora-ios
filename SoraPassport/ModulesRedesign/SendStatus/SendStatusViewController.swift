// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

import SoraFoundation
import SoraUIKit
import UIKit

/// Where a confirmed send has got to: the pearl scene, the amount, and one
/// word. It opens the moment Confirm is tapped and shows success in the frame
/// it hears of it, whatever is still moving. It knows nothing of the network
/// the send runs on; whoever runs it calls `show(_:)`.
final class SendStatusViewController: SoramitsuViewController {
    /// Done was tapped.
    var onDone: (() -> Void)?
    /// The close button was tapped, while the transfer is on its way.
    var onClose: (() -> Void)?
    /// Details was tapped. Nil leaves the button out.
    var onDetails: (() -> Void)?

    let content: SendStatusContent
    private(set) var step: SendStatusStep = .preparing
    let scene: SacredSendView
    private let clock: () -> Double
    private let startedAt: Double

    private let scroll = UIScrollView()
    private let column = UIStackView()
    private let amountLabel = UILabel()
    private let recipientLabel = UILabel()
    private let wordLabel = UILabel()
    private let elapsedLabel = UILabel()
    private let noteLabel = UILabel()
    private let buttons = UIStackView()
    private lazy var doneButton = WalletUX.button("Done", primary: true) { [weak self] in self?.onDone?() }
    private lazy var detailsButton = WalletUX.button("send.status.details") { [weak self] in self?.onDetails?() }
    private let ringHaptic = UIImpactFeedbackGenerator(style: .soft)
    private let endHaptic = UINotificationFeedbackGenerator()
    private let sendSound: SendSound

    init(content: SendStatusContent, clock: @escaping () -> Double = CACurrentMediaTime, sendSound: SendSound = SendSound()) {
        self.content = content
        self.clock = clock
        self.sendSound = sendSound
        startedAt = clock()
        scene = SacredSendView(tokenImage: content.tokenImage, clock: clock)
        super.init()
    }

    required init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// The elapsed time shown, as it is written.
    var elapsedText: String? { elapsedLabel.isHidden ? nil : elapsedLabel.text }
    var wordText: String? { wordLabel.text }
    var noteText: String? { noteLabel.isHidden ? nil : noteLabel.text }
    var showsButtons: Bool { !buttons.isHidden }

    override func viewDidLoad() {
        super.viewDidLoad()
        soramitsuView.sora.backgroundColor = .custom(uiColor: .clear)
        navigationItem.hidesBackButton = true
        makeLabels()
        makeLayout()
        scene.onRingClosed = { [weak self] ring in
            // The end has a haptic of its own.
            guard let self, !self.step.isEnd, ring < SacredSendScene.ringCount - 1 else { return }
            self.ringHaptic.impactOccurred(intensity: 0.7)
        }
        ringHaptic.prepare()
        render()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        endHaptic.prepare()
    }

    // MARK: Steps

    /// Takes the next step. One that is not further on than the step shown
    /// changes nothing. Call it on the main thread.
    @discardableResult
    func show(_ next: SendStatusStep) -> Bool {
        guard next.rank > step.rank, !step.isFinal else { return false }
        step = next
        switch next {
        case .preparing, .signing: break
        case .sending: scene.advance(to: .sending)
        case .received: scene.advance(to: .received)
        case .checking: scene.beginChecking()
        case .succeeded:
            scene.advance(to: .succeeded)
            sendSound.playIfEnabled()
        case .rejected, .expired: scene.advance(to: .failed)
        case .unknown: scene.advance(to: .unknown)
        }
        guard isViewLoaded else { return true }
        render()
        switch next {
        case .succeeded:
            endHaptic.notificationOccurred(.success)
        case .rejected, .expired:
            endHaptic.notificationOccurred(.warning)
        default:
            break
        }
        announce()
        return true
    }

    private func render() {
        let word = step.word
        if wordLabel.text != word {
            // A step on the way is faded to. The end is there at once.
            if view.window != nil, SacredSendView.moves, !step.isEnd {
                UIView.transition(with: wordLabel, duration: 0.18, options: [.transitionCrossDissolve, .allowUserInteraction]) {
                    self.wordLabel.text = word
                }
            } else {
                wordLabel.layer.removeAllAnimations()
                wordLabel.text = word
            }
        }
        wordLabel.textColor = step == .succeeded ? Lit.lacquerText : Lit.ink
        let note = step.note
        noteLabel.text = note
        noteLabel.isHidden = note == nil
        let elapsed = step == .succeeded ? SendStatusFormat.elapsed(clock() - startedAt) : nil
        elapsedLabel.text = elapsed
        elapsedLabel.isHidden = elapsed == nil
        doneButton.configuration?.title = WalletUX.text(step == .succeeded ? "Done" : "Close")
        detailsButton.isHidden = onDetails == nil
        if step.isEnd, buttons.isHidden {
            buttons.isHidden = false
            if view.window != nil, SacredSendView.moves {
                // There and usable from this frame on; they only settle into place.
                buttons.transform = CGAffineTransform(translationX: 0, y: 14)
                UIView.animate(withDuration: 0.4, delay: 0, usingSpringWithDamping: 0.8, initialSpringVelocity: 0,
                               options: [.allowUserInteraction]) { self.buttons.transform = .identity }
            }
        }
        // Held until the transfer has left the phone; the card asks the
        // screen it shows.
        isModalInPresentation = !step.hasLeft
        if step.hasLeft, !step.isEnd {
            addCloseButton()
        } else {
            navigationItem.rightBarButtonItem = nil
        }
    }

    override func close() {
        guard let onClose else {
            super.close()
            return
        }
        onClose()
    }

    private func announce() {
        guard step.isEnd || step.hasLeft else { return }
        if step.isEnd {
            UIAccessibility.post(notification: .screenChanged, argument: wordLabel)
        } else {
            UIAccessibility.post(notification: .announcement, argument: [step.word, step.note].compactMap { $0 }.joined(separator: ", "))
        }
    }

    // MARK: Layout

    private func makeLabels() {
        func style(_ label: UILabel, _ font: UIFont, _ textStyle: UIFont.TextStyle, _ color: UIColor, lines: Int) {
            label.font = UIFontMetrics(forTextStyle: textStyle).scaledFont(for: font)
            label.adjustsFontForContentSizeCategory = true
            label.textColor = color
            label.textAlignment = .center
            label.numberOfLines = lines
        }
        style(amountLabel, FontType.displayL.font, .largeTitle, Lit.ink, lines: 0)
        amountLabel.minimumScaleFactor = 0.6
        amountLabel.lineBreakMode = .byWordWrapping
        amountLabel.text = content.amount
        amountLabel.accessibilityLabel = content.amount
        amountLabel.accessibilityIdentifier = "send.status.amount"
        style(recipientLabel, FontType.textS.font, .subheadline, Lit.inkSecondary, lines: 1)
        recipientLabel.lineBreakMode = .byTruncatingMiddle
        recipientLabel.text = content.recipient
        recipientLabel.accessibilityIdentifier = "send.status.recipient"
        recipientLabel.accessibilityLabel = R.string.localizable.commonRecipient(preferredLanguages: .currentLocale) + ", " + content.recipient
        style(wordLabel, FontType.headline1.font, .title2, Lit.ink, lines: 0)
        wordLabel.accessibilityIdentifier = "send.status.word"
        wordLabel.accessibilityTraits = [.header, .updatesFrequently]
        style(elapsedLabel, FontType.textS.font, .footnote, Lit.inkTertiary, lines: 1)
        elapsedLabel.accessibilityIdentifier = "send.status.elapsed"
        style(noteLabel, FontType.textS.font, .subheadline, Lit.inkSecondary, lines: 0)
        noteLabel.accessibilityIdentifier = "send.status.note"
        doneButton.accessibilityIdentifier = "send.status.done"
        detailsButton.accessibilityIdentifier = "send.status.details"
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        let width = min(view.bounds.width - 48, 480)
        guard width > 0 else { return }
        // An exact value can be wider than even the smallest legible single line.
        // Let the scroll view grow before UIKit can truncate a digit or the token.
        let metrics = UIFontMetrics(forTextStyle: .largeTitle)
        let large = metrics.scaledFont(for: FontType.displayL.font, compatibleWith: traitCollection)
        let fullWidth = (content.amount as NSString).size(withAttributes: [.font: large]).width
        let scale = min(1, (width - 2) / max(1, fullWidth))
        let wrap = scale < amountLabel.minimumScaleFactor
        let font = wrap ? metrics.scaledFont(for: FontType.displayS.font, compatibleWith: traitCollection)
                        : large.withSize(floor(large.pointSize * scale))
        if amountLabel.font != font { amountLabel.font = font }
        if wrap != (amountLabel.numberOfLines == 0) {
            amountLabel.numberOfLines = wrap ? 0 : 1
        }
    }

    private func makeLayout() {
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.alwaysBounceVertical = false
        column.translatesAutoresizingMaskIntoConstraints = false
        column.axis = .vertical
        column.alignment = .fill
        column.spacing = 4
        buttons.translatesAutoresizingMaskIntoConstraints = false
        buttons.axis = .vertical
        buttons.spacing = 10
        buttons.isHidden = true
        for item in [scene, amountLabel, recipientLabel, wordLabel, elapsedLabel, noteLabel] {
            column.addArrangedSubview(item)
        }
        column.setCustomSpacing(16, after: scene)
        column.setCustomSpacing(22, after: recipientLabel)
        column.setCustomSpacing(2, after: wordLabel)
        column.setCustomSpacing(12, after: elapsedLabel)
        buttons.addArrangedSubview(doneButton)
        buttons.addArrangedSubview(detailsButton)
        view.addSubview(scroll)
        view.addSubview(buttons)
        scroll.addSubview(column)
        let guide = view.safeAreaLayoutGuide
        let readable = column.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -48)
        readable.priority = .defaultHigh
        // 331 pt is a token radius of 46; a small phone or a short sheet takes what there is.
        let side = scene.heightAnchor.constraint(equalToConstant: 331)
        side.priority = .defaultHigh
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: guide.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: buttons.topAnchor, constant: -12),
            column.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 8),
            column.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -8),
            column.centerXAnchor.constraint(equalTo: scroll.frameLayoutGuide.centerXAnchor),
            column.widthAnchor.constraint(lessThanOrEqualToConstant: 480),
            column.widthAnchor.constraint(lessThanOrEqualTo: scroll.frameLayoutGuide.widthAnchor, constant: -48),
            scroll.contentLayoutGuide.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor),
            readable, side,
            scene.heightAnchor.constraint(lessThanOrEqualTo: scroll.frameLayoutGuide.heightAnchor, multiplier: 0.5),
            buttons.leadingAnchor.constraint(greaterThanOrEqualTo: guide.leadingAnchor, constant: 24),
            buttons.centerXAnchor.constraint(equalTo: guide.centerXAnchor),
            buttons.widthAnchor.constraint(lessThanOrEqualToConstant: 480),
            buttons.widthAnchor.constraint(equalTo: guide.widthAnchor, constant: -48).prioritized(.defaultHigh),
            buttons.bottomAnchor.constraint(equalTo: guide.bottomAnchor, constant: -16)
        ])
    }
}

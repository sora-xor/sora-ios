// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

import NexusTransferCodec
import SoraUIKit
import UIKit

extension NexusKeyAlgorithm {
    var name: String {
        switch self {
        case .ed25519: return "Ed25519"
        case .secp256k1: return "secp256k1"
        case .mlDSA65: return "ML-DSA-65"
        case .mlDSA87: return "ML-DSA-87"
        case .aigis: return "Aigis-Sig2"
        case .blsNormal: return "BLS normal"
        case .blsSmall: return "BLS small"
        case .sm2: return "SM2"
        case .gost256A: return "GOST 256 A"
        case .gost256B: return "GOST 256 B"
        case .gost256C: return "GOST 256 C"
        case .gost512A: return "GOST 512 A"
        case .gost512B: return "GOST 512 B"
        }
    }

    fileprivate var tradeoff: String {
        switch self {
        case .ed25519:
            return WalletUX.text("Works with QR codes and Iroha Connect. No post-quantum protection.")
        case .secp256k1:
            return WalletUX.text("For apps that require ECDSA. No Iroha Connect or post-quantum protection.")
        case .mlDSA65:
            return WalletUX.text("Post-quantum signatures smaller than ML-DSA-87. Limited app support.")
        case .mlDSA87:
            return WalletUX.text("Higher post-quantum security category. Largest keys and signatures.")
        case .aigis:
            return WalletUX.text("Post-quantum signatures with China’s SM3 hash. Limited app support.")
        case .blsNormal:
            return WalletUX.text("BLS12-381 with the smaller key. No post-quantum protection.")
        case .blsSmall:
            return WalletUX.text("BLS12-381 with the smaller signature. No post-quantum protection.")
        case .sm2:
            return WalletUX.text("China’s national standard. No post-quantum protection.")
        case .gost256A, .gost256B, .gost256C, .gost512A, .gost512B:
            return WalletUX.text("Russia’s national standard. No post-quantum protection.")
        }
    }
}

private final class NexusKeyOption: UIControl {
    private let mark = UIImageView()
    private let heading = UILabel()

    init(_ algorithm: NexusKeyAlgorithm, current: Bool) {
        super.init(frame: .zero)
        let title = current ? WalletUX.format("%@ · Current", algorithm.name) : algorithm.name
        let detail = UILabel()
        let sizes = UILabel()
        heading.text = title
        detail.text = algorithm.tradeoff
        sizes.text = WalletUX.format("%@ B public key  ·  %@ B signature",
                                     algorithm.publicKeySize.formatted(), algorithm.signatureSize.formatted())
        for (label, style) in [(heading, UIFont.TextStyle.headline), (detail, .subheadline), (sizes, .caption1)] {
            label.font = .preferredFont(forTextStyle: style)
            label.adjustsFontForContentSizeCategory = true
            label.numberOfLines = 0
            label.textColor = label === sizes ? Lit.inkTertiary : Lit.inkSecondary
        }

        mark.contentMode = .scaleAspectFit
        let copy = UIStackView(arrangedSubviews: [heading, detail, sizes])
        copy.axis = .vertical
        copy.spacing = 3
        let row = UIStackView(arrangedSubviews: [copy, mark])
        row.isUserInteractionEnabled = false
        row.alignment = .center
        row.spacing = 12
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            mark.widthAnchor.constraint(equalToConstant: 24),
            mark.heightAnchor.constraint(equalTo: mark.widthAnchor)
        ])
        isAccessibilityElement = true
        accessibilityIdentifier = "nexus.key.\(algorithm.name)"
        accessibilityLabel = [title, detail.text, sizes.text].compactMap { $0 }.joined(separator: ". ")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func display(selected: Bool) {
        heading.textColor = selected ? Lit.lacquerText : Lit.ink
        mark.tintColor = selected ? Lit.lacquerRed : Lit.outline
        let symbol = selected ? "checkmark.circle.fill" : "circle"
        mark.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 20))
        backgroundColor = selected ? Lit.lacquerRed.withAlphaComponent(0.05) : .clear
        accessibilityTraits = selected ? [.button, .selected] : .button
    }
}

/// A selection is only a draft until the user taps the named action.
/// Address review and activation independently require current Taira admission.
final class NexusKeyPicker: UIViewController {
    enum Request {
        case preview
        case activate(NetworkAccount)
    }

    typealias Handler = @MainActor (NexusKeyAlgorithm, Request) async throws -> NetworkAccount
    private let current: NexusKeyAlgorithm
    private let networkId: NetworkId
    private let handler: Handler
    private let activated: (NetworkAccount) -> Void
    private var rows: [NexusKeyAlgorithm: NexusKeyOption] = [:]
    private let guidance = UILabel()
    private let action = UIButton(type: .system)
    /// The action's glass, tinted while it can be pressed.
    private let face = GlassView()
    private let close = UIButton(type: .system)
    private var busy = false
    private(set) var choice: NexusKeyAlgorithm
    private let admission: TairaKeyAdmission
    private var checking = false
    private var policyMessage: String?
    private var policyTask: Task<Void, Never>?
    private let status = UILabel()
    private let scroll = UIScrollView()

    init(current: NexusKeyAlgorithm, networkId: NetworkId, admission: TairaKeyAdmission = TairaKeyAdmission(),
         handler: @escaping Handler, activated: @escaping (NetworkAccount) -> Void) {
        self.current = current
        self.choice = current
        self.networkId = networkId
        self.admission = admission
        self.handler = handler
        self.activated = activated
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        LitSheetGlassView.lay(in: view)
        view.accessibilityIdentifier = "nexus.key.picker"
        let network = UILabel()
        network.text = NexusNetworkDetailViewController.networkLabel(for: networkId)
        network.textColor = Lit.inkSecondary
        network.font = .preferredFont(forTextStyle: .subheadline)
        let heading = UILabel()
        heading.text = WalletUX.text("Signing key")
        heading.font = UIFontMetrics(forTextStyle: .title2).scaledFont(for: .boldSystemFont(ofSize: 22))
        heading.textColor = Lit.ink
        heading.accessibilityTraits = .header
        for label in [network, heading, guidance] {
            label.adjustsFontForContentSizeCategory = true
            label.numberOfLines = 0
        }
        close.setImage(UIImage(systemName: "xmark.circle.fill", withConfiguration:
            UIImage.SymbolConfiguration(pointSize: 26)), for: .normal)
        close.tintColor = Lit.inkTertiary
        close.accessibilityLabel = WalletUX.text("Close")
        close.addAction(UIAction { [weak self] _ in self?.dismiss(animated: true) }, for: .touchUpInside)
        let titles = UIStackView(arrangedSubviews: [network, heading])
        titles.axis = .vertical
        titles.spacing = 3
        let header = UIStackView(arrangedSubviews: [titles, close])
        header.alignment = .center

        let list = UIStackView()
        list.axis = .vertical
        list.backgroundColor = Lit.milk
        list.layer.cornerRadius = Lit.sheetRadius
        list.layer.cornerCurve = .continuous
        list.clipsToBounds = true
        for algorithm in NexusKeyAlgorithm.allCases {
            if !rows.isEmpty {
                let rule = UIView()
                rule.backgroundColor = Lit.rule
                rule.heightAnchor.constraint(equalToConstant: 1).isActive = true
                list.addArrangedSubview(rule)
            }
            let row = NexusKeyOption(algorithm, current: algorithm == current)
            row.addAction(UIAction { [weak self] _ in self?.select(algorithm) }, for: .touchUpInside)
            rows[algorithm] = row
            list.addArrangedSubview(row)
        }

        guidance.textColor = Lit.inkSecondary
        guidance.font = .preferredFont(forTextStyle: .footnote)
        guidance.accessibilityIdentifier = "nexus.key.guidance"
        scroll.alwaysBounceVertical = true
        let content = UIStackView(arrangedSubviews: [header, guidance, list])
        content.axis = .vertical
        content.spacing = 14
        scroll.addSubview(content)
        face.shape = .rounded(Lit.controlRadius)
        face.plate.material = .glass
        action.accessibilityIdentifier = "nexus.key.apply"
        action.addAction(UIAction { [weak self] _ in self?.apply() }, for: .touchUpInside)
        view.addSubview(scroll)
        status.font = .preferredFont(forTextStyle: .footnote)
        status.numberOfLines = 0
        status.textAlignment = .center
        status.adjustsFontForContentSizeCategory = true
        status.accessibilityIdentifier = "nexus.key.policy"
        let footer = UIStackView(arrangedSubviews: [status, action])
        footer.axis = .vertical
        footer.spacing = 8
        view.addSubview(footer)
        for child in [scroll, content, footer] { child.translatesAutoresizingMaskIntoConstraints = false }
        let safe = view.safeAreaLayoutGuide
        let guide = scroll.contentLayoutGuide
        NSLayoutConstraint.activate([
            close.widthAnchor.constraint(equalToConstant: 44), close.heightAnchor.constraint(equalToConstant: 44),
            scroll.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: safe.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -8),
            content.topAnchor.constraint(equalTo: guide.topAnchor, constant: 20),
            content.bottomAnchor.constraint(equalTo: guide.bottomAnchor, constant: -12),
            content.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 20),
            content.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -20),
            content.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -40),
            footer.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 20),
            footer.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -20),
            footer.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -10),
            action.heightAnchor.constraint(greaterThanOrEqualToConstant: 54)
        ])
        render()
    }

    func select(_ algorithm: NexusKeyAlgorithm) {
        guard !busy, choice != algorithm else { return }
        policyTask?.cancel()
        policyMessage = nil
        checking = false
        choice = algorithm
        if networkId == .taira && !TairaSigningPolicy.baseline.allows(choice) && choice != current {
            checkPolicy()
        }
        render()
        UIAccessibility.post(notification: .announcement, argument: guidance.text)
    }

    private func checkPolicy() {
        let requested = choice
        checking = true
        policyMessage = nil
        render()
        policyTask = Task { [weak self, admission] in
            let failure: String?
            do {
                try await admission.require(requested)
                failure = nil
            } catch {
                failure = error.localizedDescription
            }
            guard let self, !Task.isCancelled, choice == requested else { return }
            checking = false
            policyMessage = failure
            render()
            UIAccessibility.post(notification: .announcement, argument: failure ?? action.configuration?.title)
        }
    }

    private func render() {
        isModalInPresentation = busy
        close.isEnabled = !busy
        for (algorithm, row) in rows {
            row.display(selected: algorithm == choice)
        }
        var notes = [String]()
        notes.append(WalletUX.text("Switching changes your address. Funds stay at the old one. To see them after recovery, select the original key type."))
        if !TairaSigningPolicy.baseline.allows(choice) {
            notes.append(networkId == .taira
                ? WalletUX.text("Iroha Connect needs Ed25519.")
                : WalletUX.text("Production support is unconfirmed. Iroha Connect needs Ed25519."))
        }
        guidance.text = notes.joined(separator: "\n")
        var button = UIButton.Configuration.filled()
        let isReady = !busy && !checking
        face.plate.stain = isReady ? Lit.lacquerRed : nil
        button.background.customView = face
        button.background.backgroundColor = .clear
        button.baseForegroundColor = isReady ? .white : Lit.inkSecondary
        status.isHidden = policyMessage == nil
        status.text = policyMessage
        status.textColor = Lit.lacquerText
        if checking {
            button.title = WalletUX.text("Checking Taira…")
        } else if policyMessage != nil {
            button.title = WalletUX.text("Check again")
        } else {
            button.title = choice == current ? WalletUX.text("Done") : WalletUX.format("Review %@", choice.name)
        }
        button.showsActivityIndicator = busy || checking
        button.titleAlignment = .center
        action.configuration = button
        action.isEnabled = isReady

        // The network message changes the height of the footer. Keep the
        // selected key and its sizes visible on smaller screens as well.
        if choice != current, viewIfLoaded?.window != nil, let row = rows[choice],
           !scroll.isDragging, !scroll.isDecelerating {
            view.layoutIfNeeded()
            let area = row.convert(row.bounds, to: scroll).insetBy(dx: 0, dy: -8)
            scroll.scrollRectToVisible(area, animated: false)
        }
    }

    private func apply() {
        guard !busy, !checking else { return }
        if policyMessage != nil { checkPolicy(); return }
        guard choice != current else { dismiss(animated: true); return }
        request(.preview)
    }

    private func request(_ request: Request) {
        guard !busy else { return }
        busy = true
        render()
        Task { [self] in
            do {
                let result = try await handler(choice, request)
                switch request {
                case .preview:
                    busy = false
                    render()
                    review(result)
                case .activate:
                    dismiss(animated: true) { [activated] in activated(result) }
                }
            } catch let failure as TairaKeyAdmission.Failure {
                busy = false
                policyMessage = failure.localizedDescription
                render()
                UIAccessibility.post(notification: .announcement, argument: policyMessage)
            } catch {
                busy = false
                render()
                let message: String
                switch error {
                case NexusKeyChangeError.pending:
                    message = WalletUX.text("Wait for pending transfers and faucet requests to finish, then try again.")
                default:
                    message = WalletUX.text("Check that this wallet is selected and its recovery phrase is available on this device.")
                }
                show(title: WalletUX.text("Key unavailable"), message: message)
            }
        }
    }

    private func review(_ candidate: NetworkAccount) {
        let summary = NexusAddressPresentation.summary(candidate.address)
        let message = summary + "\n\n" + (guidance.text ?? "")
        let title = WalletUX.format("New %@ address", choice.name)
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: WalletUX.text("Cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: WalletUX.format("Use %@", choice.name), style: .default) {
            [weak self] _ in self?.request(.activate(candidate))
        })
        present(alert, animated: true)
    }

    private func show(title: String, message: String) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: WalletUX.text("OK"), style: .default))
        present(alert, animated: true)
    }
}

enum NexusAddressPresentation {
    /// Only abbreviate the displayed text. Copy and Share retain every character.
    static func summary(_ address: String) -> String {
        guard address.count > 160 else { return address }
        return "\(address.prefix(18))…\(address.suffix(18))"
    }
}

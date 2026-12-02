// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

import BigInt
import IrohaCrypto
import RobinHood
import SoraUIKit
import UIKit

/// SORA2's Send form, as every entry opens it: Home, a token's page, Move, a scanned code.
enum Sora2SendForm {
    @MainActor
    static func make(selectedTokenId: String?,
                     selectedAddress: String?,
                     fiatService: FiatServiceProtocol?,
                     assetManager: AssetManagerProtocol?,
                     providerFactory: BalanceProviderFactory,
                     networkFacade: WalletNetworkOperationFactoryProtocol?,
                     assetsProvider: AssetProviderProtocol?,
                     qrEncoder: WalletQREncoderProtocol,
                     sharingFactory: AccountShareFactoryProtocol,
                     marketCapService: MarketCapServiceProtocol) -> InputAssetAmountViewController {
        let viewModel = InputAssetAmountViewModel(selectedTokenId: selectedTokenId,
                                                  selectedAddress: selectedAddress,
                                                  fiatService: fiatService,
                                                  assetManager: assetManager,
                                                  providerFactory: providerFactory,
                                                  networkFacade: networkFacade,
                                                  wireframe: InputAssetAmountWireframe(),
                                                  assetsProvider: assetsProvider,
                                                  qrEncoder: qrEncoder,
                                                  sharingFactory: sharingFactory,
                                                  marketCapService: marketCapService,
                                                  feeEstimate: { await FeeProvider().getFee(for: .outgoing) })
        let controller = InputAssetAmountViewController(viewModel: viewModel)
        viewModel.view = controller
        // The scene of the send's last screen is built while the form is filled in.
        SacredSendPipeline.shared.prepare()
        return controller
    }

    @MainActor
    static func present(_ form: InputAssetAmountViewController, from presenter: UIViewController?) {
        guard let presenter else { return }
        let navigation = UINavigationController(rootViewController: form)
        navigation.addCustomTransitioning()
        NexusSora2Presentation.present(form, from: presenter, navigation: navigation)
    }
}

/// Home's Send for a wallet that can send on more than one network: one card that opens at once, with the
/// networks as pills at its top. Choosing another swaps the form in place. There is no network to answer
/// for first and no network page to wait on.
@MainActor
final class WalletSendSheet {
    struct Network: Equatable {
        let account: NetworkAccount
        let option: SendNetworkOption
    }

    typealias Preflight = (UIViewController?, @escaping @MainActor () -> Void) -> Void

    let networks: [Network]
    private let makeSora2Form: @MainActor () -> InputAssetAmountViewController
    /// The network's page. It stays off screen: it runs the checks, the review and the send.
    private let makePage: @MainActor (NetworkAccount) -> NexusNetworkDetailViewController?
    private let preflight: Preflight
    private(set) var selected: NetworkId?
    private(set) weak var navigation: UINavigationController?
    private(set) weak var form: InputAssetAmountViewController?
    private(set) var page: NexusNetworkDetailViewController?
    private var isSwitching = false

    init(networks: [Network],
         makeSora2Form: @escaping @MainActor () -> InputAssetAmountViewController,
         makePage: @escaping @MainActor (NetworkAccount) -> NexusNetworkDetailViewController?,
         preflight: @escaping Preflight) {
        self.networks = networks
        self.makeSora2Form = makeSora2Form
        self.makePage = makePage
        self.preflight = preflight
    }

    /// The network the form opens on: the main one, unless it is known to hold nothing and another holds XOR.
    static func startingNetwork(main: NetworkId, networks: [NetworkId], balances: [NetworkId: Decimal]) -> NetworkId? {
        let first = networks.contains(main) ? main : networks.first
        guard let first, balances[first] == 0 else { return first }
        return networks.first { (balances[$0] ?? 0) > 0 } ?? first
    }

    func present(on network: NetworkId, from presenter: UIViewController) {
        // The presenter's card holds the sheet from here on (see `prepare`).
        withForm(for: network, over: presenter) { [self] form in
            let navigation = UINavigationController(rootViewController: form)
            navigation.addCustomTransitioning()
            NexusSora2Presentation.present(form, from: presenter, navigation: navigation)
            self.navigation = navigation
            page?.sendFlow?.attach(to: navigation)
        }
    }

    /// Another pill, or an address of another network taken there: the form is swapped in place. The amount
    /// stays, the recipient does not: no address is good on two networks.
    func select(_ network: NetworkId, recipient: String? = nil) {
        guard network != selected, !isSwitching, let navigation, navigation.topViewController === form else { return }
        isSwitching = true
        let amount = carriedAmount
        let old = form, oldPage = page
        withForm(for: network, over: navigation) { [self] form in
            isSwitching = false
            old?.onClosed = nil
            oldPage?.endHostedSend()
            page?.sendFlow?.attach(to: navigation)
            let swap = { navigation.setViewControllers([form], animated: false) }
            if navigation.view.window != nil, LitMotion.allowed {
                UIView.transition(with: navigation.view, duration: 0.24, options: [.transitionCrossDissolve], animations: swap)
            } else {
                swap()
            }
            form.loadViewIfNeeded()
            if let amount { carry(amount, to: form) }
            if let recipient { form.recipientCard.setText(recipient) }
        } cancelled: { [self] in
            isSwitching = false
        }
    }

    private var carriedAmount: Decimal? {
        guard let form else { return nil }
        // Only XOR is on every network.
        if let sora2 = form.viewModel as? InputAssetAmountViewModel, sora2.firstAssetId != WalletAssetId.xor.rawValue { return nil }
        let amount = form.viewModel.inputedFirstAmount
        return amount > 0 ? amount : nil
    }

    private func carry(_ amount: Decimal, to form: InputAssetAmountViewController) {
        (form.viewModel as? InputAssetAmountViewModel)?.set(amount: amount)
        (form.viewModel as? NexusInputAmountViewModel)?.set(amount: amount)
    }

    private func withForm(for network: NetworkId, over presenter: UIViewController,
                          ready: @escaping @MainActor (InputAssetAmountViewController) -> Void,
                          cancelled: (@MainActor () -> Void)? = nil) {
        guard network != .sora2 else {
            // SORA2 is opened only for an account whose keys are here, as everywhere else.
            cancelled?()
            preflight(presenter) { [self] in
                // The card may have been closed, or another pill chosen, while the keys were looked at.
                guard selected == nil || navigation?.topViewController === form else { return }
                let form = makeSora2Form()
                (form.viewModel as? InputAssetAmountViewModel)?.otherNetworkNote = { [weak self] in self?.note(for: $0, on: .sora2) }
                prepare(form, page: nil, network: network)
                ready(form)
            }
            return
        }
        guard let choice = networks.first(where: { $0.account.networkId == network }),
              let page = makePage(choice.account) else {
            cancelled?()
            return
        }
        let flow = page.hostSend { [weak self] in self?.close() }
        flow.recipientViewModel.otherNetworkNote = { [weak self] in self?.note(for: $0, on: network) }
        let form = flow.makeForm()
        prepare(form, page: page, network: network)
        ready(form)
    }

    private func prepare(_ form: InputAssetAmountViewController, page: NexusNetworkDetailViewController?, network: NetworkId) {
        self.page = page
        self.form = form
        selected = network
        form.networkPills.show(networks.map(\.option), selected: network)
        form.networkPills.onSelect = { [weak self] in self?.select($0) }
        // The form on screen keeps the sheet alive; closing it, however that is done, lets everything go.
        form.onClosed = { self.finish() }
    }

    private func note(for text: String, on network: NetworkId) -> SendRecipientNote? {
        guard let other = networks.first(where: {
            $0.account.networkId != network && Self.isAddress(text, on: $0.account.networkId)
        }) else { return nil }
        return SendRecipientNote(
            text: WalletUX.format("%@ address", other.option.title),
            actionTitle: WalletUX.format("Send on %@", other.option.title)) { [weak self] in
                self?.select(other.account.networkId, recipient: text)
            }
    }

    static func isAddress(_ text: String, on network: NetworkId) -> Bool {
        if network == .sora2 {
            return (try? SS58AddressFactory().accountId(fromAddress: text, type: SNAddressType(chain: .sora))) != nil
        }
        guard let configuration = NexusNetworkConfiguration.configuration(for: network) else { return false }
        return (try? configuration.validate(address: text)) != nil
    }

    private func close() {
        (navigation?.parent ?? navigation)?.dismiss(animated: false)
    }

    private func finish() {
        page?.endHostedSend()
        page = nil
        form?.onClosed = nil
        form = nil
    }
}

extension NexusExactDecimal {
    /// What is left of a balance after a fee, or nil when nothing is.
    static func remainder(of balance: String, after fee: String) -> String? {
        guard let balance = NexusExactDecimal(balance), let fee = NexusExactDecimal(fee) else { return nil }
        let scale = max(balance.scale, fee.scale)
        let left = balance.scaled(to: scale) - fee.scaled(to: scale)
        return left > 0 ? text(unscaled: left, scale: scale) : nil
    }

    /// Half of a balance, for asking what sending about this much costs. Nil when it is too small to halve.
    static func half(of balance: String) -> String? {
        guard let balance = NexusExactDecimal(balance) else { return nil }
        let half = balance.unscaled / 2
        return half > 0 ? text(unscaled: half, scale: balance.scale) : nil
    }

    private func scaled(to scale: Int) -> BigInt {
        unscaled * BigInt(10).power(scale - self.scale)
    }

    private static func text(unscaled: BigInt, scale: Int) -> String {
        let digits = String(unscaled)
        guard scale > 0 else { return digits }
        let padded = String(repeating: "0", count: max(0, scale + 1 - digits.count)) + digits
        let point = padded.index(padded.endIndex, offsetBy: -scale)
        var fraction = String(padded[point...])
        while fraction.hasSuffix("0") { fraction.removeLast() }
        let whole = String(padded[..<point])
        return fraction.isEmpty ? whole : whole + "." + fraction
    }
}

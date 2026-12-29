// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

import BigInt
import Foundation
import IrohaCrypto
import SSFUtils

struct HashiBridgeTokenOption: Equatable {
    let asset: HashiBridgeRegisteredAsset
    let symbol: String
    let name: String
    let icon: String?

    var assetId: String { asset.assetId }
    var precision: Int { asset.soraPrecision }
}

struct HashiBridgeOverview: Equatable {
    enum Status: Equatable {
        /// New transfers allowed.
        case open
        /// Read fine; new transfers off for these reasons. Claims and history stay.
        case paused([HashiBridgeAvailability.Reason])
        /// A read failed or the contracts do not match: nothing can continue.
        case unavailable
    }

    enum Ethereum: Equatable {
        case ready
        /// Every endpoint that answered is on a chain other than Ethereum mainnet.
        case wrongChain
        case unreachable
    }

    let status: Status
    let contractsVerified: Bool
    let ethereumAccount: EthereumAddress?
    /// False for a wallet imported from a raw seed or JSON: no Ethereum account.
    let hasPhrase: Bool
    let ethBalance: BigUInt?
    var ethereum: Ethereum = .ready
    /// The wallet's SORA key is behind a password in its derivation path (`///password`). The Ethereum key
    /// would come from the words alone, so the bridge gives such a wallet no Ethereum account.
    var passwordProtected = false

    /// New transfers need the bridge open, Ethereum mainnet answering and an Ethereum account.
    var allowsNewTransfers: Bool { status == .open && ethereum == .ready && ethereumAccount != nil }
}

struct HashiBridgeOutgoingQuote: Equatable {
    let option: HashiBridgeTokenOption
    let token: HashiBridgeToken
    let amount: BigUInt
    let ethAmount: BigUInt
    let recipient: EthereumAddress
    let ethereumAccount: EthereumAddress
    let soraFee: BigUInt
    let claimGasLimit: BigUInt
    let maxFeePerGas: BigUInt?
    let ethBalance: BigUInt?

    var claimCost: BigUInt? { maxFeePerGas.map { $0 * claimGasLimit } }
    /// The in-app account may not hold enough ETH to claim later (the SORA step is not blocked).
    var lowEthForClaim: Bool {
        guard let cost = claimCost, let ethBalance else { return false }
        return ethBalance < cost
    }
}

struct HashiBridgeIncomingQuote: Equatable {
    let option: HashiBridgeTokenOption
    let token: HashiBridgeToken
    let ethAmount: BigUInt
    let soraAmount: BigUInt
    let soraRecipient: String
    let soraAccountId: Data
    let ethereumAccount: EthereumAddress
    let approvals: [BigUInt]
    let gasLimit: BigUInt
    let maxFeePerGas: BigUInt
    let ethBalance: BigUInt

    var maximumGasCost: BigUInt { gasLimit * maxFeePerGas }
}

/// The owner's step on a transfer that spends ETH.
enum HashiBridgeProgressAction: String, Equatable {
    case none
    case claim
    case continueIncoming
    case speedUp
}

/// What an Ethereum step will cost at most, shown before the PIN.
///
/// The quote is also the owner's confirmation: the screen that showed it hands
/// it back after the PIN, and the service signs only while the transfer's
/// record is still the one the cost was read from (`revision`). So two screens
/// open on one transfer can never together spend more than either showed.
struct HashiBridgeActionQuote: Equatable {
    let action: HashiBridgeProgressAction
    let gasLimit: BigUInt
    let maxFeePerGas: BigUInt
    /// ETH that leaves with the transaction itself (an ETH deposit).
    let value: BigUInt
    let ethBalance: BigUInt
    /// The transfer the step belongs to.
    let transferId: UUID
    /// The save count of the transfer's record when the cost was read.
    let revision: Int
    /// The token approvals the step signs, in order (0 resets an allowance first): before a deposit,
    /// or the pending approval a speed-up signs again.
    var approvals: [BigUInt] = []
    /// The decimals of the token the approvals are in (what the sheet writes them with).
    var tokenDecimals: Int?
    /// A claim of an amount other than the transfer expected (SORA changed TBCD's denomination meanwhile):
    /// what the bridge approved, which is what the claim pays. The sheet says so.
    var approvedPayout: BigUInt?
    /// A speed-up: the attempts the pending transaction had when the cost was read.
    var attemptCount = 0
    /// A speed-up: those attempts' hashes. While they are the same the speed-up shown still stands,
    /// whatever watching saved meanwhile (an offer of the bytes, a refusal noted again).
    var attemptHashes: [String] = []

    var maximumGasCost: BigUInt { gasLimit * maxFeePerGas }
    var canPay: Bool { ethBalance >= value + maximumGasCost }
}

/// What the owner agreed to for a transfer's Ethereum steps: never more per
/// gas, and never more gas in total, than the sheet showed, and no token
/// approval the sheet did not list.
struct HashiBridgeSpendingLimit: Equatable {
    let maxFeePerGas: BigUInt
    var gas: BigUInt
    /// The approvals the sheet listed. Fewer may be signed (the allowance may have been set
    /// meanwhile); never another one.
    var approvals: [BigUInt] = []

    /// True when `needed` is what was shown, or its tail: shown approvals left out, none added.
    func allows(approvals needed: [BigUInt]) -> Bool {
        needed.count <= approvals.count && Array(approvals.suffix(needed.count)) == needed
    }
}

enum HashiBridgeActionPreview: Equatable {
    /// Nothing to pay: the payout is already on Ethereum (the transfer is now finished).
    case alreadyReceived(HashiBridgeTransfer)
    case quote(HashiBridgeActionQuote)
}

/// What the bridge screens use. Methods named `authorized…` sign: the UI
/// calls them only right after the owner's PIN or biometrics for that exact
/// action. `refresh` and `preview` never sign.
///
/// Several screens, each with a service object of its own, may show the same
/// transfer. What is in flight and what a confirmation may still spend is
/// therefore decided here and in the store, never by a screen.
protocol HashiBridgeServicing: AnyObject {
    var soraAccount: String { get }
    func overview() async -> HashiBridgeOverview
    func tokenOptions() async throws -> [HashiBridgeTokenOption]
    func resolve(_ option: HashiBridgeTokenOption) async throws -> HashiBridgeToken
    func soraBalance(_ option: HashiBridgeTokenOption) async throws -> BigUInt
    func ethereumBalance(_ token: HashiBridgeToken) async throws -> BigUInt?
    /// The most that can be bridged now: the balance less the fee the same asset must pay.
    func maximumAmount(option: HashiBridgeTokenOption, outgoing: Bool) async throws -> BigUInt
    func quoteOutgoing(option: HashiBridgeTokenOption, amount: BigUInt, recipient: EthereumAddress) async throws -> HashiBridgeOutgoingQuote
    func quoteIncoming(option: HashiBridgeTokenOption, ethAmount: BigUInt) async throws -> HashiBridgeIncomingQuote
    /// The gas cost of the transfer's next Ethereum step; an estimate that would revert throws.
    func preview(_ action: HashiBridgeProgressAction, of id: UUID) async throws -> HashiBridgeActionPreview
    func authorizedStartOutgoing(_ quote: HashiBridgeOutgoingQuote) async throws -> HashiBridgeTransfer
    func authorizedStartIncoming(_ quote: HashiBridgeIncomingQuote) async throws -> HashiBridgeTransfer
    /// The step the owner just confirmed, exactly as `quote` showed it. If the transfer's record
    /// moved since the quote was read, nothing is signed: the transfer comes back as it is when
    /// the very step was meanwhile confirmed elsewhere, otherwise `costChanged` asks again.
    func authorized(_ quote: HashiBridgeActionQuote) async throws -> HashiBridgeTransfer
    func refresh(_ id: UUID) async throws -> HashiBridgeTransfer
    func transfers() -> [HashiBridgeTransfer]
    /// An owner-authorized incoming sequence is still running in this app, whichever screen started it.
    func isRunning(_ id: UUID) -> Bool
}

extension HashiBridgeError {
    /// The bridge's own error for anything a bridge step can throw, so that
    /// every screen and every saved reason names the same cause.
    static func from(_ error: Error) -> HashiBridgeError? {
        if let error = error as? HashiBridgeError { return error }
        if let withheld = error as? HashiBridgeWithheldSubmission { return from(withheld.reason) }
        if case HashiBridgeEthereumKeys.Failure.passwordProtected = error { return .passwordWallet }
        if let error = error as? EthereumRPCError {
            switch error {
            case .wrongChain: return .wrongEthereumChain
            case .unavailable, .invalidResponse: return .ethereumUnavailable
            case let .reverted(reason): return .claimWouldRevert(reason)
            case let .rejected(_, message): return .claimWouldRevert(message)
            }
        }
        if case HashiBridgeStore.StoreError.duplicate = error { return .duplicateTransfer }
        if case HashiBridgeStore.StoreError.stale = error { return .nonceInUse }
        if case HashiBridgeStore.StoreError.unreadable = error { return .statusUnavailable }
        return nil
    }

    /// A stable code for a transfer record: the reason is put into words in
    /// the phone's language when it is shown, not when it is saved.
    static func recordCode(for error: Error) -> String {
        guard let error = from(error) else { return "unknown" }
        switch error {
        case .paused: return "paused"
        case .wrongEthereumChain: return "wrongEthereumChain"
        case .ethereumUnavailable: return "ethereumUnavailable"
        case .insufficientBalance: return "insufficientBalance"
        case .insufficientXorForFee: return "insufficientXorForFee"
        case .insufficientEthForGas: return "insufficientEthForGas"
        case .transferLimitReached: return "transferLimitReached"
        case .amountHasExcessDigits: return "amountHasExcessDigits"
        case let .dryRunFailed(reason): return "dryRunFailed:" + reason
        case .noEthereumAccount: return "noEthereumAccount"
        case .passwordWallet: return "passwordWallet"
        case .notRegistered, .notBridgeable: return "notRegistered"
        case .tokenNotAccepted: return "tokenNotAccepted"
        case .notEnoughLockedLiquidity, .bridgeLacksTokens: return "bridgeLacksTokens"
        case .allowanceChanged: return "allowanceChanged"
        case .costChanged: return "costChanged"
        case let .claimWouldRevert(reason): return "ethereumRefused:" + (reason ?? "revert")
        case .statusUnavailable, .contractMismatch, .rpcRejected, .malformedResponse: return "unreachable"
        default: return "unknown"
        }
    }
}

/// The live bridge: SORA through the app's node and extrinsic service,
/// Ethereum through public JSON-RPC, keys through `HashiBridgeEthereumKeys`.
final class HashiBridgeService: HashiBridgeServicing, @unchecked Sendable {
    let account: AccountItem
    var soraAccount: String { account.address }
    private let sora: HashiBridgeSoraReading
    private let submitter: HashiBridgeSoraSubmitting
    private let ethereum: EthereumRPCClient
    private let keys: HashiBridgeEthereumKeys
    private let store: HashiBridgeStore
    private let reports: HashiBridgeSignerReportFetching
    private let assetInfo: (String) -> (symbol: String, name: String, icon: String?)?
    /// Seconds between polls while an authorized sequence waits for its own transaction.
    private let pollInterval: TimeInterval
    private let lock = NSLock()
    private var registry: [HashiBridgeRegisteredAsset]?
    private var resolved: [String: HashiBridgeToken] = [:]
    /// What is in flight in this app, shared by every service object: the signing gate
    /// (every Ethereum signature goes through it one at a time, so no two read the same
    /// nonce), the running incoming sequences and the SORA transfers being prepared.
    private let activity: HashiBridgeActivity
    /// How long a refused broadcast is watched before its step may be signed again.
    private let refusedRelease: TimeInterval

    init(account: AccountItem, sora: HashiBridgeSoraReading, submitter: HashiBridgeSoraSubmitting,
         ethereum: EthereumRPCClient = EthereumRPCClient(), keys: HashiBridgeEthereumKeys = HashiBridgeEthereumKeys(),
         store: HashiBridgeStore, reports: HashiBridgeSignerReportFetching = HashiBridgeRemoteConfigReportFetcher(),
         pollInterval: TimeInterval = 6, activity: HashiBridgeActivity = .shared,
         refusedRelease: TimeInterval = HashiBridgeContract.refusedReleaseSeconds,
         assetInfo: @escaping (String) -> (symbol: String, name: String, icon: String?)?) {
        self.account = account
        self.sora = sora
        self.submitter = submitter
        self.ethereum = ethereum
        self.keys = keys
        self.store = store
        self.reports = reports
        self.pollInterval = pollInterval
        self.activity = activity
        self.refusedRelease = refusedRelease
        self.assetInfo = assetInfo
    }

    // MARK: Reads

    func availability() async throws -> HashiBridgeAvailability {
        let inputs = try await sora.availabilityInputs(reports: reports, now: Date())
        if inputs.specVersion > HashiBridgeContract.reviewedRecoverySpecVersion {
            // The 142 recovery rule still applies; a newer runtime needs it re-verified.
            Logger.shared.warning("HASHI availability: runtime \(inputs.specVersion) is newer than the reviewed 142 recovery rule")
        }
        return HashiBridgeAvailabilityRule.evaluate(inputs)
    }

    /// Fails closed: any read error, or contracts that are not the pinned ones.
    private func requireOpenForNewTransfers() async throws {
        try await sora.verifyContracts()
        guard try await availability().allowsNewTransfers else { throw HashiBridgeError.paused }
    }

    /// What must still hold before the bytes of an Ethereum → SORA step go to a node, the first time or again (a
    /// claim needs none of it: approved withdrawals stay claimable): the bridge takes new transfers on the pinned
    /// contracts, the token is registered as the transfer saved it, SORA still backs and credits what was
    /// confirmed, and for a deposit the allowance covers it. The same checks as before signing, so bytes signed
    /// while they held are not sent days later when they no longer do.
    private func requireStillAdmitted(_ transfer: HashiBridgeTransfer, intent: HashiBridgeEthereumSend.Intent) async throws {
        guard intent != .claim else { return }
        try await requireOpenForNewTransfers()
        let bridged = try await bridgedToken(of: transfer)
        let credited = BigUInt(transfer.amount) ?? 0
        try await incomingPrechecks(token: bridged, soraAmount: credited)
        // The credit must be the one confirmed: it goes through the precisions SORA registers the token with, and
        // TBCD's through SORA's denominator too, which can all change after the signature.
        let factor = try await denominationFactor(for: transfer.assetId)
        let now = try? HashiBridgeAmountRule.expectedSoraAmount(
            ethAmount: BigUInt(transfer.ethAmount) ?? 0, kind: bridged.kind, soraPrecision: bridged.asset.soraPrecision,
            ethDecimals: bridged.ethDecimals, factor: factor)
        guard now == credited else { throw HashiBridgeError.costChanged }
        guard intent == .deposit, !bridged.isNativeEther else { return }
        let owner = try EthereumAddress(string: transfer.ethereumAccount)
        guard try await allowance(of: bridged.token, owner: owner) >= (BigUInt(transfer.ethAmount) ?? 0) else {
            throw HashiBridgeError.allowanceChanged
        }
    }

    /// Nil when the step's bytes may go out now. Otherwise the transfer as it is held back: not sent, not
    /// failed, with the reason noted for its owner (a refusal already noted stays the note).
    private func heldBack(_ transfer: HashiBridgeTransfer, intent: HashiBridgeEthereumSend.Intent) async -> HashiBridgeTransfer? {
        do {
            try await requireStillAdmitted(transfer, intent: intent)
            return nil
        } catch {
            var held = transfer
            if !held.hasRefusalNote { held.error = HashiBridgeTransfer.holdPrefix + HashiBridgeError.recordCode(for: error) }
            return held
        }
    }

    func overview() async -> HashiBridgeOverview {
        var status = HashiBridgeOverview.Status.unavailable
        var verified = false
        do {
            try await sora.verifyContracts()
            verified = true
            let availability = try await availability()
            status = availability.allowsNewTransfers ? .open : .paused(availability.reasons)
        } catch {
            status = .unavailable
        }
        // No phrase is a fact about the wallet; a wallet that is busy or locked is not "no phrase".
        var address: EthereumAddress?
        var hasPhrase = true
        var passwordProtected = false
        do {
            // Derived from the wallet now, on every look (not from a cache, nor from an earlier look of
            // this screen): a wallet that is locked, switched or imported again without its phrase must
            // not show, or offer to copy, an account it cannot sign for.
            address = try keys.derivedAddress(for: account)
            hasPhrase = address != nil
        } catch HashiBridgeEthereumKeys.Failure.passwordProtected {
            // A fact about the wallet, like "no phrase": no Ethereum account, and the screen says why.
            address = nil
            passwordProtected = true
        } catch {
            // Not checked against the wallet now (busy, locked, read-only, another wallet selected):
            // no address is shown or offered, and no transfer starts. The next look tries again.
            address = nil
        }
        var balance: BigUInt?
        var chain = HashiBridgeOverview.Ethereum.ready
        do {
            if let address {
                balance = try await ethereum.balance(of: address)
            } else {
                _ = try await ethereum.chainId()
            }
        } catch EthereumRPCError.wrongChain {
            chain = .wrongChain
        } catch {
            chain = .unreachable
        }
        return HashiBridgeOverview(status: status, contractsVerified: verified, ethereumAccount: address,
                                   hasPhrase: hasPhrase, ethBalance: balance, ethereum: chain,
                                   passwordProtected: passwordProtected)
    }

    private func registeredAssets() async throws -> [HashiBridgeRegisteredAsset] {
        // An empty response must be retried against the node when the user asks to load again.
        if let cached = lock.withLock({ registry }), !cached.isEmpty { return cached }
        let assets = try await sora.registeredAssets()
        lock.withLock { registry = assets }
        return assets
    }

    func tokenOptions() async throws -> [HashiBridgeTokenOption] {
        try await registeredAssets().compactMap { asset in
            guard let info = assetInfo(asset.assetId) else { return nil }
            return HashiBridgeTokenOption(asset: asset, symbol: info.symbol, name: info.name, icon: info.icon)
        }
    }

    func resolve(_ option: HashiBridgeTokenOption) async throws -> HashiBridgeToken {
        if let cached = lock.withLock({ resolved[option.assetId] }) {
            guard cached.asset == option.asset else { throw HashiBridgeError.notRegistered }
            return cached
        }
        let matches = try await registeredAssets().filter { $0.assetId == option.assetId }
        guard matches == [option.asset] else { throw HashiBridgeError.notRegistered }
        return try await resolveRegistered(option.asset)
    }

    /// Refresh the registration and the ERC-20 mapping without relying on a prior quote.
    private func currentToken(assetId: String) async throws -> HashiBridgeToken {
        let fresh = try await sora.registeredAssets()
        lock.withLock {
            registry = fresh
            resolved.removeAll()
        }
        let matches = fresh.filter { $0.assetId == assetId }
        guard matches.count == 1, let asset = matches.first else { throw HashiBridgeError.notRegistered }
        return try await resolveRegistered(asset)
    }

    private func resolveRegistered(_ asset: HashiBridgeRegisteredAsset) async throws -> HashiBridgeToken {
        let token: HashiBridgeToken
        switch asset.kind {
        case .sidechain, .sidechainOwned:
            guard let address = asset.registryToken, let decimals = asset.registryDecimals else { throw HashiBridgeError.notBridgeable }
            token = HashiBridgeToken(asset: asset, token: address, ethDecimals: decimals)
        case .thischain:
            let assetId = try EthereumHex.data(asset.assetId, length: 32)
            let result = try await ethereum.ethCall(to: HashiBridgeContract.bridge, data: try HashiBridgeABI.sidechainTokensCall(assetId))
            let address = try EthereumABI.decodeAddress(result)
            guard !address.isZero else { throw HashiBridgeError.notBridgeable }
            let decimals = try EthereumABI.decodeUInt(try await ethereum.ethCall(to: address, data: try HashiBridgeABI.decimalsCall()))
            guard decimals <= 77 else { throw HashiBridgeError.notBridgeable }
            token = HashiBridgeToken(asset: asset, token: address, ethDecimals: Int(decimals))
        }
        guard !token.kind.isOwned || token.ethDecimals == asset.soraPrecision else { throw HashiBridgeError.notBridgeable }
        try lock.withLock {
            guard registry?.filter({ $0.assetId == asset.assetId }) == [asset] else { throw HashiBridgeError.notRegistered }
            resolved[asset.assetId] = token
        }
        return token
    }

    func soraBalance(_ option: HashiBridgeTokenOption) async throws -> BigUInt {
        try await sora.usableBalance(account: account.address, assetId: option.assetId)
    }

    func ethereumBalance(_ token: HashiBridgeToken) async throws -> BigUInt? {
        guard let address = try keys.address(for: account) else { return nil }
        return try await tokenBalance(token, of: address)
    }

    private func tokenBalance(_ token: HashiBridgeToken, of owner: EthereumAddress) async throws -> BigUInt {
        if token.isNativeEther { return try await ethereum.balance(of: owner) }
        return try EthereumABI.decodeUInt(try await ethereum.ethCall(to: token.token, data: try HashiBridgeABI.balanceOfCall(owner)))
    }

    private func currentFees() async throws -> HashiBridgeGasRule.Fees {
        async let base = ethereum.latestBaseFee()
        async let priority = ethereum.maxPriorityFeePerGas()
        return HashiBridgeGasRule.fees(baseFee: try await base, suggestedPriority: try await priority)
    }

    private func requireEthereumAccount() throws -> EthereumAddress {
        guard let address = try keys.address(for: account) else { throw HashiBridgeError.noEthereumAccount }
        return address
    }

    private func denominationFactor(for assetId: String) async throws -> BigUInt {
        guard assetId.lowercased() == HashiBridgeContract.tbcdAssetId else { return 1 }
        return HashiBridgeAmountRule.denominationFactor(assetId: assetId, denominator: try await sora.denominator())
    }

    func maximumAmount(option: HashiBridgeTokenOption, outgoing: Bool) async throws -> BigUInt {
        let token = try await resolve(option)
        if outgoing {
            var balance = try await soraBalance(option)
            if option.assetId == HashiBridgeContract.xorAssetId {
                // The fee does not depend on the amount: price a transfer of the whole balance.
                let fee = try await submitter.estimateFee(assetId: option.assetId, to: HashiBridgeContract.bridge, amount: balance)
                balance = balance > fee ? balance - fee : 0
            }
            return HashiBridgeAmountRule.maximumOutgoing(
                balance: balance, kind: token.kind, soraPrecision: option.precision, ethDecimals: token.ethDecimals,
                factor: try await denominationFactor(for: option.assetId))
        }
        let owner = try requireEthereumAccount()
        var balance = try await tokenBalance(token, of: owner)
        if token.isNativeEther {
            // The gas of the deposit as the node estimates it now, which is what the quote and the signing use
            // (the web's fixed figure only when the estimate cannot be had), and the fee per gas with room for
            // one block's rise: an amount Max wrote is not refused a moment later for a few wei of gas.
            var estimated = HashiBridgeContract.FallbackGas.sendEthToSidechain
            let fallbackReserve = HashiBridgeGasRule.gasLimit(estimate: estimated) * (try await currentFees().maxFeePerGas)
            if balance > fallbackReserve,
               let accountId = try? SS58AddressFactory().accountId(fromAddress: account.address, type: account.networkType),
               let live = try? await ethereum.estimateGas(from: owner, to: HashiBridgeContract.bridge, value: balance - fallbackReserve,
                                                          data: try HashiBridgeABI.sendEthCall(soraAccountId: accountId)) {
                estimated = max(estimated, live)
            }
            let reserve = HashiBridgeGasRule.gasLimit(estimate: estimated) * Self.withHeadroom(try await currentFees().maxFeePerGas)
            balance = balance > reserve ? balance - reserve : 0
        }
        return HashiBridgeAmountRule.maximumIncoming(
            balance: balance, kind: token.kind, soraPrecision: option.precision, ethDecimals: token.ethDecimals,
            factor: try await denominationFactor(for: option.assetId))
    }

    /// A fee per gas with room for the base fee's largest rise in one block (12.5 %).
    static func withHeadroom(_ maxFeePerGas: BigUInt) -> BigUInt { (maxFeePerGas * 1125 + 999) / 1000 }

    // MARK: Outgoing

    func quoteOutgoing(option: HashiBridgeTokenOption, amount: BigUInt, recipient: EthereumAddress) async throws -> HashiBridgeOutgoingQuote {
        let token = try await resolve(option)
        let ethereumAccount = try requireEthereumAccount()
        guard !recipient.isZero else { throw HashiBridgeError.invalidRecipient }
        try HashiBridgeAmountRule.validateOutgoing(amount, kind: token.kind, soraPrecision: option.precision,
                                                   ethDecimals: token.ethDecimals)
        // Said before the PIN, not after it: a transfer that was not sent may still go through.
        try await requireNoWithheldTransfer()
        let factor = try await denominationFactor(for: option.assetId)
        let ethAmount = HashiBridgeAmountRule.ethereumAmount(soraAmount: amount, kind: token.kind, soraPrecision: option.precision,
                                                             ethDecimals: token.ethDecimals, factor: factor)
        guard ethAmount <= HashiBridgeAmountRule.u256Max else { throw HashiBridgeError.amountNotRepresentable }
        let fee = try await submitter.estimateFee(assetId: option.assetId, to: recipient, amount: amount)
        let balance = try await soraBalance(option)
        guard amount <= balance else { throw HashiBridgeError.insufficientBalance }
        // The SORA fee is paid in XOR, on top of the amount when XOR itself is bridged.
        let isXor = option.assetId == HashiBridgeContract.xorAssetId
        let xorBalance = isXor ? balance : try await sora.usableBalance(account: account.address, assetId: HashiBridgeContract.xorAssetId)
        guard (isXor ? amount + fee : fee) <= xorBalance else { throw HashiBridgeError.insufficientXorForFee }
        try await outgoingPrechecks(token: token, amount: amount, ethAmount: ethAmount, recipient: recipient)
        let fees = try? await currentFees()
        let ethBalance = try? await ethereum.balance(of: ethereumAccount)
        return HashiBridgeOutgoingQuote(option: option, token: token, amount: amount, ethAmount: ethAmount, recipient: recipient,
                                        ethereumAccount: ethereumAccount, soraFee: fee,
                                        claimGasLimit: HashiBridgeClaimRule.fallbackGas(asset: token.asset),
                                        maxFeePerGas: fees?.maxFeePerGas, ethBalance: ethBalance)
    }

    /// Sidechain assets come out of SORA's locked liquidity and out of the
    /// Bridge's own balance on Ethereum; ETH can only be paid to an ordinary
    /// account; limited assets stop when the bridge's cap is used up.
    private func outgoingPrechecks(token: HashiBridgeToken, amount: BigUInt, ethAmount: BigUInt, recipient: EthereumAddress) async throws {
        if token.isNativeEther {
            guard try await ethereum.code(at: recipient).isEmpty else { throw HashiBridgeError.recipientIsContract }
        }
        if let limit = try await sora.transferLimit(assetId: token.assetId), limit.isExhausted {
            throw HashiBridgeError.transferLimitReached
        }
        guard token.kind == .sidechain else { return }
        guard try await sora.lockedAssets(token.assetId) >= amount else { throw HashiBridgeError.notEnoughLockedLiquidity }
        guard try await tokenBalance(token, of: HashiBridgeContract.bridge) >= ethAmount else { throw HashiBridgeError.bridgeLacksTokens }
    }

    func authorizedStartOutgoing(_ quote: HashiBridgeOutgoingQuote) async throws -> HashiBridgeTransfer {
        // One SORA transfer of an account is prepared at a time, whichever screen asks: two would
        // share the account's nonce.
        guard activity.beginOutgoing(account.address) else { throw HashiBridgeError.nonceInUse }
        defer { activity.endOutgoing(account.address) }
        // The claim on Ethereum is signed with this wallet's phrase: a cached address
        // without the phrase behind it (a wallet imported again from a raw seed) is not enough.
        guard try keys.derivedAddress(for: account) == quote.ethereumAccount else { throw HashiBridgeError.noEthereumAccount }
        try await requireOpenForNewTransfers()
        // Inside the per-account preparation above, so no two starts can both pass it.
        try await requireNoWithheldTransfer()
        try await outgoingPrechecks(token: quote.token, amount: quote.amount, ethAmount: quote.ethAmount, recipient: quote.recipient)
        // The fee is read again before anything is signed (preparing signs, and the node sees the signed
        // bytes for its fee and dry run): a fee above the one confirmed stops here, unsigned.
        guard try await submitter.estimateFee(assetId: quote.option.assetId, to: quote.recipient, amount: quote.amount) <= quote.soraFee else {
            throw HashiBridgeError.costChanged
        }
        // What Ethereum pays for this amount is read again (TBCD's denominator can change): a payout other than
        // the one confirmed stops here, unsigned.
        let current = try await currentToken(assetId: quote.option.assetId)
        guard current == quote.token, current.asset == quote.option.asset else { throw HashiBridgeError.tokenNotAccepted }
        try HashiBridgeAmountRule.validateOutgoing(quote.amount, kind: current.kind, soraPrecision: current.asset.soraPrecision,
                                                   ethDecimals: current.ethDecimals)
        let factor = try await denominationFactor(for: quote.option.assetId)
        guard quote.ethAmount <= HashiBridgeAmountRule.u256Max,
              HashiBridgeAmountRule.ethereumAmount(soraAmount: quote.amount, kind: quote.token.kind, soraPrecision: quote.option.precision,
                                                   ethDecimals: quote.token.ethDecimals, factor: factor) == quote.ethAmount else {
            throw HashiBridgeError.costChanged
        }
        var saved: HashiBridgeTransfer?
        let prepared: HashiBridgePreparedTransfer
        do {
            prepared = try await submitter.prepareAndDryRun(assetId: quote.option.assetId, to: quote.recipient,
                                                            amount: quote.amount) { hash, era in
                // Signed, and saved before any node sees the signed bytes (its fee query, its dry run): a kill or a
                // lost answer from here on leaves a record that is watched by its hash until its era ends, and no
                // other transfer of this account starts meanwhile (`requireNoWithheldTransfer`), so a second try
                // can never bridge the amount twice. A transfer that could not be found again after a restart (no
                // era), or whose hash this iPhone already tracks, never reaches the node at all.
                guard let era else { throw HashiBridgeError.statusUnavailable }
                var record = self.outgoingRecord(quote, hash: hash, era: era)
                record.error = "code:interrupted"
                saved = try self.store.put(record)
            }
        } catch let withheld as HashiBridgeWithheldSubmission {
            // Signed, refused by the dry run (or no answer from the node), not sent. The node has seen the signed
            // bytes, so they stay tracked by their hash until their era ends, like a transfer whose fee rose.
            if var transfer = saved {
                transfer.error = "code:" + HashiBridgeError.recordCode(for: withheld.reason)
                if (try? store.put(transfer)) == nil {
                    Logger.shared.warning("HASHI: the reason a signed transfer was not sent could not be saved")
                }
            }
            throw (HashiBridgeError.from(withheld.reason) as Error?) ?? withheld.reason
        } catch {
            // Before signing, or before the node saw anything (the record could not be saved): nothing to track.
            throw (HashiBridgeError.from(error) as Error?) ?? error
        }
        guard var transfer = saved else {
            prepared.discard()
            throw HashiBridgeError.statusUnavailable
        }
        // The SORA fee the owner confirmed is the most this transfer may pay: one that rose since the sheet
        // is not sent by the app. The node has seen these signed bytes (for the fee and the dry run), so they
        // are tracked by their hash until their era ends: should the node send them anyway the transfer is
        // followed, otherwise it ends as not included. Until then no other transfer of this account starts
        // (`requireNoWithheldTransfer`), so the amount can never be bridged twice.
        let feeRose = prepared.fee > quote.soraFee
        // Not sent yet either way: the record stays withheld ("interrupted") until the node answers the submission,
        // so a kill from here on leaves a transfer that blocks a second one until its era ends.
        if feeRose { transfer.error = "code:costChanged" }
        do {
            transfer = try store.put(transfer)
        } catch {
            // Still on the disk as signed and not sent: watched, and not sent now.
            prepared.discard()
            throw (HashiBridgeError.from(error) as Error?) ?? error
        }
        if feeRose {
            prepared.discard()
            throw HashiBridgeError.costChanged
        }
        // From here the transfer may be on its way: what follows only notes the node's answer.
        switch await submitter.submit(prepared) {
        case .notSent:
            // Not handed over by the app. The node saw these bytes for the fee and the dry run all the same, so
            // this is no proof that they cannot enter a block: watched until the era ends, like the cases above.
            transfer.error = "code:notSent"
            if let noted = try? store.put(transfer) { transfer = noted }
        case .sent:
            transfer.error = nil
            if let accepted = try? store.put(try HashiBridgeStateMachine.apply(.soraAccepted, to: transfer)) { transfer = accepted }
        case .unknown:
            // The node may hold it: it is looked for by its hash until its era ends, as "Submitted".
            transfer.error = nil
            if let noted = try? store.put(transfer) { transfer = noted }
        }
        return transfer
    }

    /// The record of an outgoing transfer signed as `quote` showed it, before anything is sent.
    private func outgoingRecord(_ quote: HashiBridgeOutgoingQuote, hash: String, era: HashiBridgeEra) -> HashiBridgeTransfer {
        let now = Date()
        return HashiBridgeTransfer(
            id: UUID(), direction: .outgoing, soraAccount: account.address, assetId: quote.option.assetId,
            symbol: quote.option.symbol, assetKind: quote.token.kind, amount: String(quote.amount),
            ethAmount: String(quote.ethAmount), ethToken: quote.token.token.checksummed, recipient: quote.recipient.checksummed,
            ethereumAccount: quote.ethereumAccount.checksummed, soraTxHash: hash, state: .soraSubmitted,
            soraEraStart: era.start, soraEraEnd: era.endExclusive, soraScanNext: era.start,
            soraPrecision: quote.option.precision, ethDecimals: quote.token.ethDecimals, createdAt: now, updatedAt: now
        )
    }

    /// A transfer of this account that the app signed but did not send (`isWithheld`) can still enter a block
    /// until its era ends, should a node send it anyway. Another transfer started meanwhile could then bridge
    /// the amount twice (the owner, told the cost went up, confirms again; the node gives the new one the next
    /// nonce). So nothing starts until each such transfer, looked at again now, can no longer go through: not
    /// included by the end of its era (failed), or in a block (an ordinary transfer, in the history). A read
    /// that fails refuses too.
    private func requireNoWithheldTransfer() async throws {
        for transfer in try store.transfers(account: account.address) where transfer.isWithheld {
            if try await refresh(transfer.id).isWithheld { throw HashiBridgeError.withheldTransferPending }
        }
    }

    func authorized(_ quote: HashiBridgeActionQuote) async throws -> HashiBridgeTransfer {
        switch quote.action {
        case .none: throw HashiBridgeError.cancelled
        case .claim: return try await claim(quote)
        case .continueIncoming: return try await continueIncoming(quote)
        case .speedUp: return try await speedUp(quote)
        }
    }

    /// Where a transfer stands against the quote a screen confirmed.
    private enum Standing {
        /// The record is the one the cost was read from: the step may be signed.
        case asQuoted(HashiBridgeTransfer)
        /// The record moved on because this very step was confirmed elsewhere (or the transfer
        /// ended): there is nothing left to sign, and the transfer is shown as it is.
        case settled(HashiBridgeTransfer)
    }

    /// Reads the record again and compares it with `quote`. A record that moved for any other
    /// reason (a speed-up, a broadcast, a new status) means the cost shown may no longer hold:
    /// `costChanged`, and the owner looks at it again.
    private func standing(of quote: HashiBridgeActionQuote) throws -> Standing {
        let current = try load(quote.transferId)
        if current.revision == quote.revision { return .asQuoted(current) }
        let settled: Bool
        switch quote.action {
        case .none:
            settled = true
        case .claim:
            settled = current.state.isTerminal || current.state == .claimSubmitted
        case .continueIncoming:
            settled = current.state != .approveSubmitted || current.activeSend != nil || isRunning(current.id)
        case .speedUp:
            // Done elsewhere when the pending transaction has more attempts than when the cost was read
            // (whatever fee that attempt paid), or when it is pending no more.
            let attempts = current.activeSend?.attempts.count
            settled = current.state.isTerminal || attempts.map { $0 > quote.attemptCount } ?? true
            // Moved by watching only (an offer of its bytes, a refusal noted again): the very transaction
            // with the very attempts the cost was read for, so the speed-up shown still stands.
            if !settled, !quote.attemptHashes.isEmpty, current.activeSend?.hashes == quote.attemptHashes {
                return .asQuoted(current)
            }
        }
        guard settled else { throw HashiBridgeError.costChanged }
        return .settled(current)
    }

    /// Saves a watched change; when another screen saved first, theirs stands.
    private func saveOrReload(_ next: HashiBridgeTransfer) throws -> HashiBridgeTransfer {
        do {
            return try store.put(next)
        } catch HashiBridgeStore.StoreError.stale {
            return try load(next.id)
        }
    }

    private func claim(_ quote: HashiBridgeActionQuote) async throws -> HashiBridgeTransfer {
        guard case let .asQuoted(transfer) = try standing(of: quote) else { return try load(quote.transferId) }
        guard transfer.direction == .outgoing, transfer.state == .readyToClaim,
              HashiBridgeResumePolicy.maySignAgain(transfer.ethereumSends.last(where: { $0.intent == .claim })) else {
            throw HashiBridgeError.nonceInUse
        }
        // Claims need no peers: allowed while new transfers are paused, but
        // only against the pinned contracts.
        try await sora.verifyContracts()
        try await requireClaimable(transfer)
        let (plan, signer, approved) = try await claimPlan(for: transfer)
        // The payout the sheet showed is the one signed for.
        guard approved == (quote.approvedPayout ?? BigUInt(transfer.ethAmount) ?? 0) else { throw HashiBridgeError.costChanged }
        if let received = try await receivedAlready(transfer, contract: plan.contract) { return received }
        let estimate = try await estimate(from: signer, to: plan.contract, value: 0, data: plan.calldata)
        do {
            return try await signAndBroadcast(transfer: transfer, intent: .claim, to: plan.contract, value: 0, data: plan.calldata,
                                              estimate: estimate, signer: signer,
                                              limit: HashiBridgeSpendingLimit(maxFeePerGas: quote.maxFeePerGas, gas: quote.gasLimit)).transfer
        } catch is RecordMoved {
            // Another confirmation got to the signing gate first. If it was this very claim, there
            // is nothing more to do; anything else is looked at again by the owner.
            guard case let .settled(current) = try standing(of: quote) else { throw HashiBridgeError.costChanged }
            return current
        }
    }

    /// The record was saved by someone else between a step's checks and its turn at the signing gate.
    private struct RecordMoved: Error {}

    /// Whether the bridge's contract has paid this withdrawal. `finalized`: as of the last block Ethereum has
    /// finalized, which is the only answer that may end a transfer (one node's `latest` can be undone).
    private func isUsed(_ transfer: HashiBridgeTransfer, contract: EthereumAddress, finalized: Bool = false) async throws -> Bool {
        let txHash = try EthereumHex.data(transfer.requestHash ?? "", length: 32)
        return try EthereumABI.decodeBool(try await ethereum.ethCall(to: contract, data: try HashiBridgeABI.usedCall(txHash),
                                                                    finalized: finalized))
    }

    /// Before a claim is priced or signed: nil when the withdrawal is unpaid. Paid in a finalized block, the
    /// transfer is finished ("already received"). Paid in a block that is not final yet, nothing is signed (it
    /// would revert) and nothing is closed (`payoutNotFinal`): the claim stays there to be looked at again.
    private func receivedAlready(_ transfer: HashiBridgeTransfer, contract: EthereumAddress) async throws -> HashiBridgeTransfer? {
        guard try await isUsed(transfer, contract: contract) else { return nil }
        guard try await isUsed(transfer, contract: contract, finalized: true) else { throw HashiBridgeError.payoutNotFinal }
        return try saveOrReload(try HashiBridgeStateMachine.apply(.alreadyReceived, to: transfer))
    }

    /// A withdrawal the bridge froze, or marked broken, is not received until that is lifted: neither the note
    /// saved with the transfer nor the request as SORA has it now may say so.
    private func requireClaimable(_ transfer: HashiBridgeTransfer) async throws {
        var status = transfer.bridgeStatus.flatMap { HashiBridgeRequestStatus(rawValue: $0) }
        if let hex = transfer.requestHash, let state = try await sora.requestState(try EthereumHex.data(hex, length: 32)) {
            status = state.status
        }
        if status == .frozen || status == .broken { throw HashiBridgeError.requestOnHold(broken: status == .broken) }
    }

    /// `eth_estimateGas`; a revert is the contract's refusal and stops the step before anything is signed.
    private func estimate(from signer: EthereumAddress, to: EthereumAddress, value: BigUInt, data: Data) async throws -> BigUInt {
        do {
            return try await ethereum.estimateGas(from: signer, to: to, value: value, data: data)
        } catch let EthereumRPCError.reverted(reason) {
            throw HashiBridgeError.claimWouldRevert(reason)
        }
    }

    /// The claim's call, its signer, and the amount the bridge approved (what the claim pays).
    ///
    /// The approved amount must be the one the transfer expected. One exception: TBCD, whose Ethereum amount
    /// goes through SORA's denominator. If that changed between the confirmation and SORA's approval, the approved
    /// amount is the only one the contract will ever pay for this request, so it is taken (refusing it would
    /// strand the withdrawal for good) and handed back for the sheet to show before the PIN.
    private func claimPlan(for transfer: HashiBridgeTransfer) async throws -> (HashiBridgeClaimRule.Plan, EthereumAddress, BigUInt) {
        guard let requestHex = transfer.requestHash, let requestHash = try? EthereumHex.data(requestHex, length: 32),
              let request = try await sora.approvedRequest(requestHash) else {
            throw HashiBridgeError.statusUnavailable
        }
        let recipient = try EthereumAddress(string: transfer.recipient)
        if transfer.ethToken == EthereumAddress.zero.checksummed {
            guard try await ethereum.code(at: recipient).isEmpty else { throw HashiBridgeError.recipientIsContract }
        }
        let registered = try await registeredAssets().first { $0.assetId == transfer.assetId }
        var expectedAmount = BigUInt(transfer.ethAmount) ?? 0
        if transfer.assetId.lowercased() == HashiBridgeContract.tbcdAssetId, !request.amount.isZero {
            expectedAmount = request.amount
        }
        let expectation = HashiBridgeClaimRule.Expectation(
            requestHash: requestHash, assetId: try EthereumHex.data(transfer.assetId, length: 32),
            registeredToken: registered?.registryToken, ethereumAmount: expectedAmount, recipient: recipient
        )
        let plan = try HashiBridgeClaimRule.plan(for: request, expecting: expectation)
        let signer = try requireEthereumAccount()
        guard signer.checksummed == transfer.ethereumAccount else { throw HashiBridgeError.noEthereumAccount }
        return (plan, signer, request.amount)
    }

    // MARK: Incoming

    func quoteIncoming(option: HashiBridgeTokenOption, ethAmount: BigUInt) async throws -> HashiBridgeIncomingQuote {
        let token = try await resolve(option)
        let ethereumAccount = try requireEthereumAccount()
        guard !ethAmount.isZero else { throw HashiBridgeError.invalidAmount }
        let factor = try await denominationFactor(for: option.assetId)
        let soraAmount = try HashiBridgeAmountRule.expectedSoraAmount(ethAmount: ethAmount, kind: token.kind, soraPrecision: option.precision,
                                                                       ethDecimals: token.ethDecimals, factor: factor)
        try await incomingPrechecks(token: token, soraAmount: soraAmount)
        let balance = try await tokenBalance(token, of: ethereumAccount)
        guard ethAmount <= balance else { throw HashiBridgeError.insufficientBalance }
        let approvals = token.isNativeEther ? [] : HashiBridgeApprovalRule.approvals(
            currentAllowance: try await allowance(of: token.token, owner: ethereumAccount), amount: ethAmount)
        let accountId = try SS58AddressFactory().accountId(fromAddress: account.address, type: account.networkType)
        let value = token.isNativeEther ? ethAmount : 0
        let fees = try await currentFees()
        let ethBalance = try await ethereum.balance(of: ethereumAccount)
        var gasLimit = try await approvalsGas(approvals, token: token.token, owner: ethereumAccount)
        if approvals.isEmpty, ethBalance > value {
            // Nothing to approve: the deposit itself can be estimated now, and a refusal is known before the PIN.
            gasLimit += HashiBridgeGasRule.gasLimit(estimate: try await estimate(
                from: ethereumAccount, to: HashiBridgeContract.bridge, value: value,
                data: try depositCall(token: token.token, amount: ethAmount, accountId: accountId)))
        } else {
            gasLimit += Self.depositGasBound(isEther: token.isNativeEther)
        }
        guard ethBalance >= value + gasLimit * fees.maxFeePerGas else { throw HashiBridgeError.insufficientEthForGas }
        return HashiBridgeIncomingQuote(option: option, token: token, ethAmount: ethAmount, soraAmount: soraAmount,
                                        soraRecipient: account.address, soraAccountId: accountId, ethereumAccount: ethereumAccount,
                                        approvals: approvals, gasLimit: gasLimit, maxFeePerGas: fees.maxFeePerGas, ethBalance: ethBalance)
    }

    /// The gas shown for the approvals: the first one estimated now (a second, after approve(0),
    /// cannot be estimated before the first is mined), never below the web's fallback.
    private func approvalsGas(_ approvals: [BigUInt], token: EthereumAddress, owner: EthereumAddress) async throws -> BigUInt {
        guard let first = approvals.first else { return 0 }
        let estimated = try await estimate(from: owner, to: token, value: 0,
                                           data: try HashiBridgeABI.approveCall(spender: HashiBridgeContract.bridge, amount: first))
        return BigUInt(approvals.count) * HashiBridgeGasRule.gasLimit(estimate: max(estimated, HashiBridgeContract.FallbackGas.approve))
    }

    /// A deposit that cannot be estimated before its approval is mined: twice the web's
    /// fallback, so what is shown is an upper bound (the real estimate is checked against it).
    static func depositGasBound(isEther: Bool) -> BigUInt {
        HashiBridgeGasRule.gasLimit(estimate: 2 * (isEther ? HashiBridgeContract.FallbackGas.sendEthToSidechain
                                                            : HashiBridgeContract.FallbackGas.sendERC20ToSidechain))
    }

    private func allowance(of token: EthereumAddress, owner: EthereumAddress) async throws -> BigUInt {
        try EthereumABI.decodeUInt(try await ethereum.ethCall(
            to: token, data: try HashiBridgeABI.allowanceCall(owner: owner, spender: HashiBridgeContract.bridge)))
    }

    private func depositCall(token: EthereumAddress, amount: BigUInt, accountId: Data) throws -> Data {
        token.isZero ? try HashiBridgeABI.sendEthCall(soraAccountId: accountId)
            : try HashiBridgeABI.sendERC20Call(soraAccountId: accountId, amount: amount, token: token)
    }

    /// Owned assets unlock on SORA (locked liquidity must cover the credit);
    /// Sidechain tokens must be accepted by the Bridge; Thischain ERC-20s must map back to the asset.
    private func incomingPrechecks(token: HashiBridgeToken, soraAmount: BigUInt) async throws {
        if token.kind.isOwned {
            guard try await sora.lockedAssets(token.assetId) >= soraAmount else { throw HashiBridgeError.notEnoughLockedLiquidity }
        }
        switch token.kind {
        case .sidechain where !token.isNativeEther:
            let accepted = try EthereumABI.decodeBool(try await ethereum.ethCall(to: HashiBridgeContract.bridge,
                                                                                data: try HashiBridgeABI.acceptedEthTokensCall(token.token)))
            guard accepted else { throw HashiBridgeError.tokenNotAccepted }
        case .thischain:
            let mapped = try await ethereum.ethCall(to: HashiBridgeContract.bridge, data: try HashiBridgeABI.sidechainTokensByAddressCall(token.token))
            guard mapped.count >= 32, EthereumHex.string(Data(mapped.prefix(32))) == token.assetId else {
                throw HashiBridgeError.tokenNotAccepted
            }
        default:
            break
        }
    }

    func authorizedStartIncoming(_ quote: HashiBridgeIncomingQuote) async throws -> HashiBridgeTransfer {
        try await requireOpenForNewTransfers()
        try await incomingPrechecks(token: quote.token, soraAmount: quote.soraAmount)
        let now = Date()
        var transfer = HashiBridgeTransfer(
            id: UUID(), direction: .incoming, soraAccount: account.address, assetId: quote.option.assetId,
            symbol: quote.option.symbol, assetKind: quote.token.kind, amount: String(quote.soraAmount),
            ethAmount: String(quote.ethAmount), ethToken: quote.token.token.checksummed, recipient: quote.soraRecipient,
            ethereumAccount: quote.ethereumAccount.checksummed, state: .approveSubmitted,
            pendingApprovals: quote.approvals.map { String($0) }, soraPrecision: quote.option.precision,
            ethDecimals: quote.token.ethDecimals, createdAt: now, updatedAt: now
        )
        transfer = try store.put(transfer)
        startRun(transfer, limit: HashiBridgeSpendingLimit(maxFeePerGas: quote.maxFeePerGas, gas: quote.gasLimit,
                                                           approvals: quote.approvals))
        return transfer
    }

    private func continueIncoming(_ quote: HashiBridgeActionQuote) async throws -> HashiBridgeTransfer {
        guard case let .asQuoted(transfer) = try standing(of: quote) else { return try load(quote.transferId) }
        guard transfer.direction == .incoming, transfer.state == .approveSubmitted, transfer.activeSend == nil else {
            throw HashiBridgeError.nonceInUse
        }
        // Already running (confirmed on another screen): nothing more to start.
        if isRunning(transfer.id) { return transfer }
        try await requireOpenForNewTransfers()
        // The record is read once more: the pause check above took a while.
        guard case let .asQuoted(current) = try standing(of: quote) else { return try load(quote.transferId) }
        startRun(current, limit: HashiBridgeSpendingLimit(maxFeePerGas: quote.maxFeePerGas, gas: quote.gasLimit,
                                                          approvals: quote.approvals))
        return try load(quote.transferId)
    }

    func isRunning(_ id: UUID) -> Bool { activity.isRunning(id) }

    /// Runs the authorized approvals and deposit in this session, within `limit`. A failure is
    /// written on the transfer; what was not sent waits for the owner again. One sequence per
    /// transfer in the whole app: a second start while one runs does nothing.
    private func startRun(_ transfer: HashiBridgeTransfer, limit: HashiBridgeSpendingLimit) {
        let id = transfer.id
        // Registered before the run can end, and removed only by this run.
        guard let token = activity.beginRun(id) else { return }
        // The run holds the service: it goes on when the screen that started it is closed.
        Task {
            do {
                _ = try await self.runIncoming(try self.load(id), from: transfer.revision, limit: limit)
            } catch {
                if var latest = try? self.load(id), !latest.state.isTerminal {
                    latest.error = "code:" + (error is RecordMoved ? "costChanged" : HashiBridgeError.recordCode(for: error))
                    latest.updatedAt = Date()
                    _ = try? self.store.put(latest)
                }
            }
            self.activity.endRun(id, token: token)
        }
    }

    /// The owner-authorized sequence: each approval, confirmed, then the deposit.
    /// `revision`: the record the owner confirmed; a record that moved before the run began is not signed for.
    private func runIncoming(_ start: HashiBridgeTransfer, from revision: Int,
                             limit: HashiBridgeSpendingLimit) async throws -> HashiBridgeTransfer {
        var transfer = start
        var limit = limit
        guard transfer.revision == revision else { throw HashiBridgeError.costChanged }
        guard transfer.state == .approveSubmitted, transfer.activeSend == nil else { return transfer }
        let signer = try requireEthereumAccount()
        guard signer.checksummed == transfer.ethereumAccount else { throw HashiBridgeError.noEthereumAccount }
        let token = try EthereumAddress(string: transfer.ethToken)
        let amount = BigUInt(transfer.ethAmount) ?? 0
        guard !amount.isZero else { throw HashiBridgeError.invalidAmount }
        let isEther = token.isZero
        if !isEther {
            // The approvals still needed come from the allowance as it is now, not as it was quoted. One
            // the sheet did not list (the allowance moved meanwhile) is never signed: the owner looks again.
            let current = HashiBridgeApprovalRule.approvals(currentAllowance: try await allowance(of: token, owner: signer), amount: amount)
            guard limit.allows(approvals: current) else { throw HashiBridgeError.allowanceChanged }
            let needed = current.map { String($0) }
            if needed != transfer.pendingApprovals {
                transfer.pendingApprovals = needed
                do {
                    transfer = try store.put(transfer)
                } catch HashiBridgeStore.StoreError.stale {
                    // Another screen saved this transfer meanwhile: what was confirmed is looked at again.
                    throw HashiBridgeError.costChanged
                }
            }
        }
        while transfer.state == .approveSubmitted, let next = transfer.pendingApprovals.first.flatMap({ BigUInt($0) }) {
            // Before each approval, not only before the deposit: an earlier approval can take minutes, and SORA
            // may have paused the bridge or changed the token's registration meanwhile. No gas is spent on an
            // allowance for a deposit that would then not be made.
            try await requireStillAdmitted(transfer, intent: next.isZero ? .approveZero : .approve)
            let data = try HashiBridgeABI.approveCall(spender: HashiBridgeContract.bridge, amount: next)
            let estimate = try await estimate(from: signer, to: token, value: 0, data: data)
            let sent = try await signAndBroadcast(transfer: transfer, intent: next.isZero ? .approveZero : .approve, to: token,
                                                  value: 0, data: data, estimate: estimate, signer: signer, limit: limit)
            limit.gas = limit.gas > sent.gasLimit ? limit.gas - sent.gasLimit : 0
            transfer = try await waitForActiveSend(sent.transfer)
            guard transfer.activeSend == nil, transfer.state == .approveSubmitted else { return transfer }
            try await waitForAllowance(next, of: token, owner: signer)
        }
        guard transfer.state == .approveSubmitted else { return transfer }
        // Minutes may have passed since the PIN: the bridge must still take new transfers, the token, SORA's
        // backing and the credit must still be right, and the allowance (read again) must cover the deposit.
        try await requireStillAdmitted(transfer, intent: .deposit)
        let accountId = try SS58AddressFactory().accountId(fromAddress: account.address, type: account.networkType)
        let data = try depositCall(token: token, amount: amount, accountId: accountId)
        let value = isEther ? amount : 0
        let estimate = try await estimate(from: signer, to: HashiBridgeContract.bridge, value: value, data: data)
        return try await signAndBroadcast(transfer: transfer, intent: .deposit, to: HashiBridgeContract.bridge, value: value,
                                          data: data, estimate: estimate, signer: signer, limit: limit).transfer
    }

    /// The token a saved transfer moves, as the bridge resolves it now; it must still be the saved one.
    private func bridgedToken(of transfer: HashiBridgeTransfer) async throws -> HashiBridgeToken {
        let token = try await currentToken(assetId: transfer.assetId)
        guard token.token.checksummed == transfer.ethToken, token.kind == transfer.assetKind,
              transfer.soraPrecision.map({ $0 == token.asset.soraPrecision }) ?? true,
              transfer.ethDecimals.map({ $0 == token.ethDecimals }) ?? true else {
            throw HashiBridgeError.tokenNotAccepted
        }
        return token
    }

    /// An approval that is mined is not yet known to every node that answers: one a block behind still gives the
    /// allowance before it. It is read a few times, so that the next step is not refused for that. Only a wait:
    /// the step's own checks read the allowance again and decide.
    private func waitForAllowance(_ approved: BigUInt, of token: EthereumAddress, owner: EthereumAddress) async throws {
        for _ in 0..<5 {
            if let now = try? await allowance(of: token, owner: owner), approved.isZero ? now.isZero : now >= approved { return }
            try await Task.sleep(nanoseconds: UInt64(pollInterval * 1_000_000_000))
        }
    }

    private func waitForActiveSend(_ start: HashiBridgeTransfer, timeout: TimeInterval = 900) async throws -> HashiBridgeTransfer {
        var transfer = start
        let deadline = Date().addingTimeInterval(timeout)
        while transfer.activeSend != nil, Date() < deadline {
            try await Task.sleep(nanoseconds: UInt64(pollInterval * 1_000_000_000))
            transfer = try await refresh(transfer.id)
        }
        return transfer
    }

    // MARK: Ethereum sends

    /// Signs one intent at the next free nonce, saves the signed bytes, then broadcasts them.
    ///
    /// Never more than the owner saw: the estimate must fit what is left of `limit`, and the fee
    /// per gas is capped at it. All of it happens at the signing gate, one signature at a time
    /// for the whole app, where the record is read again first: if anyone saved it since
    /// `transfer` was read (another screen's confirmation, a speed-up, a new status), nothing
    /// is signed and `RecordMoved` is thrown.
    private func signAndBroadcast(transfer: HashiBridgeTransfer, intent: HashiBridgeEthereumSend.Intent, to: EthereumAddress,
                                  value: BigUInt, data: Data, estimate: BigUInt, signer: EthereumAddress,
                                  limit: HashiBridgeSpendingLimit) async throws -> (transfer: HashiBridgeTransfer, gasLimit: BigUInt) {
        guard estimate <= limit.gas else { throw HashiBridgeError.costChanged }
        let gasLimit = min(HashiBridgeGasRule.gasLimit(estimate: estimate), limit.gas)
        let sent = try await activity.signingGate.run {
            guard try self.load(transfer.id).revision == transfer.revision else { throw RecordMoved() }
            return try await self.signAndBroadcastSerially(transfer: transfer, intent: intent, to: to, value: value, data: data,
                                                           gasLimit: gasLimit, maxFeePerGas: limit.maxFeePerGas, signer: signer)
        }
        return (sent, gasLimit)
    }

    /// The next nonce: the lowest one from the node's pending count on that no transaction of
    /// ours holds. Called at the signing gate only.
    ///
    /// Two SORA accounts made from the same phrase share this Ethereum account and its nonces,
    /// so the transfers of every SORA account in the store count, not only this one's:
    /// - a send still unsettled holds its nonce (another endpoint may not know it yet), also
    ///   one a node refused while it is watched;
    /// - a nonce one of our transactions used for good (mined, or taken by someone else's) is
    ///   never chosen again, whatever a lagging endpoint counts;
    /// - a finished transfer holds none: a send it left unsettled must not leave a gap, and a
    ///   nonce that became free again (a refused send let go) is taken before any higher one.
    private func nextNonce(of signer: EthereumAddress) async throws -> BigUInt {
        let pending = try await ethereum.pendingNonce(of: signer)
        // Another account's send is looked at first: one that was mined or let go meanwhile no
        // longer holds its nonce (its own screen may not have been open to notice).
        for other in try store.transfers(ethereumAccount: signer.checksummed)
        where other.soraAccount != account.address && !other.state.isTerminal && other.activeSend != nil {
            if let next = try? await refreshEthereumSend(other), next != other { _ = try? store.put(next) }
        }
        let mine = try store.transfers(ethereumAccount: signer.checksummed)
        let open = mine.filter { !$0.state.isTerminal }.flatMap(\.ethereumSends).filter { $0.outcome == nil }
        let used = mine.flatMap(\.ethereumSends).filter { $0.outcome != nil }.compactMap { BigUInt($0.nonce) }
        let taken = Set(open.compactMap { BigUInt($0.nonce) } + used)
        // Every nonce up to the highest one a transaction of ours was mined at (or found taken at) is
        // consumed, whatever a lagging endpoint counts.
        var nonce = max(pending, used.max().map { $0 + 1 } ?? 0)
        while taken.contains(nonce) { nonce += 1 }
        return nonce
    }

    private func signAndBroadcastSerially(transfer: HashiBridgeTransfer, intent: HashiBridgeEthereumSend.Intent, to: EthereumAddress,
                                          value: BigUInt, data: Data, gasLimit: BigUInt, maxFeePerGas: BigUInt,
                                          signer: EthereumAddress) async throws -> HashiBridgeTransfer {
        let fees = HashiBridgeGasRule.capped(try await currentFees(), at: maxFeePerGas)
        let nonce = try await nextNonce(of: signer)
        let ethBalance = try await ethereum.balance(of: signer)
        guard ethBalance >= value + gasLimit * fees.maxFeePerGas else { throw HashiBridgeError.insufficientEthForGas }
        // The reads above took a while: the record must still be the one the checks were made on.
        guard try load(transfer.id).revision == transfer.revision else { throw RecordMoved() }
        let transaction = EthereumEIP1559Transaction(chainId: HashiBridgeContract.ethereumChainId, nonce: nonce,
                                                     maxPriorityFeePerGas: fees.maxPriorityFeePerGas, maxFeePerGas: fees.maxFeePerGas,
                                                     gasLimit: gasLimit, to: to, value: value, data: data)
        let signed = try keys.sign(transaction, account: account, expectedSigner: signer)
        let attempt = Self.attempt(signed, transaction: transaction)
        let send = HashiBridgeEthereumSend(intent: intent, nonce: String(nonce), attempts: [attempt])
        // Saved before the broadcast; if the record moved meanwhile (a watcher saved it while the key
        // was in use), the signature is dropped and nothing is sent.
        let next: HashiBridgeTransfer
        do {
            next = try store.put(try HashiBridgeStateMachine.apply(.ethereumSent(send), to: transfer))
        } catch HashiBridgeStore.StoreError.stale {
            throw RecordMoved()
        }
        return try await broadcast(signed, transfer: next)
    }

    private static func attempt(_ signed: EthereumSignedTransaction, transaction: EthereumEIP1559Transaction) -> HashiBridgeEthereumSend.Attempt {
        .init(hash: EthereumHex.string(signed.hash), raw: EthereumHex.string(signed.raw),
              maxFeePerGas: String(transaction.maxFeePerGas), maxPriorityFeePerGas: String(transaction.maxPriorityFeePerGas),
              gasLimit: String(transaction.gasLimit))
    }

    /// A refusal noted on a pending transaction: when it was first refused, and the note on the record.
    private struct Refusal {
        let at: Date
        let error: String?
    }

    /// `restoring`: a speed-up's: the refusal the pending transaction had before the speed-up's save.
    private func broadcast(_ signed: EthereumSignedTransaction, transfer: HashiBridgeTransfer,
                           restoring refusal: Refusal? = nil) async throws -> HashiBridgeTransfer {
        let hash = EthereumHex.string(signed.hash)
        activity.noteBroadcast(hash)
        do {
            _ = try await ethereum.sendRawTransaction(signed)
            return pendingAgain(transfer)
        } catch let EthereumRPCError.rejected(_, message) {
            // A node may refuse a transaction it already mined ("nonce too low").
            if (try? await ethereum.receipt(hash)) != nil { return transfer }
            // The nonce is taken: by this very transaction (mined, receipt not served yet) or by
            // another one. Watching the send tells which; forgetting it could lose a mined deposit.
            if message.lowercased().contains("nonce too low") { return transfer }
            // A refused speed-up leaves the earlier attempt standing, and a refusal that attempt had stands too,
            // with its first time and its note: still watched, and let go only on proof that no node holds it.
            if transfer.activeSend?.attempts.count ?? 0 > 1 {
                guard let refusal, let index = transfer.ethereumSends.lastIndex(where: { $0.outcome == nil }) else { return transfer }
                var refused = transfer
                refused.ethereumSends[index].refusedAt = refusal.at
                refused.error = refusal.error
                return (try? saveOrReload(refused)) ?? transfer
            }
            // A refusal is not proof that no node took the bytes: the send is kept and watched.
            // It is let go only if its nonce stays free for a while with no receipt (`refreshEthereumSend`).
            var refused = transfer
            if let index = refused.ethereumSends.lastIndex(where: { $0.outcome == nil }) {
                refused.ethereumSends[index].refusedAt = Date()
            }
            refused.error = "notSent: " + message
            _ = try? store.put(refused)
            throw HashiBridgeError.claimWouldRevert(message)
        } catch {
            // Unknown: the bytes may be on their way. Watched as an ordinary pending send (its identical
            // bytes go out again), never let go by time.
            return pendingAgain(transfer)
        }
    }

    /// A send a node took (or may hold) is an ordinary pending send: an earlier refusal no longer counts, neither
    /// its time nor its note (a speed-up's save already took the time off; the note goes here).
    private func pendingAgain(_ transfer: HashiBridgeTransfer) -> HashiBridgeTransfer {
        guard let index = transfer.ethereumSends.lastIndex(where: { $0.outcome == nil }) else { return transfer }
        var next = transfer
        next.ethereumSends[index].refusedAt = nil
        Self.clearRefusal(&next)
        guard next != transfer else { return transfer }
        return (try? saveOrReload(next)) ?? transfer
    }

    /// A refusal noted on the transfer no longer holds once a node took its bytes.
    private static func clearRefusal(_ transfer: inout HashiBridgeTransfer) {
        guard transfer.hasRefusalNote else { return }
        transfer.error = nil
    }

    private func speedUp(_ quote: HashiBridgeActionQuote) async throws -> HashiBridgeTransfer {
        guard case let .asQuoted(transfer) = try standing(of: quote) else { return try load(quote.transferId) }
        // A running sequence watches its own transaction: it is not raised under it. Nor is one already in a block.
        guard !isRunning(transfer.id), transfer.activeSend?.minedBlock == nil else { throw HashiBridgeError.nonceInUse }
        // A claim is raised only while the bridge has not frozen or broken its request.
        if transfer.activeSend?.intent == .claim { try await requireClaimable(transfer) }
        let (transaction, signer) = try await speedUpTransaction(for: transfer, ceiling: quote.maxFeePerGas)
        // An approval or a deposit is raised only while it would still be admitted (a claim always may be).
        if let intent = transfer.activeSend?.intent { try await requireStillAdmitted(transfer, intent: intent) }
        // Exactly what the sheet showed at most: the same gas, no more per gas, and the allowance it listed.
        guard transaction.gasLimit == quote.gasLimit, transaction.maxFeePerGas <= quote.maxFeePerGas,
              try Self.approvals(signedAgainBy: transaction, intent: transfer.activeSend?.intent) == quote.approvals else {
            throw HashiBridgeError.costChanged
        }
        // The step must still be worth paying for: a claim paid meanwhile, or a call that would now revert, is not re-sent.
        if transfer.state == .claimSubmitted, try await isUsed(transfer, contract: transaction.to) {
            return try await refresh(transfer.id)
        }
        _ = try await estimate(from: signer, to: transaction.to, value: transaction.value, data: transaction.data)
        let ethBalance = try await ethereum.balance(of: signer)
        guard ethBalance >= transaction.value + transaction.maximumFee else { throw HashiBridgeError.insufficientEthForGas }
        do {
            return try await activity.signingGate.run {
                // Read again at the gate: a speed-up confirmed on another screen meanwhile is the same
                // step already done (nothing more is signed); any other change is looked at again.
                guard case let .asQuoted(current) = try self.standing(of: quote) else { return try self.load(quote.transferId) }
                let signed = try self.keys.sign(transaction, account: self.account, expectedSigner: signer)
                // A refusal of the pending transaction, kept to be put back with its first time if the new
                // bytes are refused too (otherwise the send could never be let go, and its nonce stays held).
                let refusal = current.activeSend?.refusedAt.map { Refusal(at: $0, error: current.error) }
                // The new bytes may be taken by a node: an earlier refusal no longer counts while they are out,
                // in this very save (a crash meanwhile leaves an ordinary pending send, never let go by time).
                var raised = try HashiBridgeStateMachine.apply(.ethereumAttempt(Self.attempt(signed, transaction: transaction)), to: current)
                if let index = raised.ethereumSends.lastIndex(where: { $0.outcome == nil }) {
                    raised.ethereumSends[index].refusedAt = nil
                }
                let next: HashiBridgeTransfer
                do {
                    next = try self.store.put(raised)
                } catch HashiBridgeStore.StoreError.stale {
                    throw RecordMoved()
                }
                return try await self.broadcast(signed, transfer: next, restoring: refusal)
            }
        } catch is RecordMoved {
            // Saved by a watcher while the key was in use: the signature is dropped. The same step done
            // elsewhere is shown as done; anything else is looked at again.
            guard case let .settled(current) = try standing(of: quote) else { throw HashiBridgeError.costChanged }
            return current
        }
    }

    /// The allowance a speed-up of a pending approval signs again (the bridge must be its spender);
    /// empty for any other step.
    private static func approvals(signedAgainBy transaction: EthereumEIP1559Transaction,
                                  intent: HashiBridgeEthereumSend.Intent?) throws -> [BigUInt] {
        guard intent == .approve || intent == .approveZero else { return [] }
        let amount = BigUInt(Data(transaction.data.suffix(32)))
        guard transaction.data.count == 68,
              transaction.data == (try HashiBridgeABI.approveCall(spender: HashiBridgeContract.bridge, amount: amount)) else {
            throw HashiBridgeError.allowanceChanged
        }
        return [amount]
    }

    /// The pending step again at the same nonce, both fees at least 12.5 % higher.
    /// `ceiling`: the max fee per gas the owner saw for this speed-up (nil for the preview itself).
    private func speedUpTransaction(for transfer: HashiBridgeTransfer,
                                    ceiling: BigUInt? = nil) async throws -> (EthereumEIP1559Transaction, EthereumAddress) {
        guard let send = transfer.activeSend else { throw HashiBridgeError.nonceInUse }
        let signer = try requireEthereumAccount()
        guard signer.checksummed == transfer.ethereumAccount else { throw HashiBridgeError.noEthereumAccount }
        let decoded = try checkedAttempts(send, in: transfer)
        let nonce = decoded.nonce
        if send.intent == .claim {
            let (plan, _, _) = try await claimPlan(for: transfer)
            // Approval arrays may grow. Check every fixed payment field, including the sender
            // in the last static word of a VAL mint.
            let words = plan.method == .mintTokensByPeers ? [0, 1, 2, 3, 7] : [0, 1, 2, 3, 4]
            guard decoded.to == plan.contract, decoded.data.prefix(4) == plan.calldata.prefix(4),
                  plan.calldata.count >= 4 + 8 * 32, words.allSatisfy({ index in
                      let start = 4 + 32 * index
                      return decoded.data.dropFirst(start).prefix(32) == plan.calldata.dropFirst(start).prefix(32)
                  }) else { throw HashiBridgeError.approvedRequestMismatch("saved transaction") }
        }
        let previous = HashiBridgeGasRule.Fees(maxPriorityFeePerGas: decoded.maxPriorityFeePerGas, maxFeePerGas: decoded.maxFeePerGas)
        let raised = HashiBridgeGasRule.speedUp(previous, current: try await currentFees())
        // Never above what the owner saw, and never below the +12.5 % a replacement needs.
        let fees = HashiBridgeGasRule.capped(raised, at: ceiling.map { max($0, HashiBridgeGasRule.speedUp(previous, current: previous).maxFeePerGas) })
        return (EthereumEIP1559Transaction(chainId: decoded.chainId, nonce: nonce, maxPriorityFeePerGas: fees.maxPriorityFeePerGas,
                                           maxFeePerGas: fees.maxFeePerGas, gasLimit: decoded.gasLimit, to: decoded.to,
                                           value: decoded.value, data: decoded.data), signer)
    }

    /// Any attempt can be mined, including one replaced with a higher fee. Check the entire
    /// send before consulting its hashes or reusing its bytes. This also runs for a sibling
    /// SORA account sharing the same Ethereum address when choosing the next nonce.
    private func checkedAttempts(_ send: HashiBridgeEthereumSend, in transfer: HashiBridgeTransfer) throws -> EthereumEIP1559Transaction {
        let mismatch = HashiBridgeError.approvedRequestMismatch("saved transaction")
        guard let signer = try? EthereumAddress(string: transfer.ethereumAccount), let nonce = BigUInt(send.nonce) else { throw mismatch }
        var last: EthereumEIP1559Transaction?
        for attempt in send.attempts {
            guard let raw = try? EthereumHex.data(attempt.raw), let saved = try? HashiBridgeRawTransaction.read(raw),
                  saved.signer == signer, try raw.keccak256() == (try EthereumHex.data(attempt.hash, length: 32)) else { throw mismatch }
            let fields = saved.fields
            guard fields.chainId == HashiBridgeContract.ethereumChainId, fields.nonce == nonce else {
                throw HashiBridgeError.wrongEthereumChain
            }
            guard fields.maxFeePerGas == BigUInt(attempt.maxFeePerGas), fields.maxPriorityFeePerGas == BigUInt(attempt.maxPriorityFeePerGas),
                  fields.gasLimit == BigUInt(attempt.gasLimit) else { throw mismatch }
            if let last {
                guard fields.to == last.to, fields.value == last.value, fields.data == last.data,
                      fields.gasLimit == last.gasLimit else { throw mismatch }
            }
            last = fields
        }
        guard let fields = last else { throw mismatch }
        let intent = send.intent
        let token = try EthereumAddress(string: transfer.ethToken)
        let amount = BigUInt(transfer.ethAmount) ?? 0
        switch intent {
        case .approve, .approveZero:
            let expected = try HashiBridgeABI.approveCall(spender: HashiBridgeContract.bridge, amount: intent == .approveZero ? 0 : amount)
            guard transfer.direction == .incoming, !token.isZero, !amount.isZero, fields.to == token, fields.value.isZero, fields.data == expected else {
                throw mismatch
            }
        case .deposit:
            guard transfer.direction == .incoming, transfer.recipient == transfer.soraAccount, !amount.isZero else { throw mismatch }
            let accountId = try SS58AddressFactory().accountId(fromAddress: transfer.soraAccount, type: account.networkType)
            guard fields.to == HashiBridgeContract.bridge, fields.value == (token.isZero ? amount : 0),
                  fields.data == (try depositCall(token: token, amount: amount, accountId: accountId)) else { throw mismatch }
        case .claim:
            let contract = Self.claimContract(of: transfer)
            let mint = contract == HashiBridgeContract.valMaster
            let requestOffset = 4 + 32 * (mint ? 3 : 4)
            let selector = fields.data.prefix(4)
            let asset: Data
            if !mint, selector == (try EthereumABI.selector(HashiBridgeABI.receiveBySidechainAssetId)) {
                asset = try EthereumHex.data(transfer.assetId, length: 32)
            } else {
                let method = mint ? HashiBridgeABI.mintTokensByPeers : HashiBridgeABI.receiveByEthereumAssetAddress
                guard selector == (try EthereumABI.selector(method)) else { throw mismatch }
                asset = Data(repeating: 0, count: 12) + token.data
            }
            guard transfer.direction == .outgoing, fields.data.dropFirst(4).prefix(32) == asset, fields.to == contract, fields.value.isZero, fields.data.count >= 4 + 8 * 32,
                  let request = transfer.requestHash, let hash = try? EthereumHex.data(request, length: 32),
                  fields.data.dropFirst(requestOffset).prefix(32) == hash,
                  let recipient = try? EthereumAddress(string: transfer.recipient),
                  fields.data.dropFirst(4 + 2 * 32).prefix(32) == Data(repeating: 0, count: 12) + recipient.data else { throw mismatch }
        }
        return fields
    }

    // MARK: Previews (never sign)

    func preview(_ action: HashiBridgeProgressAction, of id: UUID) async throws -> HashiBridgeActionPreview {
        var transfer = try load(id)
        switch action {
        case .none:
            throw HashiBridgeError.cancelled
        case .claim:
            guard transfer.direction == .outgoing, transfer.state == .readyToClaim else { throw HashiBridgeError.nonceInUse }
            try await sora.verifyContracts()
            try await requireClaimable(transfer)
            let (plan, signer, approved) = try await claimPlan(for: transfer)
            if let received = try await receivedAlready(transfer, contract: plan.contract) {
                transfer = received
                return .alreadyReceived(transfer)
            }
            let gas = HashiBridgeGasRule.gasLimit(estimate: try await estimate(from: signer, to: plan.contract, value: 0, data: plan.calldata))
            var quote = try await actionQuote(.claim, of: transfer, gasLimit: gas, value: 0, signer: signer)
            if approved != BigUInt(transfer.ethAmount) { quote.approvedPayout = approved }
            return .quote(quote)
        case .continueIncoming:
            guard transfer.direction == .incoming, transfer.state == .approveSubmitted, transfer.activeSend == nil,
                  !isRunning(id) else {
                throw HashiBridgeError.nonceInUse
            }
            let signer = try requireEthereumAccount()
            guard signer.checksummed == transfer.ethereumAccount else { throw HashiBridgeError.noEthereumAccount }
            let token = try EthereumAddress(string: transfer.ethToken)
            let amount = BigUInt(transfer.ethAmount) ?? 0
            let approvals = token.isZero ? [] : HashiBridgeApprovalRule.approvals(
                currentAllowance: try await allowance(of: token, owner: signer), amount: amount)
            var gas = try await approvalsGas(approvals, token: token, owner: signer)
            if approvals.isEmpty {
                // Only the deposit is left: estimated now, so a refusal is known before the PIN.
                let accountId = try SS58AddressFactory().accountId(fromAddress: account.address, type: account.networkType)
                gas += HashiBridgeGasRule.gasLimit(estimate: try await estimate(
                    from: signer, to: HashiBridgeContract.bridge, value: token.isZero ? amount : 0,
                    data: try depositCall(token: token, amount: amount, accountId: accountId)))
            } else {
                gas += Self.depositGasBound(isEther: token.isZero)
            }
            var quote = try await actionQuote(.continueIncoming, of: transfer, gasLimit: gas, value: token.isZero ? amount : 0,
                                              signer: signer)
            quote.approvals = approvals
            if !approvals.isEmpty {
                quote.tokenDecimals = try await approvalDecimals(of: transfer)
            }
            return .quote(quote)
        case .speedUp:
            // A send that is in a block (waiting to be final) is not raised.
            guard !isRunning(id), transfer.activeSend?.minedBlock == nil else { throw HashiBridgeError.nonceInUse }
            // Known before the PIN: a claim whose request the bridge froze or marked broken is not raised.
            if transfer.activeSend?.intent == .claim { try await requireClaimable(transfer) }
            let (transaction, signer) = try await speedUpTransaction(for: transfer)
            // Nor an approval or a deposit that would no longer be admitted.
            if let intent = transfer.activeSend?.intent { try await requireStillAdmitted(transfer, intent: intent) }
            let balance = try await ethereum.balance(of: signer)
            var quote = HashiBridgeActionQuote(action: .speedUp, gasLimit: transaction.gasLimit,
                                               maxFeePerGas: transaction.maxFeePerGas, value: transaction.value,
                                               ethBalance: balance, transferId: transfer.id, revision: transfer.revision)
            quote.attemptCount = transfer.activeSend?.attempts.count ?? 0
            quote.attemptHashes = transfer.activeSend?.hashes ?? []
            // A pending approval signed again: the sheet lists the allowance and the contract it is for.
            quote.approvals = try Self.approvals(signedAgainBy: transaction, intent: transfer.activeSend?.intent)
            if !quote.approvals.isEmpty {
                quote.tokenDecimals = try await approvalDecimals(of: transfer)
            }
            return .quote(quote)
        }
    }

    /// The decimals an incoming transfer's approvals are written in: saved with the transfer, or (an older
    /// record without them) read from the token as the bridge resolves it now.
    private func approvalDecimals(of transfer: HashiBridgeTransfer) async throws -> Int {
        if let decimals = transfer.ethDecimals { return decimals }
        return try await bridgedToken(of: transfer).ethDecimals
    }

    /// The cost of `transfer`'s next step, tied to the record it was read from.
    private func actionQuote(_ action: HashiBridgeProgressAction, of transfer: HashiBridgeTransfer, gasLimit: BigUInt, value: BigUInt,
                             signer: EthereumAddress) async throws -> HashiBridgeActionQuote {
        let fees = try await currentFees()
        return HashiBridgeActionQuote(action: action, gasLimit: gasLimit, maxFeePerGas: fees.maxFeePerGas, value: value,
                                      ethBalance: try await ethereum.balance(of: signer), transferId: transfer.id,
                                      revision: transfer.revision)
    }

    // MARK: Watching (never signs)

    func transfers() -> [HashiBridgeTransfer] {
        (try? store.transfers(account: account.address)) ?? []
    }

    private func load(_ id: UUID) throws -> HashiBridgeTransfer {
        guard let transfer = try store.transfer(id: id, account: account.address) else { throw HashiBridgeError.statusUnavailable }
        return transfer
    }

    func refresh(_ id: UUID) async throws -> HashiBridgeTransfer {
        let transfer = try load(id)
        let next: HashiBridgeTransfer
        let action = HashiBridgeResumePolicy.action(for: transfer)
        if [.findSoraInclusion, .pollOutgoingRequest, .pollIncomingRequest, .waitForOwner].contains(action) {
            // What SORA says can end a transfer (included or not, done, failed): only SORA mainnet's word counts.
            try await sora.verifyChain()
        }
        switch action {
        case .none:
            return transfer
        case .findSoraInclusion:
            next = try await refreshInclusion(transfer)
        case .pollOutgoingRequest:
            next = try await refreshOutgoingRequest(transfer)
        case .waitForOwner:
            next = try await refreshWaiting(transfer)
        case .watchEthereumSend:
            next = try await refreshEthereumSend(transfer)
        case .pollIncomingRequest:
            next = try await refreshIncoming(transfer)
        }
        guard next != transfer else { return transfer }
        do {
            return try store.put(next)
        } catch HashiBridgeStore.StoreError.stale {
            // Something else moved the record while this read was out: theirs stands.
            return try load(id)
        }
    }

    private func refreshInclusion(_ transfer: HashiBridgeTransfer) async throws -> HashiBridgeTransfer {
        guard let hash = transfer.soraTxHash else { return transfer }
        var next = transfer
        let era = submitter.era(of: hash)
        let start = next.soraEraStart ?? era?.start
        let end = next.soraEraEnd ?? era?.endExclusive
        guard let start, let end else { return transfer }
        let found = try await sora.findInclusion(of: hash, from: next.soraScanNext ?? start, until: end)
        if let inclusion = found.inclusion {
            let read: HashiBridgeInclusionOutcome?
            do {
                read = try HashiBridgeEventParser.outcome(of: try await sora.events(atBlock: inclusion.blockHash),
                                                          extrinsicIndex: inclusion.extrinsicIndex)
            } catch {
                // The node may no longer keep that block's events (the app was away for a
                // while): the bridge's own list of the account's requests names it instead.
                read = try await registeredOutcome(of: transfer, at: inclusion, eraEnd: end)
            }
            guard let outcome = read else { return transfer }
            if outcome.succeeded, let requestHash = outcome.requestHash {
                return try HashiBridgeStateMachine.apply(.soraIncluded(blockHash: "0x" + inclusion.blockHash,
                                                                       requestHash: EthereumHex.string(requestHash)), to: next)
            }
            return try HashiBridgeStateMachine.apply(.soraFailed(reason: outcome.failure ?? "DispatchError"), to: next)
        }
        next.soraScanNext = found.next
        if found.next >= end, try await sora.finalizedBlockNumber() >= end {
            return try HashiBridgeStateMachine.apply(.soraNotIncluded, to: next)
        }
        return next
    }

    /// The outcome of an included transfer without its block's events: the
    /// request the bridge registered at exactly that block and extrinsic, for
    /// exactly this transfer. Finding none proves nothing, so the transfer
    /// stays open (only the block's events can say it failed).
    private func registeredOutcome(of transfer: HashiBridgeTransfer, at inclusion: HashiBridgeInclusion,
                                   eraEnd: Int) async throws -> HashiBridgeInclusionOutcome? {
        // Every request of the account, newest first: an older one is never taken for a failure.
        let hashes = Array(try await sora.accountRequests(account: account.address).reversed())
        var start = 0
        while start < hashes.count {
            let chunk = Array(hashes[start ..< min(start + 32, hashes.count)])
            start += 32
            for request in try await sora.outgoingTransfers(chunk)
            where request.blockNumber == inclusion.blockNumber && request.extrinsicIndex == Int(inclusion.extrinsicIndex) {
                guard request.from == account.address, request.assetId == transfer.assetId, String(request.amount) == transfer.amount,
                      request.to.checksummed == transfer.recipient else { continue }
                return HashiBridgeInclusionOutcome(succeeded: true, requestHash: request.hash, failure: nil)
            }
        }
        // Not finding it is no proof that it failed (a node or a reading may miss it): the
        // transfer stays open, never marked failed without the chain saying so.
        _ = eraEnd
        return nil
    }

    private func refreshOutgoingRequest(_ transfer: HashiBridgeTransfer) async throws -> HashiBridgeTransfer {
        guard let hex = transfer.requestHash else { return transfer }
        let state = try await sora.requestState(try EthereumHex.data(hex, length: 32))
        // SORA completion alone cannot attest to the payout on Ethereum.
        if state?.status == .done {
            guard try await isUsed(transfer, contract: Self.claimContract(of: transfer), finalized: true) else { return transfer }
        }
        var next = try HashiBridgeStateMachine.apply(.requestStatus(state?.status), to: transfer)
        next.bridgeErrors = state.flatMap { $0.errors.isEmpty ? nil : $0.errors.joined(separator: ", ") }
        if next.state == .readyToClaim, transfer.state != .readyToClaim {
            // Just approved: the payout may already be on Ethereum.
            if (try? await isUsed(next, contract: Self.claimContract(of: next), finalized: true)) == true {
                next = try HashiBridgeStateMachine.apply(.alreadyReceived, to: next)
            }
        }
        if next == Self.touched(transfer, like: next) { return transfer }
        return next
    }

    /// `transfer` with `other`'s timestamp, to tell a real change from a poll that only moved the clock.
    private static func touched(_ transfer: HashiBridgeTransfer, like other: HashiBridgeTransfer) -> HashiBridgeTransfer {
        var copy = transfer
        copy.updatedAt = other.updatedAt
        return copy
    }

    /// A claim waiting for its owner: the payout may already have happened.
    private func refreshWaiting(_ transfer: HashiBridgeTransfer) async throws -> HashiBridgeTransfer {
        guard transfer.direction == .outgoing, transfer.state == .readyToClaim, transfer.requestHash != nil else {
            return transfer
        }
        // Finished only by a payout in a block Ethereum has finalized: one node's newest block can be undone, and
        // a finished transfer is never looked at again (its Claim button would be gone for good).
        let used = try await isUsed(transfer, contract: Self.claimContract(of: transfer), finalized: true)
        if used { return try HashiBridgeStateMachine.apply(.alreadyReceived, to: transfer) }
        // SORA may freeze or fail the request while it waits: the status shown follows it.
        guard let hex = transfer.requestHash, let state = try await sora.requestState(try EthereumHex.data(hex, length: 32)) else {
            return transfer
        }
        guard state.status != .done else { return transfer } // The finalized payout read above was negative.
        var next = try HashiBridgeStateMachine.apply(.requestStatus(state.status), to: transfer)
        next.bridgeErrors = state.errors.isEmpty ? nil : state.errors.joined(separator: ", ")
        return next == Self.touched(transfer, like: next) ? transfer : next
    }

    private func refreshEthereumSend(_ watched: HashiBridgeTransfer) async throws -> HashiBridgeTransfer {
        var transfer = watched
        guard let send = transfer.activeSend else { return transfer }
        let nonce = try checkedAttempts(send, in: transfer).nonce
        for attempt in send.attempts.reversed() {
            guard let receipt = try await ethereum.receipt(attempt.hash) else { continue }
            let good = try receipt.succeeded && verify(receipt, of: send, in: transfer)
            // An approval or a deposit that was mined moves on at once: what follows reads the chain again, and a
            // deposit that a reorganization drops is watched and its bytes sent again. Whatever ends a step for
            // good waits until Ethereum has finalized the block: a claim received (the transfer is finished and
            // never looked at again), a step that failed (it may then be signed again at a new nonce, and the
            // first one must not come back and succeed too). One node's receipt in a block that is later dropped
            // settles neither.
            if !good || send.intent == .claim {
                // Final: the receipt's own block is the finalized chain's block at that height.
                guard try await ethereum.isFinal(receipt) else {
                    // In a block, not final yet: noted on the send, so that it reads as waiting for confirmations
                    // and nothing offers to raise its fee meanwhile.
                    return Self.notingBlock(of: transfer, hash: attempt.hash, block: receipt.blockNumber)
                }
            }
            guard good else {
                var next = try HashiBridgeStateMachine.apply(.ethereumReverted(hash: attempt.hash), to: transfer)
                // Mined with status 1 but without the bridge's own log: not the bridge's doing.
                if receipt.succeeded { next.error = "receiptMismatch" }
                return next
            }
            if send.intent == .claim {
                guard try await isUsed(transfer, contract: Self.claimContract(of: transfer), finalized: true) else {
                    return Self.notingBlock(of: transfer, hash: attempt.hash, block: receipt.blockNumber)
                }
            }
            return try HashiBridgeStateMachine.apply(.ethereumSucceeded(hash: attempt.hash, block: String(receipt.blockNumber)), to: transfer)
        }
        // No receipt (any more): a block noted while it waited to be final was dropped.
        transfer = Self.notingBlock(of: transfer, hash: nil, block: nil)
        if send.intent == .claim, try await isUsed(transfer, contract: Self.claimContract(of: transfer), finalized: true) {
            // Paid on Ethereum (for good) and no receipt of ours: someone else's claim. Ours is not sent again.
            return try HashiBridgeStateMachine.apply(.alreadyReceived, to: transfer)
        }
        let signer = try EthereumAddress(string: transfer.ethereumAccount)
        if try await ethereum.latestNonce(of: signer) > nonce {
            // Re-read once: a receipt can appear between the two reads.
            for attempt in send.attempts {
                if try await ethereum.receipt(attempt.hash) != nil { return transfer }
            }
            // The nonce is used and no endpoint serves a receipt of ours. A lagging endpoint
            // can look like that for a while, so "replaced" needs it to last 12 blocks.
            let head = try await ethereum.blockNumber()
            guard let index = transfer.ethereumSends.lastIndex(where: { $0.outcome == nil }) else { return transfer }
            guard let seen = transfer.ethereumSends[index].nonceTakenAt.flatMap({ BigUInt($0) }) else {
                var next = transfer
                next.ethereumSends[index].nonceTakenAt = String(head)
                return next
            }
            guard head >= seen + HashiBridgeContract.replacementEvidenceBlocks else { return transfer }
            // No endpoint may serve a receipt of ours either (two at least must answer): one that lags or prunes
            // answers "no receipt" for our own mined transaction, and "replaced" would let it be signed again.
            guard await ethereum.isMinedNowhere(hashes: send.hashes) else { return transfer }
            // And the nonce must be used in Ethereum's finalized state: before that a reorganization can still
            // bring our own transaction back, and a step signed again meanwhile would then be paid twice.
            guard try await ethereum.finalizedNonce(of: signer) > nonce else { return transfer }
            return try HashiBridgeStateMachine.apply(.ethereumReplaced, to: transfer)
        }
        if send.nonceTakenAt != nil, let index = transfer.ethereumSends.lastIndex(where: { $0.outcome == nil }) {
            // The nonce is free again (a reorganization): the evidence starts over.
            var next = transfer
            next.ethereumSends[index].nonceTakenAt = nil
            return next
        }
        guard let last = send.attempts.last, let index = transfer.ethereumSends.lastIndex(where: { $0.outcome == nil }) else {
            return transfer
        }
        // The bytes of an approval or a deposit go out again only while the step would still be admitted. A step
        // signed while the bridge was open is not sent (the first time after a kill, or again) once it is paused,
        // or once the token or SORA's backing changed: it is held, with the reason, and looked at on every look.
        // Approval and deposit bytes go out on this look only if the checks below ran on it: due now, or not at all.
        let due = activity.isRebroadcastDue(last.hash)
        if send.intent != .claim, due {
            if let held = await heldBack(transfer, intent: send.intent) {
                // A send every node refused is still let go while it is held, once its time is up and no endpoint
                // holds it (its bytes are not offered again: they may not go out now). Kept for ever, its nonce
                // would stand in front of every later send of this Ethereum account, claims included (they go on
                // while the bridge is paused). Nothing left the wallet: the step ends unsent, as a refused one does.
                // Every endpoint must answer here (not two of three): the bytes are not offered again, so a silent
                // endpoint may be the very one that took them.
                if let refusedAt = send.refusedAt, Date().timeIntervalSince(refusedAt) >= refusedRelease,
                   await ethereum.isHeldNowhere(hashes: send.hashes, signer: signer, nonce: nonce, everyEndpoint: true) {
                    return try HashiBridgeStateMachine.apply(.ethereumNotSent(reason: held.error ?? "notSent"), to: held)
                }
                return held
            }
            if transfer.isHeld { transfer.error = nil }
        }
        guard let refusedAt = send.refusedAt else {
            var next = transfer
            let outcome: RebroadcastOutcome
            if send.intent != .claim, !due { outcome = .notSent } else { outcome = await rebroadcast(last) }
            switch outcome {
            case .accepted:
                // A node took the very bytes: a refusal noted earlier no longer holds.
                Self.clearRefusal(&next)
            case .refused where transfer.hasRefusalNote:
                // Refused, and its refusal was written ahead and never answered (the app was killed, or its look
                // stopped, while the bytes were out): watched as refused again, its time starting now.
                next.ethereumSends[index].refusedAt = Date()
            case .refused, .unknown, .notSent, .cancelled:
                // Maybe held (an ordinary pending send), or no answer at all: nothing changes.
                break
            }
            return next
        }
        // A refused send is let go only on proof that no node holds it: this look offers its bytes again and
        // sees every endpoint that answers refuse them, the time is up, and every endpoint that answers (two at
        // least) knows no transaction of ours by its hash and counts none pending at its nonce. A look that does
        // not offer them (they went out within the interval, perhaps from another screen whose answer is not
        // known here) concludes nothing.
        guard send.intent == .claim || due, activity.mayRebroadcast(last.hash) else { return transfer }
        // Written ahead: while the bytes are out, the refusal is off the disk, so a crash, or another screen's
        // look during the offer, finds an ordinary pending send that time never lets go.
        var offering = transfer
        offering.ethereumSends[index].refusedAt = nil
        let saved: HashiBridgeTransfer
        do {
            saved = try store.put(offering)
        } catch HashiBridgeStore.StoreError.stale {
            return try load(transfer.id)
        }
        var next = saved
        switch await offer(last) {
        case .cancelled:
            // The look stopped before an answer (its screen closed): it says nothing either way. The refusal goes
            // back on the disk with its first time; only a later look's own refused offer may let the send go.
            next.ethereumSends[index].refusedAt = refusedAt
            return next
        case .accepted, .unknown, .notSent:
            // A node took the very bytes after all, or may have (no clear answer): an ordinary pending send
            // from now on, watched until it is mined or replaced, never let go by time.
            Self.clearRefusal(&next)
            return next
        case .refused:
            break
        }
        if Date().timeIntervalSince(refusedAt) >= refusedRelease,
           await ethereum.isHeldNowhere(hashes: send.hashes, signer: signer, nonce: nonce) {
            // Refused, never mined, offered again and refused by every endpoint that answered, and none of them
            // knows the transaction or counts one pending at its nonce: no node took it. The step may be signed again.
            return try HashiBridgeStateMachine.apply(.ethereumNotSent(reason: transfer.error ?? "notSent"), to: next)
        }
        // Still refused, and still watched: the refusal goes back on the disk with its first time.
        next.ethereumSends[index].refusedAt = refusedAt
        return next
    }

    /// `transfer` with the block its pending send is in (not final yet) noted on the send, or taken off (nil).
    private static func notingBlock(of transfer: HashiBridgeTransfer, hash: String?, block: BigUInt?) -> HashiBridgeTransfer {
        guard let index = transfer.ethereumSends.lastIndex(where: { $0.outcome == nil }) else { return transfer }
        let number = block.map { String($0) }
        guard transfer.ethereumSends[index].minedHash != hash || transfer.ethereumSends[index].minedBlock != number else { return transfer }
        var next = transfer
        next.ethereumSends[index].minedHash = hash
        next.ethereumSends[index].minedBlock = number
        return next
    }

    /// The contract a withdrawal is claimed from, known from the transfer alone (VAL ⇒ VAL master).
    private static func claimContract(of transfer: HashiBridgeTransfer) -> EthereumAddress {
        transfer.assetId.lowercased() == HashiBridgeContract.valAssetId ? HashiBridgeContract.valMaster : HashiBridgeContract.bridge
    }

    private enum RebroadcastOutcome {
        /// A node took the bytes (or already held them).
        case accepted
        /// Every endpoint that answered refused them.
        case refused
        /// No answer that settles it: the bytes may be on their way.
        case unknown
        /// Not sent now (sent within the last minute, or nothing to send).
        case notSent
        /// The look was cancelled before an answer came: it says nothing (not "maybe held").
        case cancelled
    }

    /// The identical signed bytes again, at most once a minute per transaction in the whole app
    /// (whichever screen or account looks at it). A refused send is let go only on `.refused` from
    /// the very look that offered it.
    @discardableResult
    private func rebroadcast(_ attempt: HashiBridgeEthereumSend.Attempt) async -> RebroadcastOutcome {
        guard activity.mayRebroadcast(attempt.hash) else { return .notSent }
        return await offer(attempt)
    }

    /// The identical signed bytes, sent now (the caller keeps to the interval).
    private func offer(_ attempt: HashiBridgeEthereumSend.Attempt) async -> RebroadcastOutcome {
        guard let raw = try? EthereumHex.data(attempt.raw), let hash = try? EthereumHex.data(attempt.hash, length: 32) else {
            return .notSent
        }
        do {
            _ = try await ethereum.sendRawTransaction(EthereumSignedTransaction(
                raw: raw, hash: hash, signature: EthereumSignature(rValue: Data(), sValue: Data(), yParity: 0)))
            return .accepted
        } catch EthereumRPCError.rejected {
            return .refused
        } catch {
            // A look cancelled while its request was out (its screen closed) learnt nothing.
            return Task.isCancelled ? .cancelled : .unknown
        }
    }

    private func verify(_ receipt: EthereumReceipt, of send: HashiBridgeEthereumSend, in transfer: HashiBridgeTransfer) throws -> Bool {
        let token = try EthereumAddress(string: transfer.ethToken)
        let amount = BigUInt(transfer.ethAmount) ?? 0
        switch send.intent {
        case .approve, .approveZero:
            return receipt.succeeded
        case .deposit:
            let destination = try SS58AddressFactory().accountId(fromAddress: transfer.recipient, type: account.networkType)
            return HashiBridgeReceiptRule.hasDeposit(receipt, destination: destination, amount: amount, token: token)
        case .claim:
            let txHash = try EthereumHex.data(transfer.requestHash ?? "", length: 32)
            let isVal = transfer.assetId == HashiBridgeContract.valAssetId
            return HashiBridgeReceiptRule.hasClaim(receipt, txHash: txHash, valToken: isVal ? token : nil,
                                                   recipient: try EthereumAddress(string: transfer.recipient), amount: amount)
        }
    }

    /// Incoming is done only when the incoming transfer request
    /// (`loadToIncomingRequestHash(0, ethTxHash)`) is Done.
    private func refreshIncoming(_ transfer: HashiBridgeTransfer) async throws -> HashiBridgeTransfer {
        guard let ethHex = transfer.ethTxHash, let ethHash = try? EthereumHex.data(ethHex, length: 32) else { return transfer }
        var next = transfer
        if let deposit = transfer.ethereumSends.last(where: { $0.intent == .deposit }) {
            _ = try checkedAttempts(deposit, in: transfer)
            guard deposit.hashes.contains(ethHex) else { throw HashiBridgeError.approvedRequestMismatch("saved transaction") }
        }
        // Recheck even an imported request. A saved mapping may predate a reorganization.
        if var other = await remined(next, instead: ethHex) {
            other.requestHash = nil
            other.bridgeErrors = nil
            other.ethereumConfirmations = nil
            return try HashiBridgeStateMachine.apply(.incomingStatus(nil), to: other)
        }
        guard let (requestHash, state) = try await sora.incomingRequest(ethereumTxHash: ethHash) else {
            next.requestHash = nil
            next.bridgeErrors = nil
            next = try HashiBridgeStateMachine.apply(.incomingStatus(nil), to: next)
            next.ethereumConfirmations = await confirmations(of: ethHex, in: transfer) ?? transfer.ethereumConfirmations
            return next == Self.touched(transfer, like: next) ? transfer : next
        }
        next = try HashiBridgeStateMachine.apply(.incomingRequest(hash: EthereumHex.string(requestHash)), to: next)
        if state?.status == .done || state?.status == .failed {
            // Deposits are watched as soon as mined. Revalidate before a terminal transition.
            guard let send = transfer.ethereumSends.last(where: { $0.intent == .deposit }),
                  let receipt = try await ethereum.receipt(ethHex), receipt.succeeded,
                  try verify(receipt, of: send, in: transfer), try await ethereum.isFinal(receipt) else {
                next.bridgeErrors = nil
                next = try HashiBridgeStateMachine.apply(.incomingStatus(nil), to: next)
                return next == Self.touched(transfer, like: next) ? transfer : next
            }
        }
        next = try HashiBridgeStateMachine.apply(.incomingStatus(state?.status), to: next)
        next.bridgeErrors = state.flatMap { $0.errors.isEmpty ? nil : $0.errors.joined(separator: ", ") }
        return next == Self.touched(transfer, like: next) ? transfer : next
    }

    /// When the mined deposit's receipt is gone, a same-nonce attempt of it that has one.
    private func remined(_ transfer: HashiBridgeTransfer, instead hash: String) async -> HashiBridgeTransfer? {
        guard let index = transfer.ethereumSends.lastIndex(where: { $0.intent == .deposit }),
              transfer.ethereumSends[index].attempts.count > 1 else { return nil }
        do {
            // Only when Ethereum answers that this hash has no receipt (not when it does not answer).
            if try await ethereum.receipt(hash) != nil { return nil }
        } catch {
            return nil
        }
        for attempt in transfer.ethereumSends[index].attempts where attempt.hash != hash {
            guard let receipt = try? await ethereum.receipt(attempt.hash), receipt.succeeded,
                  (try? verify(receipt, of: transfer.ethereumSends[index], in: transfer)) == true else { continue }
            var next = transfer
            next.ethereumSends[index].minedHash = attempt.hash
            next.ethereumSends[index].minedBlock = String(receipt.blockNumber)
            return next
        }
        return nil
    }

    /// Blocks on top of the deposit as Ethereum has it now. A deposit that a
    /// reorganization dropped counts zero and its identical bytes go out again.
    private func confirmations(of hash: String, in transfer: HashiBridgeTransfer) async -> Int? {
        do {
            guard let receipt = try await ethereum.receipt(hash) else {
                // Dropped by a reorganization: its identical bytes go out again (a same-nonce
                // attempt that was mined instead is picked up by `remined`).
                if let attempt = transfer.ethereumSends.last(where: { $0.intent == .deposit })?.attempts.first(where: { $0.hash == hash }),
                   activity.isRebroadcastDue(attempt.hash), await heldBack(transfer, intent: .deposit) == nil {
                    // Only while the deposit would still be admitted (the bridge open, the token and backing right).
                    await rebroadcast(attempt)
                }
                return 0
            }
            let head = try await ethereum.blockNumber()
            guard receipt.succeeded, head >= receipt.blockNumber else { return nil }
            return Int(min(head - receipt.blockNumber + 1, BigUInt(HashiBridgeContract.depositConfirmations)))
        } catch {
            // Ethereum did not answer: the count shown stays as it was.
            return nil
        }
    }
}

/// What the bridge has in flight in this app, for every screen and service object at once:
/// the signing gate, the owner-authorized incoming sequences that are running, and the SORA
/// accounts with a transfer being prepared. The app has one (`shared`); a test makes its own
/// to stand for a process that was killed and started again.
final class HashiBridgeActivity: @unchecked Sendable {
    static let shared = HashiBridgeActivity()

    /// Every Ethereum signature goes through here one at a time: reading the nonce, signing,
    /// saving and broadcasting never interleave, whichever account or screen signs.
    let signingGate = HashiBridgeSigningGate()
    private let lock = NSLock()
    /// The sequence running for a transfer, by a token only that run removes.
    private var runs: [UUID: UUID] = [:]
    private var preparingOutgoing: Set<String> = []
    /// When each transaction's signed bytes last went out, so that every screen and account looking
    /// at it sends them again at most once a minute.
    private var lastBroadcast: [String: Date] = [:]
    /// The least time between two broadcasts of the same bytes.
    private let rebroadcastInterval: TimeInterval

    init(rebroadcastInterval: TimeInterval = 60) {
        self.rebroadcastInterval = rebroadcastInterval
    }

    func noteBroadcast(_ hash: String) { lock.withLock { lastBroadcast[hash.lowercased()] = Date() } }

    /// True (and noted) when the transaction's bytes have not gone out within the last minute.
    func mayRebroadcast(_ hash: String, now: Date = Date()) -> Bool {
        lock.withLock {
            let key = hash.lowercased()
            guard now.timeIntervalSince(lastBroadcast[key] ?? .distantPast) > rebroadcastInterval else { return false }
            lastBroadcast[key] = now
            return true
        }
    }

    /// Whether the transaction's bytes may go out again now (not noted: `mayRebroadcast` does that when they do).
    func isRebroadcastDue(_ hash: String, now: Date = Date()) -> Bool {
        lock.withLock { now.timeIntervalSince(lastBroadcast[hash.lowercased()] ?? .distantPast) > rebroadcastInterval }
    }

    func isRunning(_ id: UUID) -> Bool { lock.withLock { runs[id] != nil } }

    /// Registers a sequence for the transfer; nil when one is already running.
    func beginRun(_ id: UUID) -> UUID? {
        lock.withLock {
            guard runs[id] == nil else { return nil }
            let token = UUID()
            runs[id] = token
            return token
        }
    }

    func endRun(_ id: UUID, token: UUID) {
        lock.withLock { if runs[id] == token { runs[id] = nil } }
    }

    func beginOutgoing(_ soraAccount: String) -> Bool { lock.withLock { preparingOutgoing.insert(soraAccount).inserted } }

    func endOutgoing(_ soraAccount: String) { _ = lock.withLock { preparingOutgoing.remove(soraAccount) } }
}

/// Runs one Ethereum signing at a time across the app (FIFO), so that reading the
/// nonce, signing, saving and broadcasting never interleave between transfers.
final class HashiBridgeSigningGate: @unchecked Sendable {
    private let lock = NSLock()
    private var busy = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func run<T>(_ body: () async throws -> T) async throws -> T {
        await acquire()
        do {
            let value = try await body()
            release()
            return value
        } catch {
            release()
            throw error
        }
    }

    private func acquire() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let enter: Bool = lock.withLock {
                if busy {
                    waiting.append(continuation)
                    return false
                }
                busy = true
                return true
            }
            if enter { continuation.resume() }
        }
    }

    private func release() {
        let next: CheckedContinuation<Void, Never>? = lock.withLock {
            if waiting.isEmpty {
                busy = false
                return nil
            }
            return waiting.removeFirst()
        }
        next?.resume()
    }
}

/// Reads back the fields of a signed type-2 transaction the app made, for a speed-up at the same nonce.
enum HashiBridgeRawTransaction {
    typealias Fields = EthereumEIP1559Transaction

    static func decode(_ raw: Data) throws -> Fields { try read(raw).fields }

    static func signer(of raw: Data) throws -> EthereumAddress { try read(raw).signer }

    /// Only accept the precise type-2 encoding the wallet signs. Re-encoding checks the item
    /// kinds (including an empty list, not an empty string), minimal integers and RLP lengths.
    static func read(_ raw: Data) throws -> (fields: Fields, signer: EthereumAddress) {
        guard raw.first == 0x02 else { throw EthereumCodingError.invalidHex }
        var reader = Reader(bytes: [UInt8](raw.dropFirst()))
        let items = try reader.list()
        guard items.count == 12, items[8].isEmpty, items[9].count <= 1,
              items[10].count <= 32, items[11].count <= 32 else { throw EthereumCodingError.invalidHex }
        func uint(_ index: Int) -> BigUInt { BigUInt(Data(items[index])) }
        let fields = Fields(chainId: uint(0), nonce: uint(1), maxPriorityFeePerGas: uint(2), maxFeePerGas: uint(3),
                            gasLimit: uint(4), to: try EthereumAddress(data: Data(items[5])), value: uint(6), data: Data(items[7]))
        let parity = items[9].first ?? 0
        let r = uint(10)
        let s = uint(11)
        guard !fields.chainId.isZero, !fields.gasLimit.isZero, fields.maxPriorityFeePerGas <= fields.maxFeePerGas,
              parity <= 1, !r.isZero, r < Secp256k1.order, !s.isZero, s <= Secp256k1.halfOrder else {
            throw EthereumCodingError.invalidHex
        }
        func word(_ bytes: [UInt8]) -> Data { Data(repeating: 0, count: 32 - bytes.count) + Data(bytes) }
        let signature = EthereumSignature(rValue: word(items[10]), sValue: word(items[11]), yParity: parity)
        guard fields.serialized(signature: signature) == raw else { throw EthereumCodingError.invalidHex }
        let recovered = try HashiBridgeOwnedKeys.recover(hash: try fields.signingHash(),
                                                         rs: signature.rValue + signature.sValue, recovery: parity)
        return (fields, try Secp256k1.address(uncompressedPublicKey: recovered))
    }

    private struct Reader {
        let bytes: [UInt8]
        var offset = 0

        /// A big-endian length of `prefix - base` bytes. Bounds are checked before anything is read or added:
        /// a damaged record ends as an error, never as a trap.
        mutating func length(_ prefix: UInt8, base: UInt8) throws -> Int {
            let size = Int(prefix) - Int(base)
            guard size >= 1, size <= 4, size <= bytes.count - offset else { throw EthereumCodingError.invalidHex }
            let value = bytes[offset ..< offset + size].reduce(0) { $0 << 8 | Int($1) }
            offset += size
            return value
        }

        /// Item payloads only. The caller checks their types by re-encoding the entire transaction.
        mutating func list() throws -> [[UInt8]] {
            guard offset < bytes.count, bytes[offset] >= 0xC0 else { throw EthereumCodingError.invalidHex }
            let prefix = bytes[offset]
            offset += 1
            let length = prefix <= 0xF7 ? Int(prefix - 0xC0) : try self.length(prefix, base: 0xF7)
            guard length == bytes.count - offset else { throw EthereumCodingError.invalidHex }
            let end = bytes.count
            var items: [[UInt8]] = []
            while offset < end {
                guard items.count < 12 else { throw EthereumCodingError.invalidHex }
                items.append(try item())
            }
            return items
        }

        mutating func item() throws -> [UInt8] {
            guard offset < bytes.count else { throw EthereumCodingError.invalidHex }
            let prefix = bytes[offset]
            offset += 1
            let size: Int
            switch prefix {
            case 0x00 ..< 0x80:
                return [prefix]
            case 0x80 ... 0xB7: size = Int(prefix - 0x80)
            case 0xB8 ... 0xBF: size = try length(prefix, base: 0xB7)
            case 0xC0 ... 0xF7: size = Int(prefix - 0xC0)
            default: size = try length(prefix, base: 0xF7)
            }
            guard size <= bytes.count - offset else { throw EthereumCodingError.invalidHex }
            defer { offset += size }
            return Array(bytes[offset ..< offset + size])
        }
    }
}

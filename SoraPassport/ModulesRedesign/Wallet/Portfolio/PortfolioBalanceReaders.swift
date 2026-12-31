// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

import BigInt
import Foundation
import IrohaCrypto
import RobinHood
import SSFStorageQueryKitFixed
import SSFUtils

/// One asset balance as the chain stores it, converted with the asset's precision.
struct PortfolioRawBalance: Equatable {
    let free: Decimal
    let reserved: Decimal
    /// The part of `free` that is frozen (locks, staking).
    let frozen: Decimal

    /// Total balance as the app defines it (`BalanceContext.total`).
    var total: Decimal { free + reserved }
    /// What can move now (`BalanceContext.available`).
    var transferable: Decimal { max(0, free - frozen) }

    static let zero = PortfolioRawBalance(free: 0, reserved: 0, frozen: 0)
}

/// Gives up on a read that takes too long: a node that does not answer is a failed read, so one
/// wallet or network never holds back the others.
enum PortfolioReadDeadline {
    /// Cancellation can arrive before registration. Only the first result
    /// wins, even when a cancelled reader ignores cancellation and replies later.
    private final class Pending<T>: @unchecked Sendable {
        private let lock = NSLock()
        private var finished = false
        private var continuation: CheckedContinuation<T, Error>?
        private var reading: Task<Void, Never>?
        private var timer: Task<Void, Never>?

        func start(_ continuation: CheckedContinuation<T, Error>, timeout: UInt64,
                   read: @escaping () async throws -> T) {
            lock.lock()
            guard !finished else {
                lock.unlock()
                continuation.resume(throwing: CancellationError())
                return
            }
            self.continuation = continuation
            reading = Task {
                do {
                    try Task.checkCancellation()
                    let value = try await read()
                    finish(.success(value))
                } catch {
                    finish(.failure(error))
                }
            }
            timer = Task {
                do { try await Task.sleep(nanoseconds: timeout) } catch { return }
                finish(.failure(PortfolioReaderError.noConnection), cancelRead: true)
            }
            lock.unlock()
        }

        func finish(_ result: Result<T, Error>, cancelRead: Bool = false) {
            lock.lock()
            guard !finished else { lock.unlock(); return }
            finished = true
            let continuation = self.continuation, reading = self.reading, timer = self.timer
            self.continuation = nil
            self.reading = nil
            self.timer = nil
            lock.unlock()
            // Cancelling a task may synchronously invoke another handler.
            timer?.cancel()
            if cancelRead { reading?.cancel() }
            continuation?.resume(with: result)
        }
    }

    static func run<T>(seconds: TimeInterval, _ read: @escaping () async throws -> T) async throws -> T {
        try Task.checkCancellation()
        guard let timeout = UInt64(exactly: (seconds * 1_000_000_000).rounded(.down)), timeout > 0 else {
            throw PortfolioReaderError.noConnection
        }
        let pending = Pending<T>()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                pending.start(continuation, timeout: timeout, read: read)
            }
        } onCancel: {
            pending.finish(.failure(CancellationError()), cancelRead: true)
        }
    }
}

/// Reads the SORA2 balances of any address. Storage queries only: it holds no signer and never
/// touches keys, account storage or the selected wallet.
protocol PortfolioSora2BalanceReading: AnyObject {
    func balances(address: String, assets: [(id: String, precision: Int16)]) async throws -> [String: PortfolioRawBalance]
}

enum PortfolioReaderError: Error {
    case noConnection
    case invalidAddress
    case invalidAsset
    case invalidStorageResponse
    case unrepresentableBalance
}

/// One wallet's System.Account and Tokens.Accounts keys for a single read.
struct PortfolioStorage {
    typealias Asset = (id: String, precision: Int16)
    private static let nativeIdentifier = Data(storageHex: WalletAssetId.xor.rawValue, count: 32)
    let native: (asset: Asset, key: String)?
    let tokens: [String: Asset]

    init(accountId: Data, assets: [Asset]) throws {
        let factory = StorageKeyFactory()
        var native: (asset: Asset, key: String)?
        var tokens = [String: Asset](minimumCapacity: assets.count)
        var prefix: String?
        for asset in assets {
            try Task.checkCancellation()
            guard (0...255).contains(asset.precision), let id = Data(storageHex: asset.id, count: 32) else {
                throw PortfolioReaderError.invalidAsset
            }
            if id == Self.nativeIdentifier {
                guard native == nil else { throw PortfolioReaderError.invalidAsset }
                native = (asset, try factory.accountInfoKeyForId(accountId).toHex(includePrefix: true))
            } else {
                // The first key of the double map is shared by all tokens in this wallet.
                let account = try prefix ?? factory.accountsKey(account: accountId).toHex(includePrefix: true)
                prefix = account
                let key = account + id.twox64Concat().toHex()
                guard tokens.updateValue(asset, forKey: key) == nil else {
                    throw PortfolioReaderError.invalidAsset
                }
            }
        }
        self.native = native
        self.tokens = tokens
    }

    var keys: [String] {
        var keys = [String]()
        keys.reserveCapacity(tokens.count + (native == nil ? 0 : 1))
        if let native { keys.append(native.key) }
        keys.append(contentsOf: tokens.keys)
        return keys
    }

    /// Consume each requested key exactly once, including null responses,
    /// before exposing any of the returned bytes.
    static func values(_ changes: [[String?]], keys: [String], nativeKey: String?) throws -> [String: Data] {
        guard changes.count == keys.count else { throw PortfolioReaderError.invalidStorageResponse }
        var pending = Set(keys)
        let longestKey = keys.lazy.map { $0.utf8.count }.max() ?? 0
        var values: [String: Data] = [:]
        for change in changes {
            try Task.checkCancellation()
            guard change.count == 2, let rawKey = change[0], rawKey.utf8.count <= longestKey else {
                throw PortfolioReaderError.invalidStorageResponse
            }
            let key: String
            if let matched = pending.remove(rawKey) {
                key = matched
            } else {
                // Some nodes return upper-case digits or omit the prefix.
                guard let decoded = Data(storageHex: rawKey),
                      let matched = pending.remove(decoded.toHex(includePrefix: true)) else {
                    throw PortfolioReaderError.invalidStorageResponse
                }
                key = matched
            }
            guard let encoded = change[1] else { continue }
            // Tokens.Accounts contains three u128s. System.Account uses runtime metadata.
            guard let value = Data(storageHex: encoded, count: key == nativeKey ? nil : 48) else {
                throw PortfolioReaderError.invalidStorageResponse
            }
            values[key] = value
        }
        return values
    }
}

final class PortfolioSora2BalanceReader: PortfolioSora2BalanceReading {
    private let engine: () -> JSONRPCEngine?
    private let runtime: () -> RuntimeCodingServiceProtocol?
    private let queue: OperationQueue

    init(engine: @escaping () -> JSONRPCEngine? = {
             ChainRegistryFacade.sharedRegistry.getConnection(for: Chain.sora.genesisHash())
         },
         runtime: @escaping () -> RuntimeCodingServiceProtocol? = {
             ChainRegistryFacade.sharedRegistry.getRuntimeProvider(for: Chain.sora.genesisHash())
         },
         queue: OperationQueue = PortfolioSora2BalanceReader.readQueue) {
        self.engine = engine
        self.runtime = runtime
        self.queue = queue
    }

    /// Balance reads have a queue of their own. The app's shared queue is where everything else
    /// waits its turn while the wallet opens, and a balance that the node has already answered
    /// waited there with it.
    static let readQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.qualityOfService = .userInitiated
        return queue
    }()

    func balances(address: String, assets: [(id: String, precision: Int16)]) async throws -> [String: PortfolioRawBalance] {
        try Task.checkCancellation()
        guard let engine = engine(), let runtime = runtime() else { throw PortfolioReaderError.noConnection }
        guard let accountId = (address as AccountAddress).accountId else { throw PortfolioReaderError.invalidAddress }
        guard !assets.isEmpty else { return [:] }
        let request = try PortfolioStorage(accountId: accountId, assets: assets)
        // XOR and every token in one request. XOR's account record is decoded with the runtime's
        // types, which are made ready while the node answers instead of before asking it.
        let coder = request.native == nil ? nil : Task { try await self.run(runtime.fetchCoderFactoryOperation()) }
        let values: [String: Data]
        do {
            values = try await storageValues(keys: request.keys, nativeKey: request.native?.key, engine: engine)
            try Task.checkCancellation()
        } catch {
            coder?.cancel()
            throw error
        }

        var result = [String: PortfolioRawBalance](minimumCapacity: assets.count)
        if let (xor, key) = request.native, let coder {
            if let data = values[key] {
                let operation = StorageDecodingOperation<AccountInfo>(path: .account, data: data)
                operation.codingFactory = try await withTaskCancellationHandler {
                    try await coder.value
                } onCancel: {
                    coder.cancel()
                }
                let info = try await run(operation)
                result[xor.id] = PortfolioRawBalance(
                    free: try amount(info.data.free, precision: xor.precision),
                    reserved: try amount(info.data.reserved, precision: xor.precision),
                    frozen: try amount(max(info.data.miscFrozen, info.data.feeFrozen), precision: xor.precision)
                )
            } else {
                coder.cancel()
                result[xor.id] = .zero
            }
        }

        for (key, token) in request.tokens {
            try Task.checkCancellation()
            guard let value = values[key] else {
                result[token.id] = .zero
                continue
            }
            let decoder = try ScaleDecoder(data: value)
            let data = try OrmlAccountData(scaleDecoder: decoder)
            guard decoder.remained == 0 else { throw PortfolioReaderError.invalidStorageResponse }
            result[token.id] = PortfolioRawBalance(
                free: try amount(data.free.value, precision: token.precision),
                reserved: try amount(data.reserved.value, precision: token.precision),
                frozen: try amount(data.frozen.value, precision: token.precision)
            )
        }
        return result
    }

    /// Convert the complete integer without NSDecimalNumber's exception-raising underflow behavior.
    /// A value the display type cannot represent exactly remains unavailable, never rounded to zero.
    private func amount(_ raw: BigUInt, precision: Int16) throws -> Decimal {
        if raw.isZero { return .zero }
        let digits = String(raw)
        let scale = Int(precision)
        let padded = String(repeating: "0", count: max(0, scale + 1 - digits.count)) + digits
        let split = padded.index(padded.endIndex, offsetBy: -scale)
        let text = scale == 0 ? padded : String(padded[..<split]) + "." + String(padded[split...])
        guard let value = Decimal.parseLocalizedAmount(text, locale: Locale(identifier: "en_US_POSIX")) else {
            throw PortfolioReaderError.unrepresentableBalance
        }
        return value
    }

    /// A null value is an authoritative absence. Missing, duplicate, foreign or malformed changes
    /// are incomplete reads and must not be presented as zero balances.
    private func storageValues(keys: [String], nativeKey: String?, engine: JSONRPCEngine) async throws -> [String: Data] {
        let operation = JSONRPCOperation<[[String]], [StorageUpdate]>(
            engine: engine, method: RPCMethod.queryStorageAt,
            parameters: [keys]
        )
        let updates = try await run(operation)
        guard updates.count == 1, let changes = updates.first?.changes else {
            throw PortfolioReaderError.invalidStorageResponse
        }
        return try PortfolioStorage.values(changes, keys: keys, nativeKey: nativeKey)
    }

    /// Enqueues `operation` (its dependencies must already be queued) and awaits its result.
    private func run<T>(_ operation: BaseOperation<T>) async throws -> T {
        try Task.checkCancellation()
        return try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, Error>) in
                operation.completionBlock = {
                    do {
                        continuation.resume(returning: try operation.extractNoCancellableResultData())
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
                queue.addOperation(operation)
            }
        }, onCancel: {
            operation.cancel()
        })
    }
}

/// Reads native XOR of a network account, read-only, with the app's own Nexus read (the one the
/// Wallet tab's network rows and the Networks screen use).
protocol PortfolioNexusBalanceReading: AnyObject {
    func xorBalance(account: NetworkAccount) async throws -> Decimal
}

final class PortfolioNexusBalanceReader: PortfolioNexusBalanceReading {
    private let readClient: NexusToriiReading

    init(readClient: NexusToriiReading = NexusToriiReadClient()) {
        self.readClient = readClient
    }

    func xorBalance(account: NetworkAccount) async throws -> Decimal {
        guard let configuration = NexusNetworkConfiguration.configuration(for: account.networkId),
              WalletNetworkDirectory.current.info(account.networkId).isLive else {
            throw PortfolioReaderError.noConnection
        }
        let current = try await readCurrentNexusXorBalance(account: account, configuration: configuration,
                                                           readClient: readClient)
        // An amount the display type cannot hold exactly is an unread balance, never zero or rounded.
        guard let amount = Decimal.parseLocalizedAmount(current.quantity.rawValue,
                                                        locale: Locale(identifier: "en_US_POSIX")) else {
            throw PortfolioReaderError.unrepresentableBalance
        }
        return amount
    }
}

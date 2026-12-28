// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

import BigInt
import Foundation
import SSFUtils

enum EthereumRPCError: Error, Equatable {
    /// Every endpoint that answered reported a chain other than Ethereum mainnet.
    case wrongChain
    case unavailable
    /// eth_call / eth_estimateGas reverted, with the contract's reason if it gave one.
    case reverted(reason: String?)
    case rejected(code: Int, message: String)
    case invalidResponse
}

protocol EthereumRPCTransport: AnyObject, Sendable {
    func post(_ url: URL, body: Data) async throws -> Data
}

final class URLSessionEthereumTransport: EthereumRPCTransport, @unchecked Sendable {
    static let maximumResponseBytes = 4 * 1024 * 1024
    private let session: URLSession

    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 30
        configuration.waitsForConnectivity = false
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: configuration)
    }

    func post(_ url: URL, body: Data) async throws -> Data {
        guard url.scheme == "https" else { throw EthereumRPCError.unavailable }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // Read as it arrives and dropped at the limit: an oversized answer is never held in memory whole.
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.expectedContentLength <= Int64(Self.maximumResponseBytes) else {
            throw EthereumRPCError.unavailable
        }
        return try await Self.collect(bytes, limit: Self.maximumResponseBytes)
    }

    /// The bytes of `source`, or `unavailable` as soon as there are more than `limit` (the rest is not read).
    static func collect<Source: AsyncSequence>(_ source: Source, limit: Int) async throws -> Data where Source.Element == UInt8 {
        var data = Data()
        for try await byte in source {
            guard data.count < limit else { throw EthereumRPCError.unavailable }
            data.append(byte)
        }
        return data
    }
}

struct EthereumLog: Equatable {
    let address: EthereumAddress
    let topics: [Data]
    let data: Data
}

struct EthereumReceipt: Equatable {
    let succeeded: Bool
    let blockNumber: BigUInt
    let logs: [EthereumLog]
    /// The block the receipt is in (the same height can hold another block after a reorganization).
    var blockHash: String?
}

/// Ethereum JSON-RPC over HTTPS, no API keys, no archive reads. Endpoints are
/// tried in order; each must answer `eth_chainId` = 0x1 before it is used.
actor EthereumRPCClient {
    enum Param: Encodable, Equatable {
        case string(String)
        case bool(Bool)
        case object([String: String])

        func encode(to encoder: Encoder) throws {
            var container = encoder.singleValueContainer()
            switch self {
            case let .string(value): try container.encode(value)
            case let .bool(value): try container.encode(value)
            case let .object(value): try container.encode(value)
            }
        }
    }

    private struct Request: Encodable {
        let jsonrpc = "2.0"
        let id: Int
        let method: String
        let params: [Param]
    }

    private struct RemoteError: Decodable {
        let code: Int
        let message: String
        let data: JSON?
    }

    private struct Envelope: Decodable {
        let id: Int
        let result: JSON?
        let error: RemoteError?

        private enum CodingKeys: String, CodingKey { case jsonrpc, id, result, error }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            guard try fields.decode(String.self, forKey: .jsonrpc) == "2.0",
                  fields.contains(.result) != fields.contains(.error) else {
                throw EthereumRPCError.invalidResponse
            }
            id = try fields.decode(Int.self, forKey: .id)
            result = try fields.decodeIfPresent(JSON.self, forKey: .result)
            error = fields.contains(.error) ? try fields.decode(RemoteError.self, forKey: .error) : nil
        }
    }

    private let endpoints: [URL]
    private let transport: EthereumRPCTransport
    private var verified: Set<URL> = []
    private var wrongChain: Set<URL> = []
    private var nextIdentifier = 1

    init(endpoints: [URL] = HashiBridgeContract.ethereumEndpoints,
         transport: EthereumRPCTransport = URLSessionEthereumTransport()) {
        self.endpoints = endpoints
        self.transport = transport
    }

    private func send(_ method: String, _ params: [Param], to url: URL) async throws -> Envelope {
        nextIdentifier += 1
        // The actor can serve another request while this one awaits its reply.
        let id = nextIdentifier
        let body = try JSONEncoder().encode(Request(id: id, method: method, params: params))
        let data = try await transport.post(url, body: body)
        guard let envelope = try? JSONDecoder().decode(Envelope.self, from: data), envelope.id == id else {
            throw EthereumRPCError.invalidResponse
        }
        return envelope
    }

    private func verifyChain(_ url: URL) async throws -> Bool {
        if verified.contains(url) { return true }
        if wrongChain.contains(url) { return false }
        let envelope = try await send("eth_chainId", [], to: url)
        guard let text = envelope.result?.stringValue, let chain = try? EthereumHex.parseQuantity(text) else {
            throw EthereumRPCError.invalidResponse
        }
        guard chain == HashiBridgeContract.ethereumChainId else {
            wrongChain.insert(url)
            return false
        }
        verified.insert(url)
        return true
    }

    static func isRevert(code: Int, message: String) -> Bool {
        code == 3 || message.lowercased().contains("revert")
    }

    static func revertReason(message: String, data: JSON?) -> String? {
        if let hex = data?.stringValue, let bytes = try? EthereumHex.data(hex),
           let reason = EthereumABI.revertReason(bytes) {
            return reason
        }
        if let range = message.range(of: "execution reverted: ") {
            return String(message[range.upperBound...])
        }
        return nil
    }

    /// The `result` of the first qualified endpoint that answers. A revert of
    /// a read or an estimate is the contract's answer and is not retried.
    /// (`eth_sendRawTransaction` has rules of its own: `sendRawTransaction`.)
    func call(_ method: String, _ params: [Param]) async throws -> JSON {
        try await firstResult(method, params) { $0 }
    }

    private func firstResult<T>(_ method: String, _ params: [Param], decode: (JSON) throws -> T) async throws -> T {
        var lastError: Error = EthereumRPCError.unavailable
        for url in endpoints {
            do {
                guard try await verifyChain(url) else { continue }
            } catch {
                lastError = (error as? EthereumRPCError) ?? EthereumRPCError.unavailable
                continue
            }
            do {
                let envelope = try await send(method, params, to: url)
                if let error = envelope.error {
                    if ["eth_call", "eth_estimateGas"].contains(method), Self.isRevert(code: error.code, message: error.message) {
                        throw EthereumRPCError.reverted(reason: Self.revertReason(message: error.message, data: error.data))
                    }
                    lastError = EthereumRPCError.rejected(code: error.code, message: error.message)
                    continue
                }
                // Decode before selecting the endpoint. Only an explicit null can mean pending.
                return try decode(envelope.result ?? .null)
            } catch let error as EthereumRPCError {
                switch error {
                case .reverted, .rejected: throw error
                default: lastError = error
                }
            } catch {
                lastError = EthereumRPCError.unavailable
            }
        }
        if !wrongChain.isEmpty, verified.isEmpty { throw EthereumRPCError.wrongChain }
        throw lastError
    }

    /// A provider's answer that says nothing about the transaction itself: a rate limit, a quota, an
    /// overloaded or failing node (also when it comes as a JSON-RPC error with HTTP 200). It is no
    /// refusal: the next endpoint is asked, and if none settles it the answer is "unknown".
    static func isNoAnswer(code: Int, message: String) -> Bool {
        if [-32005, -32603, -32002, -32004, -32601, -32016, -32029, -32097, 429].contains(code) { return true }
        let text = message.lowercased()
        return ["rate limit", "ratelimit", "too many requests", "limit exceeded", "capacity", "timeout", "timed out",
                "temporarily", "unavailable", "overloaded", "try again", "internal error", "method not", "not supported",
                "unauthorized", "forbidden", "api key", "quota", "credits"].contains { text.contains($0) }
    }

    /// A node's way of saying it already holds these very bytes: geth's "already known", Erigon's and
    /// Besu's "known transaction", Nethermind's "AlreadyKnown", "transaction already imported". Never
    /// part of another word: "unknown transaction type" is a refusal.
    static func isAlreadyKnown(_ message: String) -> Bool {
        let text = message.lowercased()
        if text.contains("alreadyknown") || text.contains("already imported") { return true }
        for phrase in ["already known", "known transaction"] {
            var search = text.startIndex ..< text.endIndex
            while let found = text.range(of: phrase, range: search) {
                let standsAlone = found.lowerBound == text.startIndex || !text[text.index(before: found.lowerBound)].isLetter
                if standsAlone { return true }
                search = found.upperBound ..< text.endIndex
            }
        }
        return false
    }

    /// One endpoint's own answer (no fallback to another): the `result`, `rejected` for a JSON-RPC
    /// error, `wrongChain`, or `unavailable`.
    private func ask(_ method: String, _ params: [Param], at url: URL) async throws -> JSON {
        guard try await verifyChain(url) else { throw EthereumRPCError.wrongChain }
        let envelope = try await send(method, params, to: url)
        if let error = envelope.error { throw EthereumRPCError.rejected(code: error.code, message: error.message) }
        return envelope.result ?? .null
    }

    private func quantity(_ method: String, _ params: [Param]) async throws -> BigUInt {
        guard let text = try await call(method, params).stringValue else { throw EthereumRPCError.invalidResponse }
        return try EthereumHex.parseQuantity(text)
    }

    func chainId() async throws -> BigUInt { try await quantity("eth_chainId", []) }

    func blockNumber() async throws -> BigUInt { try await quantity("eth_blockNumber", []) }

    func balance(of address: EthereumAddress) async throws -> BigUInt {
        try await quantity("eth_getBalance", [.string(address.lowercased), .string("latest")])
    }

    /// `finalized`: read at the last block Ethereum has finalized (no reorganization undoes it).
    func ethCall(to: EthereumAddress, data: Data, from: EthereumAddress? = nil, finalized: Bool = false) async throws -> Data {
        var object = ["to": to.lowercased, "data": EthereumHex.string(data)]
        if let from { object["from"] = from.lowercased }
        guard let text = try await call("eth_call", [.object(object), .string(finalized ? "finalized" : "latest")]).stringValue else {
            throw EthereumRPCError.invalidResponse
        }
        return try EthereumHex.data(text)
    }

    func pendingNonce(of address: EthereumAddress) async throws -> BigUInt {
        try await quantity("eth_getTransactionCount", [.string(address.lowercased), .string("pending")])
    }

    func estimateGas(from: EthereumAddress, to: EthereumAddress, value: BigUInt, data: Data) async throws -> BigUInt {
        try await quantity("eth_estimateGas", [.object([
            "from": from.lowercased, "to": to.lowercased,
            "value": EthereumHex.quantity(value), "data": EthereumHex.string(data)
        ])])
    }

    func maxPriorityFeePerGas() async throws -> BigUInt { try await quantity("eth_maxPriorityFeePerGas", []) }

    /// The number of the last block Ethereum has finalized: what is in it, or below, stays. An endpoint that
    /// answers without a block (null, or no number) is passed over for the next one.
    func finalizedBlockNumber() async throws -> BigUInt {
        try await number(ofBlock: "finalized")
    }

    /// Whether `receipt` is in a block Ethereum has finalized: its height is at or below the finalized block, and
    /// the block at that height (which can no longer change) is the very block the receipt names. A receipt
    /// from a block that a reorganization replaced is not final, whatever its height.
    func isFinal(_ receipt: EthereumReceipt) async throws -> Bool {
        guard let mined = receipt.blockHash, try await finalizedBlockNumber() >= receipt.blockNumber else { return false }
        return try await hash(ofBlock: EthereumHex.quantity(receipt.blockNumber)) == mined.lowercased()
    }

    private func number(ofBlock tag: String) async throws -> BigUInt {
        try await firstBlockField("number", ofBlock: tag) { try EthereumHex.parseQuantity($0) }
    }

    private func hash(ofBlock tag: String) async throws -> String {
        try await firstBlockField("hash", ofBlock: tag) { text in
            guard (try? EthereumHex.data(text, length: 32)) != nil else { throw EthereumRPCError.invalidResponse }
            return text.lowercased()
        }
    }

    /// A field of a block from the first endpoint that serves the block with it.
    private func firstBlockField<T>(_ field: String, ofBlock tag: String, _ parse: (String) throws -> T) async throws -> T {
        var lastError: Error = EthereumRPCError.unavailable
        for url in endpoints {
            do {
                let block = try await ask("eth_getBlockByNumber", [.string(tag), .bool(false)], at: url)
                guard let text = block[field]?.stringValue else { throw EthereumRPCError.invalidResponse }
                return try parse(text)
            } catch {
                lastError = error
            }
        }
        if !wrongChain.isEmpty, verified.isEmpty { throw EthereumRPCError.wrongChain }
        throw lastError
    }

    /// The account's transaction count as of the last finalized block.
    func finalizedNonce(of address: EthereumAddress) async throws -> BigUInt {
        try await quantity("eth_getTransactionCount", [.string(address.lowercased), .string("finalized")])
    }

    func latestBaseFee() async throws -> BigUInt {
        let block = try await call("eth_getBlockByNumber", [.string("latest"), .bool(false)])
        guard let text = block["baseFeePerGas"]?.stringValue else { throw EthereumRPCError.invalidResponse }
        return try EthereumHex.parseQuantity(text)
    }

    /// Broadcasts signed bytes to the endpoints in turn until one takes them. A node that already
    /// holds them counts as taking them; the hash is always the locally computed one.
    ///
    /// `rejected` is thrown only when every endpoint that could be reached refused the bytes
    /// themselves. One provider's refusal while another gave no usable answer (it failed in
    /// transit, or answered with a rate limit or an error of its own) is `unavailable`: the bytes
    /// may be on their way, and nothing is concluded from it.
    func sendRawTransaction(_ signed: EthereumSignedTransaction) async throws -> String {
        let local = EthereumHex.string(signed.hash)
        let raw = EthereumHex.string(signed.raw)
        var refusals: [EthereumRPCError] = []
        var unsettled = false
        for url in endpoints {
            do {
                guard try await verifyChain(url) else { continue }
            } catch {
                // Not reached at all: it was not offered the bytes.
                continue
            }
            do {
                let envelope = try await send("eth_sendRawTransaction", [.string(raw)], to: url)
                if let error = envelope.error {
                    if Self.isAlreadyKnown(error.message) { return local }
                    if Self.isNoAnswer(code: error.code, message: error.message) {
                        unsettled = true
                    } else {
                        refusals.append(.rejected(code: error.code, message: error.message))
                    }
                    continue
                }
                guard envelope.result?.stringValue?.lowercased() == local else {
                    unsettled = true
                    continue
                }
                return local
            } catch {
                // Sent, and no answer: the node may have taken them.
                unsettled = true
            }
        }
        if refusals.isEmpty {
            if !wrongChain.isEmpty, verified.isEmpty { throw EthereumRPCError.wrongChain }
            throw EthereumRPCError.unavailable
        }
        if unsettled { throw EthereumRPCError.unavailable }
        // "nonce too low" (the nonce is taken, perhaps by these very bytes) is the answer the caller acts on first.
        let nonceTaken = refusals.first { error in
            if case let .rejected(_, message) = error { return message.lowercased().contains("nonce too low") }
            return false
        }
        throw nonceTaken ?? refusals[0]
    }

    /// Whether no endpoint holds a transaction of `signer` at `nonce`: every endpoint that answers
    /// knows none of `hashes` (pending or mined) and counts no pending transaction at the nonce.
    /// True only when at least two endpoints answered both questions (all of them, when fewer are
    /// configured) and none of them disagreed; an endpoint that does not answer proves nothing.
    /// `everyEndpoint`: every configured endpoint must answer (one that is silent may be the one holding it).
    func isHeldNowhere(hashes: [String], signer: EthereumAddress, nonce: BigUInt, everyEndpoint: Bool = false) async -> Bool {
        var agreed = 0
        for url in endpoints {
            do {
                for hash in hashes {
                    guard try await ask("eth_getTransactionByHash", [.string(hash)], at: url).isNull else { return false }
                }
                guard let text = try await ask("eth_getTransactionCount", [.string(signer.lowercased), .string("pending")],
                                               at: url).stringValue else { continue }
                guard try EthereumHex.parseQuantity(text) <= nonce else { return false }
                agreed += 1
            } catch {
                continue
            }
        }
        // At least one answer always: with no endpoint configured nothing is known, and nothing is let go.
        return agreed >= max(1, everyEndpoint ? endpoints.count : min(2, endpoints.count))
    }

    /// Whether no endpoint has a receipt for any of `hashes`: at least two endpoints (all of them, when fewer are
    /// configured) answered for every hash, and none of them has one. One endpoint's empty answer may only mean
    /// it lags or prunes; another may serve the receipt.
    func isMinedNowhere(hashes: [String]) async -> Bool {
        var agreed = 0
        for url in endpoints {
            do {
                for hash in hashes {
                    guard try await ask("eth_getTransactionReceipt", [.string(hash)], at: url).isNull else { return false }
                }
                agreed += 1
            } catch {
                continue
            }
        }
        return agreed >= max(1, min(2, endpoints.count))
    }

    func receipt(_ txHash: String) async throws -> EthereumReceipt? {
        _ = try EthereumHex.data(txHash, length: 32)
        return try await firstResult("eth_getTransactionReceipt", [.string(txHash)]) { result in
            if result.isNull { return nil }
            guard let status = result["status"]?.stringValue, let block = result["blockNumber"]?.stringValue,
                  let blockHash = result["blockHash"]?.stringValue, let entries = result["logs"]?.arrayValue,
                  result["transactionHash"]?.stringValue?.lowercased() == txHash.lowercased() else {
                throw EthereumRPCError.invalidResponse
            }
            let code = try EthereumHex.parseQuantity(status)
            guard code == 0 || code == 1 else { throw EthereumRPCError.invalidResponse }
            _ = try EthereumHex.data(blockHash, length: 32)
            let logs = try entries.map { log -> EthereumLog in
                guard let address = log["address"]?.stringValue, let data = log["data"]?.stringValue,
                      let topics = log["topics"]?.arrayValue else { throw EthereumRPCError.invalidResponse }
                return EthereumLog(address: try EthereumAddress(string: address.lowercased()),
                                   topics: try topics.map { try EthereumHex.data($0.stringValue ?? "", length: 32) },
                                   data: try EthereumHex.data(data))
            }
            return EthereumReceipt(succeeded: code == 1, blockNumber: try EthereumHex.parseQuantity(block),
                                   logs: logs, blockHash: blockHash.lowercased())
        }
    }

    func latestNonce(of address: EthereumAddress) async throws -> BigUInt {
        try await quantity("eth_getTransactionCount", [.string(address.lowercased), .string("latest")])
    }

    /// The account's contract code; empty for an ordinary account.
    func code(at address: EthereumAddress) async throws -> Data {
        guard let text = try await call("eth_getCode", [.string(address.lowercased), .string("latest")]).stringValue else {
            throw EthereumRPCError.invalidResponse
        }
        return try EthereumHex.data(text)
    }
}

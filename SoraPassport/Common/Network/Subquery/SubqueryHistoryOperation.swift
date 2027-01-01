// This file is part of the SORA network and Polkaswap app.

// Copyright (c) 2022, 2023, Polka Biome Ltd. All rights reserved.
// SPDX-License-Identifier: Apache-2.0

// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     https://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

import Foundation
import RobinHood
import SSFUtils
import sorawallet

typealias PIHistoryBlockHashResolver =
    @Sendable (Int) async throws -> String?

enum PIHistoryCheckpointValidator {
    private static let maximumRecords = 100
    private static let maximumConcurrentRPCChecks = 8

    static func validate(
        _ elements: [PIHistoryElement],
        expectedAddress: String,
        finalizedCheckpoint: Int,
        indexedCheckpointHash: String? = nil,
        canonicalBlockHash: @escaping PIHistoryBlockHashResolver
    ) async throws {
        try Task.checkCancellation()
        guard
            !expectedAddress.isEmpty,
            expectedAddress.utf8.count <= 512,
            expectedAddress ==
                expectedAddress.trimmingCharacters(
                    in: .whitespacesAndNewlines
                ),
            finalizedCheckpoint > 0,
            elements.count <= maximumRecords
        else {
            throw PIIndexerError.invalidResponse
        }

        var expectedHashesByHeight: [Int: String] = [:]
        if let indexedCheckpointHash {
            guard
                let normalizedCheckpointHash =
                    normalizedBlockHash(indexedCheckpointHash)
            else {
                throw PIIndexerError.invalidChainIdentity
            }
            expectedHashesByHeight[finalizedCheckpoint] =
                normalizedCheckpointHash
        }
        var historyIdentifiers = Set<String>()
        for element in elements {
            guard
                executionSucceeded(element.execution) != nil,
                isNonNegativeIntegerQuantity(element.networkFee),
                let timestamp = element.timestamp,
                timestamp >= 0,
                element.address == expectedAddress ||
                    element.dataFrom == expectedAddress ||
                    element.dataTo == expectedAddress,
                let canonicalIdentifier = canonicalHistoryIdentifier(
                    element.id
                ),
                historyIdentifiers.insert(canonicalIdentifier).inserted,
                let height = element.blockHeight,
                height >= 0,
                height <= finalizedCheckpoint,
                let rawHash = element.blockHash,
                let blockHash = normalizedBlockHash(rawHash)
            else {
                throw PIIndexerError.invalidChainIdentity
            }
            if let existing = expectedHashesByHeight[height] {
                guard existing == blockHash else {
                    throw PIIndexerError.invalidChainIdentity
                }
            } else {
                expectedHashesByHeight[height] = blockHash
            }
        }

        let checkpoints = expectedHashesByHeight.sorted {
            $0.key < $1.key
        }
        // A slow height occupies one slot. Refill each other slot as soon
        // as its check succeeds, and stop scheduling on the first failure.
        try await withThrowingTaskGroup(of: Void.self) { group in
            for (index, checkpoint) in checkpoints.enumerated() {
                if index >= maximumConcurrentRPCChecks {
                    try await group.next()
                }
                try Task.checkCancellation()
                group.addTask {
                    try Task.checkCancellation()
                    guard let actual = try await canonicalBlockHash(checkpoint.key),
                          Self.normalizedBlockHash(actual) == checkpoint.value else {
                        throw PIIndexerError.invalidChainIdentity
                    }
                }
            }
            while try await group.next() != nil {
                try Task.checkCancellation()
            }
        }
    }

    static func normalizedTransactionHash(
        _ value: String
    ) -> String? {
        hashPayload(value, prefixRequired: false).flatMap(canonicalHash)
    }

    static func normalizedBlockHash(
        _ value: String
    ) -> String? {
        hashPayload(value, prefixRequired: true).flatMap(canonicalHash)
    }

    static func executionSucceeded(_ value: PIJSONValue?) -> Bool? {
        guard
            let value,
            case let .object(object) = value,
            let rawSuccess = object["success"],
            case let .bool(success) = rawSuccess
        else {
            return nil
        }
        return success
    }

    static func isNonNegativeIntegerQuantity(_ value: PIQuantity?) -> Bool {
        // PIQuantity already checked the entire number, including leading zeros.
        // A fee may have neither a minus sign (even -0) nor a decimal point.
        guard let value else { return false }
        return value.rawValue.utf8.allSatisfy { (0x30 ... 0x39).contains($0) }
    }

    /// General PI history includes bounded synthetic identifiers for indexed
    /// events which do not have their own extrinsic hash (for example an
    /// incoming bridge mint). Pending reconciliation uses the stricter
    /// `normalizedTransactionHash` path instead.
    static func isValidHistoryIdentifier(_ value: String) -> Bool {
        canonicalHistoryIdentifier(value) != nil
    }

    /// Canonicalizes genuine transaction hashes for duplicate/repeated-page
    /// checks while preserving PI's bounded synthetic event identifiers.
    static func canonicalHistoryIdentifier(_ value: String) -> String? {
        guard !value.isEmpty, value.utf8.count <= 512 else { return nil }
        if let payload = hashPayload(value, prefixRequired: false) {
            // A zero hash is invalid, never a synthetic event identifier.
            return canonicalHash(payload)
        }
        guard
            value == value.trimmingCharacters(
                in: .whitespacesAndNewlines
            ),
            !value.unicodeScalars.contains(where: {
                CharacterSet.controlCharacters.contains($0)
            })
        else {
            return nil
        }
        return value
    }

    private static func hashPayload(
        _ value: String,
        prefixRequired: Bool
    ) -> Substring? {
        let length = value.utf8.count
        let payload: Substring
        if length == 66, value.hasPrefix("0x") || value.hasPrefix("0X") {
            payload = value.dropFirst(2)
        } else if length == 64, !prefixRequired {
            payload = value[...]
        } else {
            return nil
        }
        guard payload.utf8.allSatisfy({
            (0x30 ... 0x39).contains($0) ||
                (0x41 ... 0x46).contains($0) ||
                (0x61 ... 0x66).contains($0)
        }) else { return nil }
        return payload
    }

    private static func canonicalHash(_ payload: Substring) -> String? {
        guard payload.utf8.contains(where: { $0 != 0x30 }) else { return nil }
        return "0x\(payload.lowercased())"
    }
}

enum PIHistoryPageValidator {
    static func validate(
        _ response: PIConnection<PIHistoryElement>,
        hasPriorPage: Bool,
        pageSize: Int
    ) throws -> [PIHistoryElement] {
        let count = response.valueCount
        guard
            (1 ... 100).contains(pageSize),
            count <= response.totalCount,
            count <= pageSize,
            (response.nodes != nil) != (response.edges != nil),
            response.pageInfo.hasPreviousPage == hasPriorPage,
            response.pageInfo.hasNextPage
                ? (count > 0 && count < response.totalCount)
                : (hasPriorPage || count == response.totalCount)
        else {
            throw PIIndexerError.invalidResponse
        }
        let values = response.values
        var seen = Set<String>(minimumCapacity: count)
        for row in values {
            guard let id = PIHistoryCheckpointValidator.canonicalHistoryIdentifier(row.id),
                  seen.insert(id).inserted else {
                throw PIIndexerError.invalidResponse
            }
        }
        return values
    }
}

/// Stores only history pages that already passed live PI identity, finalized
/// checkpoint, and canonical SORA2 RPC hash validation. Raw GraphQL cache
/// entries are never promoted to this cache until those checks complete.
actor PIValidatedHistoryCache {
    static let shared = PIValidatedHistoryCache()

    struct Entry: Codable, Equatable {
        let schemaVersion: Int
        let savedAt: Date
        let address: String
        let count: Int
        let page: Int
        let finalizedCheckpoint: Int
        let indexedCheckpointHash: String?
        let endCursor: String?
        let endReached: Bool
        let elements: [PIHistoryElement]
        /// Absent in entries saved before 3.9.0 added the signer-only
        /// fallback; those were all-roles reads.
        var coverage: PIHistoryCoverage? = nil
    }

    private struct Envelope: Decodable {
        let entry: Entry
        let digest: String
    }

    private static let schemaVersion = 1
    private static let maximumAge: TimeInterval = 24 * 60 * 60
    private static let maximumEntryBytes = 4 * 1_024 * 1_024
    private static let maximumTotalBytes = 32 * 1_024 * 1_024
    private static let maximumEntries = 64
    /// A read that was already running when its account was removed answers within this time.
    private static let lateAnswer: TimeInterval = 120
    private static let counts = 1 ... 100
    private static let pages = 1 ... 20

    private let files: PICacheFiles
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    private var removedAt: [String: Date] = [:]

    init(
        baseURL: URL? = nil,
        fileManager: FileManager = .default
    ) {
        let base = baseURL ?? ((try? fileManager.url(
            for: .cachesDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )) ?? fileManager.temporaryDirectory)
        let directory = base.appendingPathComponent(
            "PIValidatedHistoryV1",
            isDirectory: true
        )
        files = PICacheFiles(directory: directory, fileManager: fileManager,
                             maximumEntryBytes: Self.maximumEntryBytes, maximumTotalBytes: Self.maximumTotalBytes,
                             maximumEntries: Self.maximumEntries, maximumAge: Self.maximumAge)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        self.encoder = encoder
        decoder = JSONDecoder()
        try? fileManager.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
    }

    func save(
        address: String,
        count: Int,
        page: Int,
        finalizedCheckpoint: Int,
        indexedCheckpointHash: String?,
        endCursor: String?,
        endReached: Bool,
        elements: [PIHistoryElement],
        coverage: PIHistoryCoverage = .allRoles,
        savedAt: Date = Date()
    ) {
        if let removal = removedAt[address], savedAt.timeIntervalSince(removal) < Self.lateAnswer {
            return
        }
        let entry = Entry(
            schemaVersion: Self.schemaVersion,
            savedAt: savedAt,
            address: address,
            count: count,
            page: page,
            finalizedCheckpoint: finalizedCheckpoint,
            indexedCheckpointHash: indexedCheckpointHash,
            endCursor: endCursor,
            endReached: endReached,
            elements: elements,
            coverage: coverage
        )
        guard
            Self.isStructurallyValid(
                entry,
                address: address,
                count: count,
                page: page,
                now: savedAt
            ),
            let entryData = try? encoder.encode(entry)
        else {
            return
        }
        // Reuse the sorted JSON bytes used for the digest. Only a fixed-length
        // hex string and the encoder's output go into this v1 envelope.
        guard entryData.count <= Self.maximumEntryBytes else { return }
        let digest = PICacheFiles.digest(entryData)
        var data = Data(#"{"digest":"\#(digest)","entry":"#.utf8)
        data.append(entryData)
        data.append(contentsOf: "}".utf8)
        files.write(data, as: Self.filename(address: address, count: count, page: page))
    }

    func load(
        address: String,
        count: Int,
        page: Int,
        now: Date = Date()
    ) -> Entry? {
        guard Self.counts.contains(count), Self.pages.contains(page) else { return nil }
        let name = Self.filename(address: address, count: count, page: page)
        guard let data = files.read(name) else { return nil }
        guard
            let envelope = try? decoder.decode(
                Envelope.self,
                from: data
            ),
            let entryData = try? encoder.encode(envelope.entry),
            PICacheFiles.digest(entryData) == envelope.digest,
            Self.isStructurallyValid(
                envelope.entry,
                address: address,
                count: count,
                page: page,
                now: now
            )
        else {
            files.remove(name)
            return nil
        }
        return envelope.entry
    }

    /// Deletes every page saved for a removed account. The names hide the address, so each name the
    /// cache can have for it is made and looked up.
    func remove(address: String, now: Date = Date()) {
        removedAt[address] = now
        files.removePages { names in
            var matches = Set<String>()
            for count in Self.counts {
                for page in Self.pages {
                    let name = Self.filename(address: address, count: count, page: page)
                    if names.contains(name) {
                        matches.insert(name)
                        if matches.count == names.count { return matches }
                    }
                }
            }
            return matches
        }
    }

    private static func filename(address: String, count: Int, page: Int) -> String {
        let key = "\(address.utf8.count):\(address)|\(count)|\(page)"
        return PICacheFiles.digest(Data(key.utf8)) + ".json"
    }

    private static func isStructurallyValid(
        _ entry: Entry,
        address: String,
        count: Int,
        page: Int,
        now: Date
    ) -> Bool {
        let age = now.timeIntervalSince(entry.savedAt)
        guard
            entry.schemaVersion == schemaVersion,
            entry.address == address,
            entry.count == count,
            entry.page == page,
            counts.contains(count),
            pages.contains(page),
            entry.finalizedCheckpoint > 0,
            age >= 0,
            age <= maximumAge,
            entry.elements.count <= count,
            (entry.endCursor?.utf8.count ?? 0) <= 4_096,
            entry.endCursor == nil ||
                !(entry.endCursor?.isEmpty ?? true),
            entry.endReached ||
                (!entry.elements.isEmpty && entry.endCursor != nil)
        else {
            return false
        }

        if let checkpointHash = entry.indexedCheckpointHash,
           PIHistoryCheckpointValidator.normalizedBlockHash(
               checkpointHash
           ) == nil {
            return false
        }

        var hashesByHeight: [Int: String] = [:]
        var historyIdentifiers = Set<String>()
        for element in entry.elements {
            guard
                PIHistoryCheckpointValidator.executionSucceeded(
                    element.execution
                ) != nil,
                PIHistoryCheckpointValidator.isNonNegativeIntegerQuantity(
                    element.networkFee
                ),
                let timestamp = element.timestamp,
                timestamp >= 0,
                element.address == address ||
                    element.dataFrom == address ||
                    element.dataTo == address,
                let canonicalIdentifier = PIHistoryCheckpointValidator
                    .canonicalHistoryIdentifier(
                    element.id
                ),
                historyIdentifiers.insert(canonicalIdentifier).inserted,
                let height = element.blockHeight,
                height >= 0,
                height <= entry.finalizedCheckpoint,
                let blockHash = element.blockHash.flatMap(
                    PIHistoryCheckpointValidator
                        .normalizedBlockHash
                )
            else {
                return false
            }
            if let existing = hashesByHeight[height],
               existing != blockHash {
                return false
            }
            hashesByHeight[height] = blockHash
        }
        if
            let checkpointHash = entry.indexedCheckpointHash.flatMap(
                PIHistoryCheckpointValidator.normalizedBlockHash
            ),
            let historyHash =
                hashesByHeight[entry.finalizedCheckpoint],
            historyHash != checkpointHash
        {
            return false
        }
        return true
    }
}

enum PISoraHistoryBlockResolver {
    static func canonicalBlockHash(
        at height: Int,
        engine: JSONRPCEngine? = ChainRegistryFacade.sharedRegistry
            .getConnection(for: Chain.sora.genesisHash())
    ) async throws -> String? {
        guard height >= 0, let engine else {
            throw PIIndexerError.invalidChainIdentity
        }
        try Task.checkCancellation()
        // A cancelled iterator wakes even if the node never replies. The
        // request ID is available before we wait, including for inline replies.
        let (replies, reply) = AsyncStream<Result<String?, Swift.Error>>.makeStream(
            bufferingPolicy: .bufferingOldest(1)
        )
        let requestID = try engine.callMethod(RPCMethod.getBlockHash, params: [height]) {
            (result: Result<String?, Swift.Error>) in
            reply.yield(result)
            reply.finish()
        }
        var iterator = replies.makeAsyncIterator()
        guard let result = await iterator.next() else {
            engine.cancelForIdentifier(requestID)
            throw CancellationError()
        }
        try Task.checkCancellation()
        return try result.get()
    }
}

public final class SubqueryHistoryOperation<ResultType>:
    PIAsyncOperation<ResultType>,
    @unchecked Sendable
{
    private let address: String
    private let count: Int
    private let page: Int
    private let client: PIIndexerClient
    private let filter: ((TxHistoryItem) -> Bool)?
    private let canonicalBlockHash: PIHistoryBlockHashResolver
    private let validatedHistoryCache: PIValidatedHistoryCache
    private let coverageLock = NSLock()
    private var resultCoverage: PIHistoryCoverage = .allRoles

    /// The account roles the returned page covers. Read it after the
    /// operation finished.
    var historyCoverage: PIHistoryCoverage {
        coverageLock.lock()
        defer { coverageLock.unlock() }
        return resultCoverage
    }

    private func setHistoryCoverage(_ coverage: PIHistoryCoverage) {
        coverageLock.lock()
        resultCoverage = coverage
        coverageLock.unlock()
    }

    private var resultCachedAt: Date?

    /// `nil` when the returned page was read from PI just now. Otherwise PI
    /// could not be read and the page is the one an earlier read saved, at
    /// this time. Rows shift between two moments, so the caller must not
    /// continue a list of one kind with a page of the other. Read it after
    /// the operation finished.
    var cachedAt: Date? {
        coverageLock.lock()
        defer { coverageLock.unlock() }
        return resultCachedAt
    }

    private func setCachedAt(_ date: Date?) {
        coverageLock.lock()
        resultCachedAt = date
        coverageLock.unlock()
    }

    public convenience init(
        address: String,
        count: Int,
        page: Int,
        filter: ((TxHistoryItem) -> Bool)? = nil
    ) {
        self.init(
            address: address,
            count: count,
            page: page,
            filter: filter,
            client: PIIndexerClient(),
            canonicalBlockHash: { height in
                try await PISoraHistoryBlockResolver.canonicalBlockHash(at: height)
            }
        )
    }

    init(
        address: String,
        count: Int,
        page: Int,
        filter: ((TxHistoryItem) -> Bool)?,
        client: PIIndexerClient,
        canonicalBlockHash: @escaping PIHistoryBlockHashResolver,
        validatedHistoryCache: PIValidatedHistoryCache = .shared
    ) {
        self.address = address
        self.count = count
        self.page = page
        self.filter = filter
        self.client = client
        self.canonicalBlockHash = canonicalBlockHash
        self.validatedHistoryCache = validatedHistoryCache

        super.init()
    }

    override public func execute() async throws -> ResultType {
        guard
            (1 ... 100).contains(count),
            (1 ... 20).contains(page)
        else {
            throw PIIndexerError.paginationLimit
        }
        do {
            let pageRead = try await client.qualifiedHistoryPageWithCoverage(
                address: address,
                first: count,
                page: page
            )
            let qualified = pageRead.read
            guard
                let qualification = qualified.qualification,
                qualification.source == .live
            else {
                throw PIIndexerError.missingChainIdentityCapability
            }
            let health = qualification.health
            let response = qualified.value
            try Task.checkCancellation()
            let values = try PIHistoryPageValidator.validate(
                response,
                hasPriorPage: page > 1,
                pageSize: count
            )
            guard
                let finalizedCheckpoint = health.finalizedCheckpoint
            else {
                throw PIIndexerError.invalidResponse
            }
            try await PIHistoryCheckpointValidator.validate(
                values,
                expectedAddress: address,
                finalizedCheckpoint: finalizedCheckpoint,
                indexedCheckpointHash: health.latestIndexedBlockHash,
                canonicalBlockHash: canonicalBlockHash
            )
            try Task.checkCancellation()
            await validatedHistoryCache.save(
                address: address,
                count: count,
                page: page,
                finalizedCheckpoint: finalizedCheckpoint,
                indexedCheckpointHash:
                    health.latestIndexedBlockHash,
                endCursor: response.pageInfo.endCursor,
                endReached: !response.pageInfo.hasNextPage,
                elements: values,
                coverage: pageRead.coverage
            )
            setHistoryCoverage(pageRead.coverage)
            setCachedAt(nil)
            return try makeResult(
                values,
                endCursor: response.pageInfo.endCursor,
                endReached: !response.pageInfo.hasNextPage
            )
        } catch {
            guard
                Self.allowsValidatedOfflineFallback(error),
                let cached = await validatedHistoryCache.load(
                    address: address,
                    count: count,
                    page: page
                )
            else {
                throw error
            }
            try Task.checkCancellation()
            setHistoryCoverage(cached.coverage ?? .allRoles)
            setCachedAt(cached.savedAt)
            return try makeResult(
                cached.elements,
                endCursor: cached.endCursor,
                endReached: cached.endReached
            )
        }
    }

    private func makeResult(
        _ values: [PIHistoryElement],
        endCursor: String?,
        endReached: Bool
    ) throws -> ResultType {
        let mapped = try values
            .map(Self.makeLegacyItem)
            .filter { item in
                filter?(item) ?? true
            }
        let legacy = TxHistoryResult<TxHistoryItem>(
            endCursor: endCursor,
            endReached: endReached,
            page: Int64(page),
            items: mapped,
            errorMessage: nil
        )
        guard let typedResult = legacy as? ResultType else {
            throw PIIndexerError.invalidResponse
        }
        return typedResult
    }

    private static func allowsValidatedOfflineFallback(
        _ error: Swift.Error
    ) -> Bool {
        if let urlError = error as? URLError {
            return PIIndexerClient.allowsOfflineTransportFallback(
                urlError
            )
        }
        if let indexerError = error as? PIIndexerError {
            // PI unreachable or overloaded, or without one consistent fresh
            // checkpoint even after the bounded retry: show the last page
            // that passed block-hash validation instead of an empty list.
            return indexerError.allowsOfflineFallback
        }
        let nsError = error as NSError
        guard nsError.domain == NSURLErrorDomain else {
            return false
        }
        let code = URLError.Code(rawValue: nsError.code)
        return PIIndexerClient.allowsOfflineTransportFallback(
            URLError(code)
        )
    }

    private static func makeLegacyItem(
        _ element: PIHistoryElement
    ) throws -> TxHistoryItem {
        guard
            let executionSuccess = PIHistoryCheckpointValidator
                .executionSucceeded(element.execution),
            PIHistoryCheckpointValidator.isNonNegativeIntegerQuantity(
                element.networkFee
            ),
            let networkFee = element.networkFee?.rawValue,
            let timestamp = element.timestamp,
            timestamp >= 0,
            let canonicalID = PIHistoryCheckpointValidator.canonicalHistoryIdentifier(element.id),
            let blockHash = element.blockHash.flatMap(
                PIHistoryCheckpointValidator.normalizedBlockHash
            )
        else {
            throw PIIndexerError.invalidResponse
        }
        let data = parameters(from: element.data)
        let nested = element.calls?.nodes.map { call in
            TxHistoryItemNested(
                module: call.module ?? "",
                method: call.method ?? "",
                hash: canonicalID,
                data: parameters(from: call.data) ?? []
            )
        }

        return TxHistoryItem(
            id: canonicalID,
            blockHash: blockHash,
            module: element.module ?? "",
            method: element.method ?? "",
            timestamp: String(timestamp),
            networkFee: networkFee,
            success: executionSuccess,
            data: data,
            nestedData: nested
        )
    }

    private static func parameters(from value: PIJSONValue?) -> [TxHistoryItemParam]? {
        guard
            let value,
            case let .object(object) = value
        else {
            return nil
        }
        return object.keys.sorted().map { key in
            TxHistoryItemParam(
                paramName: key,
                paramValue: parameterString(object[key] ?? .null)
            )
        }
    }

    private static func parameterString(_ value: PIJSONValue) -> String {
        switch value {
        case .null:
            return ""
        case let .bool(value):
            return String(value)
        case let .string(value), let .number(value):
            return value
        case .array, .object:
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            guard
                let data = try? encoder.encode(value),
                let string = String(data: data, encoding: .utf8)
            else {
                return ""
            }
            return string
        }
    }
}

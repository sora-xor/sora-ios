// SPDX-License-Identifier: Apache-2.0
import BigInt
import Foundation
import IrohaCrypto
import RobinHood
import SSFUtils
import XCTest
@testable import SoraPassport

final class StorageDecodingFlowTests: XCTestCase {
    private typealias Value = SoraPassport.StringScaleMapper<BigUInt>
    private static let coder: Result<RuntimeCoderFactory, Swift.Error> = Result {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let snapshot = try RuntimeSnapshotFactory.makeOwnTypesSnapshot(chainId: PIIndexerClient.soraMainnetGenesis,
            runtimeMetadataItem: SoraPassport.RuntimeMetadataItem(chain: PIIndexerClient.soraMainnetGenesis, version: 133, txVersion: 131, metadata: Data(contentsOf: root.appendingPathComponent("Fixtures/Modernization/sora2-metadata-spec133.scale")), resolver: nil),
            ownTypes: Data(contentsOf: root.appendingPathComponent("SoraPassport/Resources/runtime-sora.json")), dataHasher: .twox256)
        return RuntimeCoderFactory(catalog: snapshot.typeRegistryCatalog, specVersion: 133, txVersion: 131, metadata: snapshot.metadata)
    }
    private func bytes(_ value: UInt8) -> Data { Data([value] + Array(repeating: 0, count: 15)) }
    private func run<T>(_ op: BaseOperation<T>) throws -> T { op.start(); return try XCTUnwrap(op.result).get() }
    private func run<T>(_ wrapper: CompoundOperationWrapper<T>) async throws -> T {
        let done = expectation(description: "storage read completed")
        wrapper.targetOperation.completionBlock = { done.fulfill() }
        let queue = OperationQueue(); wrapper.allOperations.forEach { queue.addOperation($0) }
        await fulfillment(of: [done], timeout: 3)
        return try XCTUnwrap(wrapper.targetOperation.result).get()
    }
    func testScalarReadDecodesTheExactRawAmount() throws {
        let op = StorageDecodingOperation<Value>(path: .totalIssuance, data: bytes(17)); op.codingFactory = try Self.coder.get()
        XCTAssertEqual(try run(op).value, 17)
    }
    func testScalarReadRequiresMetadata() { XCTAssertThrowsError(try run(StorageDecodingOperation<Value>(path: .totalIssuance, data: bytes(1)))) }
    func testScalarReadRequiresBytes() throws {
        let op = StorageDecodingOperation<Value>(path: .totalIssuance); op.codingFactory = try Self.coder.get()
        XCTAssertThrowsError(try run(op))
    }
    func testScalarReadRejectsTruncatedStorage() throws {
        let op = StorageDecodingOperation<Value>(path: .totalIssuance, data: Data([1])); op.codingFactory = try Self.coder.get()
        XCTAssertThrowsError(try run(op))
    }
    func testScalarReadRejectsUnconsumedTrailingStorageBytes() throws {
        let op = StorageDecodingOperation<Value>(path: .totalIssuance, data: bytes(17) + Data([1])); op.codingFactory = try Self.coder.get()
        XCTAssertThrowsError(try run(op))
    }
    func testWrongValueShapeIsNotCoercedIntoAnAmount() throws {
        let op = StorageDecodingOperation<[String]>(path: .totalIssuance, data: bytes(17)); op.codingFactory = try Self.coder.get()
        XCTAssertThrowsError(try run(op))
    }
    func testFallbackUsesRuntimeDeclaredDefaultForAbsentStorage() throws {
        let op = StorageFallbackDecodingOperation<Value>(path: .totalIssuance); op.codingFactory = try Self.coder.get()
        XCTAssertEqual(try run(op)?.value, 0)
    }
    func testFallbackRetainsAnExplicitZeroStorageValue() throws {
        let op = StorageFallbackDecodingOperation<Value>(path: .totalIssuance, data: bytes(0)); op.codingFactory = try Self.coder.get()
        XCTAssertEqual(try run(op)?.value, 0)
    }
    func testFallbackOptionalStorageRemainsNil() throws {
        let op = StorageFallbackDecodingOperation<JSON>(path: .activeEra); op.codingFactory = try Self.coder.get()
        XCTAssertNil(try run(op))
    }
    func testFallbackDoesNotUseDefaultForCorruptStorage() throws {
        let op = StorageFallbackDecodingOperation<Value>(path: .totalIssuance, data: Data([1])); op.codingFactory = try Self.coder.get()
        XCTAssertThrowsError(try run(op))
    }
    func testFallbackRejectsTrailingStorageBytes() throws {
        let op = StorageFallbackDecodingOperation<Value>(path: .totalIssuance, data: bytes(1) + Data([0])); op.codingFactory = try Self.coder.get()
        XCTAssertThrowsError(try run(op))
    }
    func testFallbackRequiresRuntimeMetadata() { XCTAssertThrowsError(try run(StorageFallbackDecodingOperation<Value>(path: .totalIssuance))) }
    func testListReadPreservesValueOrder() throws {
        let op = StorageDecodingListOperation<Value>(path: .totalIssuance, dataList: [bytes(3), bytes(1), bytes(2)]); op.codingFactory = try Self.coder.get()
        XCTAssertEqual(try run(op).map(\.value), [3, 1, 2])
    }
    func testEmptyListIsAnAuthoritativeEmptyResult() throws {
        let op = StorageDecodingListOperation<Value>(path: .totalIssuance, dataList: []); op.codingFactory = try Self.coder.get()
        XCTAssertTrue(try run(op).isEmpty)
    }
    func testListReadRequiresInputList() throws {
        let op = StorageDecodingListOperation<Value>(path: .totalIssuance); op.codingFactory = try Self.coder.get()
        XCTAssertThrowsError(try run(op))
    }
    func testListFailsAtomicallyIfOneStorageEntryIsMalformed() throws {
        let op = StorageDecodingListOperation<Value>(path: .totalIssuance, dataList: [bytes(1), Data([2]), bytes(3)]); op.codingFactory = try Self.coder.get()
        XCTAssertThrowsError(try run(op))
    }
    func testListRejectsOneEntryWithTrailingStorageBytes() throws {
        let op = StorageDecodingListOperation<Value>(path: .totalIssuance, dataList: [bytes(1), bytes(2) + Data([0])]); op.codingFactory = try Self.coder.get()
        XCTAssertThrowsError(try run(op))
    }
    func testFallbackListPreservesMissingEntryPositions() throws {
        let op = StorageFallbackDecodingListOperation<Value>(path: .totalIssuance, dataList: [bytes(3), nil, bytes(2)]); op.codingFactory = try Self.coder.get()
        XCTAssertEqual(try run(op).map { $0?.value }, [3, 0, 2])
    }
    func testOptionalFallbackListPreservesNilEntries() throws {
        let op = StorageFallbackDecodingListOperation<JSON>(path: .activeEra, dataList: [nil, nil]); op.codingFactory = try Self.coder.get()
        XCTAssertEqual(try run(op).count, 2)
    }
    func testFallbackListDoesNotHideCorruptionWithDefaults() throws {
        let op = StorageFallbackDecodingListOperation<Value>(path: .totalIssuance, dataList: [nil, Data([1])]); op.codingFactory = try Self.coder.get()
        XCTAssertThrowsError(try run(op))
    }
    func testFallbackListRejectsTrailingStorageBytes() throws {
        let op = StorageFallbackDecodingListOperation<Value>(path: .totalIssuance, dataList: [bytes(1) + Data([0])]); op.codingFactory = try Self.coder.get()
        XCTAssertThrowsError(try run(op))
    }
    func testFallbackListRequiresInputList() throws {
        let op = StorageFallbackDecodingListOperation<Value>(path: .totalIssuance); op.codingFactory = try Self.coder.get()
        XCTAssertThrowsError(try run(op))
    }
    func testConstantReadUsesPinnedRuntimeSS58Prefix() throws {
        let op = PrimitiveConstantOperation<UInt16>(path: .chainPrefix); op.codingFactory = try Self.coder.get()
        XCTAssertEqual(try run(op), 69)
    }
    func testStructuredConstantReadReturnsExactValue() throws {
        let op = StorageConstantOperation<SoraPassport.StringScaleMapper<UInt16>>(path: .chainPrefix); op.codingFactory = try Self.coder.get()
        XCTAssertEqual(try run(op).value, 69)
    }
    func testUnknownConstantPathFails() throws {
        let op = PrimitiveConstantOperation<UInt32>(path: .init(moduleName: "Unknown", constantName: "Unknown")); op.codingFactory = try Self.coder.get()
        XCTAssertThrowsError(try run(op))
    }
    func testConstantReadRequiresMetadata() { XCTAssertThrowsError(try run(PrimitiveConstantOperation<UInt16>(path: .chainPrefix))) }
    func testStructuredConstantRequiresMetadata() { XCTAssertThrowsError(try run(StorageConstantOperation<JSON>(path: .chainPrefix))) }
    func testPrecomputedFailureIsNotOverwrittenByDecoding() throws {
        let op = StorageDecodingOperation<Value>(path: .totalIssuance, data: bytes(1)); op.codingFactory = try Self.coder.get(); op.result = .failure(LocalStorageFailure.offline)
        XCTAssertThrowsError(try run(op)) { XCTAssertTrue($0 is LocalStorageFailure) }
    }
    func testDoubleMapKeyEncoderSupportsModernNMapMetadata() throws {
        let account = Data(repeating: 7, count: 32), asset = AssetId(wrappedValue: WalletAssetId.val.rawValue)
        let op = DoubleMapKeyEncodingOperation<Data, AssetId>(path: .tokens, storageKeyFactory: StorageKeyFactory(), keyParams1: [account], keyParams2: [asset]); op.codingFactory = try Self.coder.get()
        let expected = try StorageKeyFactory().accountsKey(account: account, asset: Data(hexStringSSF: WalletAssetId.val.rawValue))
        XCTAssertEqual(try run(op), [expected])
    }
    func testDoubleMapKeyEncoderPreservesMultipleRowOrdering() throws {
        let a = Data(repeating: 7, count: 32), b = Data(repeating: 8, count: 32)
        let asset = AssetId(wrappedValue: WalletAssetId.val.rawValue)
        let op = DoubleMapKeyEncodingOperation<Data, AssetId>(path: .tokens, storageKeyFactory: StorageKeyFactory(), keyParams1: [b, a], keyParams2: [asset, asset]); op.codingFactory = try Self.coder.get()
        let results = try run(op)
        XCTAssertEqual(results, try [b, a].map { try StorageKeyFactory().accountsKey(account: $0, asset: Data(hexStringSSF: WalletAssetId.val.rawValue)) })
    }
    func testDoubleMapKeyEncoderRejectsMismatchedRowCounts() throws {
        let op = DoubleMapKeyEncodingOperation<Data, AssetId>(path: .tokens, storageKeyFactory: StorageKeyFactory(), keyParams1: [], keyParams2: [AssetId(wrappedValue: WalletAssetId.val.rawValue)]); op.codingFactory = try Self.coder.get()
        XCTAssertThrowsError(try run(op))
    }
    func testDoubleMapKeyEncoderCannotUseASingleKeyStorage() throws {
        let op = DoubleMapKeyEncodingOperation<Data, Data>(path: .account, storageKeyFactory: StorageKeyFactory(), keyParams1: [Data(repeating: 7, count: 32)], keyParams2: [Data(repeating: 8, count: 32)]); op.codingFactory = try Self.coder.get()
        XCTAssertThrowsError(try run(op))
    }

}
private enum LocalStorageFailure: Swift.Error { case offline }

extension StorageDecodingFlowTests {
    func testSSFHexDecodesEmptyMixedCaseAndSlicedStorageBytes() throws {
        XCTAssertEqual(try Data(hexStringSSF: ""), Data())
        XCTAssertEqual(try Data(hexStringSSF: "0x"), Data())
        XCTAssertEqual(try Data(hexStringSSF: "0x00aBFf"), Data([0, 0xab, 0xff]))

        let payload = Data([0xff] + Array(UInt8.min...UInt8.max)).dropFirst()
        let wrapped = "[" + payload.toHex() + "]"
        XCTAssertEqual(try Data(hexStringSSF: String(wrapped.dropFirst().dropLast())), payload)
        XCTAssertEqual(try Data(hexStringSSF: payload.toHex(includePrefix: true)), payload)
    }

    func testSSFHexPreservesIrohaUnicodeDigitDecoding() throws {
        for digits in ["١٢", "１2", "a١", "𝟜"] {
            let expected = try NSData(hexString: digits) as Data
            XCTAssertEqual(try Data(hexStringSSF: digits), expected)
            XCTAssertEqual(try Data(hexStringSSF: "0x" + digits), expected)
        }
    }

    func testSSFHexPreservesIrohaErrorsForOddLengthsAndInvalidCharacters() {
        for digits in ["f", "ggg", "0Xff", "gf", "fg", "aa 0", "00\0f", "é0", "💡", "١"] {
            var expected: NSError?
            XCTAssertThrowsError(try NSData(hexString: digits)) { expected = $0 as NSError }
            for input in [digits, "0x" + digits] {
                XCTAssertThrowsError(try Data(hexStringSSF: input)) { actual in
                    XCTAssertEqual(actual as NSError, expected, input)
                }
            }
        }
        XCTAssertThrowsError(try Data(hexStringSSF: "0x0xff"))
    }
}

extension StorageDecodingFlowTests {
    private func remoteFactory() -> StorageRequestFactory {
        StorageRequestFactory(remoteFactory: StorageKeyFactory(), operationManager: OperationManager())
    }
    func testRemoteDoubleMapBindsBothKeyPartsAndTheRequestedBlock() async throws {
        let engine = StorageQueryFixtureEngine(), first = Data(repeating: 7, count: 32), second = Data(repeating: 8, count: 32)
        engine.value = Data(repeating: 0, count: 48)
        let asset = AssetId(wrappedValue: WalletAssetId.val.rawValue), block = Data(repeating: 9, count: 32)
        let wrapper: CompoundOperationWrapper<[StorageResponse<JSON>]> = remoteFactory().queryItems(engine: engine,
            keyParams1: { [first, second] }, keyParams2: { [asset, asset] }, factory: { try Self.coder.get() }, storagePath: .tokens, at: block)
        let rows = try await run(wrapper)
        let expected = try [first, second].map { try StorageKeyFactory().accountsKey(account: $0, asset: Data(hexStringSSF: WalletAssetId.val.rawValue)) }
        XCTAssertEqual(rows.map(\.key), expected)
        XCTAssertTrue(rows.allSatisfy { $0.data == engine.value && $0.value != nil })
        XCTAssertEqual(engine.blocks, [block.toHex(includePrefix: true)])
        XCTAssertEqual(engine.pages, [expected.map { $0.toHex(includePrefix: true) }])
    }
    func testRemoteDoubleMapConvenienceUsesLatestBlockWithoutInventingABlockHash() async throws {
        let engine = StorageQueryFixtureEngine(); engine.value = Data(repeating: 0, count: 48)
        let wrapper: CompoundOperationWrapper<[StorageResponse<JSON>]> = remoteFactory().queryItems(engine: engine,
            keyParams1: { [Data(repeating: 7, count: 32)] }, keyParams2: { [AssetId(wrappedValue: WalletAssetId.val.rawValue)] },
            factory: { try Self.coder.get() }, storagePath: .tokens)
        let rows = try await run(wrapper)
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(engine.blocks, [nil])
    }
    func testRemoteDoubleMapRejectsFirstKeyFailureBeforeRPC() async {
        let engine = StorageQueryFixtureEngine()
        let wrapper: CompoundOperationWrapper<[StorageResponse<JSON>]> = remoteFactory().queryItems(engine: engine,
            keyParams1: { () throws -> [Data] in throw LocalStorageFailure.offline }, keyParams2: { [AssetId(wrappedValue: WalletAssetId.val.rawValue)] },
            factory: { try Self.coder.get() }, storagePath: .tokens)
        do { _ = try await run(wrapper); XCTFail("Missing key must fail") } catch { XCTAssertTrue(error is LocalStorageFailure) }
        XCTAssertTrue(engine.pages.isEmpty)
    }
    func testRemoteDoubleMapRejectsSecondKeyFailureBeforeRPC() async {
        let engine = StorageQueryFixtureEngine()
        let wrapper: CompoundOperationWrapper<[StorageResponse<JSON>]> = remoteFactory().queryItems(engine: engine,
            keyParams1: { [Data(repeating: 7, count: 32)] }, keyParams2: { () throws -> [AssetId] in throw LocalStorageFailure.offline },
            factory: { try Self.coder.get() }, storagePath: .tokens)
        do { _ = try await run(wrapper); XCTFail("Missing key must fail") } catch { XCTAssertTrue(error is LocalStorageFailure) }
        XCTAssertTrue(engine.pages.isEmpty)
    }
    func testRemoteDoubleMapRejectsRuntimeFailureBeforeRPC() async {
        let engine = StorageQueryFixtureEngine()
        let wrapper: CompoundOperationWrapper<[StorageResponse<JSON>]> = remoteFactory().queryItems(engine: engine,
            keyParams1: { [Data(repeating: 7, count: 32)] }, keyParams2: { [AssetId(wrappedValue: WalletAssetId.val.rawValue)] },
            factory: { throw LocalStorageFailure.offline }, storagePath: .tokens)
        do { _ = try await run(wrapper); XCTFail("Missing runtime must fail") } catch { XCTAssertTrue(error is LocalStorageFailure) }
        XCTAssertTrue(engine.pages.isEmpty)
    }
    func testRemoteDoubleMapRejectsMismatchedParameterCountsBeforeRPC() async {
        let engine = StorageQueryFixtureEngine()
        let wrapper: CompoundOperationWrapper<[StorageResponse<JSON>]> = remoteFactory().queryItems(engine: engine,
            keyParams1: { [Data(repeating: 7, count: 32)] }, keyParams2: { [] as [AssetId] },
            factory: { try Self.coder.get() }, storagePath: .tokens)
        do { _ = try await run(wrapper); XCTFail("Mismatched keys must fail") } catch {}
        XCTAssertTrue(engine.pages.isEmpty)
    }
    func testRemoteStoragePaginatesWithoutLosingRequestedOrder() async throws {
        let engine = StorageQueryFixtureEngine(); engine.value = bytes(17)
        let keys = (0..<1_001).map { Data([UInt8($0 & 255), UInt8($0 >> 8)]) }
        let wrapper: CompoundOperationWrapper<[StorageResponse<Value>]> = remoteFactory().queryItems(engine: engine,
            keys: { keys }, factory: { try Self.coder.get() }, storagePath: .totalIssuance)
        let rows = try await run(wrapper)
        XCTAssertEqual(engine.pages.map(\.count), [1_000, 1]); XCTAssertEqual(rows.map(\.key), keys)
        XCTAssertEqual(rows.compactMap(\.value).map(\.value), Array(repeating: BigUInt(17), count: 1_001))
    }
    func testRemoteReadSnapshotsKeysOnceAndRestoresRepeatedPositionsAndNulls() async throws {
        let engine = StorageQueryFixtureEngine()
        let first = Data([0xab]), second = Data([0xcd]), third = Data([0xef])
        let requested = [first, second, third, first, second]
        let a = bytes(3), b = bytes(7)
        engine.changes = { _ in
            [["EF", b.toHex()], ["0xCD", NSNull()], ["0xab", a.toHex(includePrefix: true)]]
        }
        var reads = 0
        let wrapper: CompoundOperationWrapper<[StorageResponse<Value>]> = remoteFactory().queryItems(
            engine: engine, keys: {
                reads += 1
                return requested
            }, factory: { try Self.coder.get() }, storagePath: .totalIssuance, at: Data(repeating: 9, count: 32)
        )

        let rows = try await run(wrapper)
        XCTAssertEqual(reads, 1)
        XCTAssertEqual(engine.pages, [["0xab", "0xcd", "0xef"]])
        XCTAssertEqual(rows.map(\.key), requested)
        XCTAssertEqual(rows.map(\.data), [a, nil, b, a, nil])
        XCTAssertEqual(rows.map { $0.value?.value }, [3, 0, 7, 3, 0])
    }
    func testRemoteReadRejectsAmbiguousOrCorruptChangesBeforeRuntimeDecoding() async throws {
        let valid = bytes(3).toHex(includePrefix: true)
        let malformed: [[[Any]]] = [
            [],
            [["0xaa", valid]],
            [["0xaa", valid], ["0xbb", valid], ["0xaa", NSNull()]],
            [["0xaa", valid], ["AA", NSNull()]],
            [["0xaa", valid], ["0xcc", valid]],
            [["0xaa", valid], ["0xbb"]],
            [["0xaa", valid], ["0xbb", "0xgg"]],
            [["0xaa", valid], ["0xbb", "0x001"]],
            [["0xaa", valid], [NSNull(), valid]],
        ]
        for changes in malformed {
            let engine = StorageQueryFixtureEngine()
            engine.changes = { _ in changes }
            let wrapper: CompoundOperationWrapper<[StorageResponse<Value>]> = remoteFactory().queryItems(
                engine: engine, keys: { [Data([0xaa]), Data([0xbb])] },
                factory: { XCTFail("Invalid changes reached the decoder"); return try Self.coder.get() },
                storagePath: .totalIssuance
            )
            do { _ = try await run(wrapper); XCTFail("Invalid storage read succeeded") }
            catch StorageReadError.invalidResponse {}
            XCTAssertEqual(engine.pages.count, 1)
        }
    }
    func testRemoteReadRequiresOneChangeSetWithAValidBlock() async throws {
        let changes = [["0xaa", bytes(1).toHex()]]
        let block = "0x" + String(repeating: "09", count: 32)
        let invalid: [[[String: Any]]] = [
            [],
            [["changes": changes]],
            [["block": "0x09", "changes": changes]],
            [["block": block]],
            [["block": block, "changes": changes], ["block": block, "changes": []]],
        ]
        for response in invalid {
            let engine = StorageQueryFixtureEngine()
            engine.response = response
            let wrapper: CompoundOperationWrapper<[StorageResponse<Value>]> = remoteFactory().queryItems(
                engine: engine, keys: { [Data([0xaa])] }, factory: { try Self.coder.get() },
                storagePath: .totalIssuance
            )
            do { _ = try await run(wrapper); XCTFail("Invalid change set succeeded") }
            catch StorageReadError.invalidResponse {}
            XCTAssertEqual(engine.pages.count, 1)
        }
    }
    func testRemoteReadRejectsKeysSwappedBetweenPages() async throws {
        let engine = StorageQueryFixtureEngine()
        let keys = (0..<1_001).map { Data([UInt8($0 & 255), UInt8($0 >> 8)]) }
        let first = keys[0].toHex(includePrefix: true)
        let last = keys[1_000].toHex(includePrefix: true)
        engine.changes = { page in
            page.map { key in [key == first ? last : (key == last ? first : key), NSNull()] }
        }
        let wrapper: CompoundOperationWrapper<[StorageResponse<Value>]> = remoteFactory().queryItems(
            engine: engine, keys: { keys }, factory: { try Self.coder.get() }, storagePath: .totalIssuance
        )
        do { _ = try await run(wrapper); XCTFail("Accepted a response from the wrong page") }
        catch StorageReadError.invalidResponse {}
        XCTAssertEqual(engine.pages.map(\.count), [1_000, 1])
    }
    func testRemoteReadRejectsAnAnswerFromADifferentBlock() async throws {
        let engine = StorageQueryFixtureEngine()
        engine.value = bytes(7)
        let block = Data(repeating: 8, count: 32)
        let wrapper: CompoundOperationWrapper<[StorageResponse<Value>]> = remoteFactory().queryItems(
            engine: engine, keys: { [Data([1])] }, factory: { try Self.coder.get() },
            storagePath: .totalIssuance, at: block
        )
        do { _ = try await run(wrapper); XCTFail("Accepted storage from another block") }
        catch StorageReadError.invalidResponse {}
        XCTAssertEqual(engine.blocks, [block.toHex(includePrefix: true)])
    }
    func testRemoteReadWithNoKeysSkipsRPC() async throws {
        let engine = StorageQueryFixtureEngine()
        let wrapper: CompoundOperationWrapper<[StorageResponse<Value>]> = remoteFactory().queryItems(
            engine: engine, keys: { [] }, factory: { try Self.coder.get() }, storagePath: .totalIssuance
        )
        let rows = try await run(wrapper)
        XCTAssertTrue(rows.isEmpty)
        XCTAssertTrue(engine.pages.isEmpty)
    }
    func testRemoteStorageFailureCannotBecomeAnEmptySuccessfulRead() async {
        let engine = StorageQueryFixtureEngine(); engine.failure = LocalStorageFailure.offline
        let wrapper: CompoundOperationWrapper<[StorageResponse<Value>]> = remoteFactory().queryItems(engine: engine,
            keys: { [Data([1])] }, factory: { try Self.coder.get() }, storagePath: .totalIssuance)
        do { _ = try await run(wrapper); XCTFail("RPC failure must propagate") } catch { XCTAssertTrue(error is LocalStorageFailure) }
        XCTAssertEqual(engine.pages.count, 1)
    }
}
private final class StorageQueryFixtureEngine: JSONRPCEngine {
    var url: URL? = URL(string: "wss://storage-query.fixture.invalid")
    var pendingEngineRequests: [JSONRPCRequest] { [] }
    var value = Data(), failure: Error?
    var changes: (([String]) -> [[Any]])?
    var response: [[String: Any]]?
    private(set) var pages = [[String]](), blocks = [String?]()
    func callMethod<P: Codable, T: Decodable>(_ method: String, params: P?, options: JSONRPCOptions, completion closure: ((Result<T, Error>) -> Void)?) throws -> UInt16 {
        XCTAssertEqual(method, SoraPassport.RPCMethod.queryStorageAt)
        let encoded = try JSONEncoder().encode(params)
        let request = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [Any])
        let keys = try XCTUnwrap(request.first as? [String])
        pages.append(keys); blocks.append(request.count > 1 ? request[1] as? String : nil)
        let result = Result<T, Error> {
            if let failure { throw failure }
            let changes = self.changes?(keys) ?? keys.reversed().map { [$0, value.toHex(includePrefix: true)] }
            let response = self.response ?? [["block": "0x" + String(repeating: "09", count: 32), "changes": changes]]
            return try JSONDecoder.scaleCompatible(snakeCase: false).decode(T.self, from: JSONSerialization.data(withJSONObject: response))
        }
        closure?(result)
        return UInt16(pages.count)
    }
    func subscribe<P: Codable, T: Decodable>(_ method: String, params: P?, updateClosure: @escaping (T) -> Void, failureClosure: @escaping (Error, Bool) -> Void) throws -> UInt16 { XCTFail("Storage queries must not subscribe"); throw LocalStorageFailure.offline }
    func cancelForIdentifier(_ identifier: UInt16) {}
    func generateRequestId() -> UInt16 { 1 }
    func addSubscription(_ subscription: JSONRPCSubscribing) { XCTFail("Storage queries must not subscribe") }
    func connectIfNeeded() {}; func disconnectIfNeeded() {}; func unsubsribe(_ identifier: UInt16) throws {}
}

final class StorageBatchLifecycleTests: XCTestCase {
    private final class Manager: OperationManagerProtocol {
        var enqueue: ([Operation]) -> Void = { _ in XCTFail("Unexpected work") }

        func enqueue(operations: [Operation], in mode: OperationMode) {
            enqueue(operations)
        }
    }

    func testEmptyBatchReturnsImmediatelyWithoutEnqueuingAnOperation() {
        let batch = OperationCombiningService<Int>(operationManager: Manager()) { [] }
        var rows: [Int]?
        batch.start { rows = try? $0.get() }
        XCTAssertEqual(rows, [])
        XCTAssertEqual(batch.state, .finished)
    }

    func testOneChildNeedsNoJoinAndCannotBeSubmittedTwice() {
        let manager = Manager()
        var submitted = [Operation]()
        manager.enqueue = { submitted += $0 }
        let target = ClosureOperation { 17 }
        let batch = OperationCombiningService(operationManager: manager) {
            [CompoundOperationWrapper(targetOperation: target)]
        }
        let done = expectation(description: "single result")
        batch.start { result in
            XCTAssertEqual(try? result.get(), [17])
            done.fulfill()
        }
        XCTAssertEqual(batch.state, .running)
        batch.start { result in
            guard case .failure(OperationCombiningServiceError.alreadyRunningOrFinished) = result else {
                return XCTFail("A second start must fail")
            }
        }
        XCTAssertEqual(submitted.count, 1)
        XCTAssertTrue(submitted.first === target)
        target.start()
        wait(for: [done], timeout: 3)
        XCTAssertEqual(batch.state, .finished)
    }

    func testExistingCompletionAndInputOrderSurviveTheJoin() {
        let first = ClosureOperation { 1 }
        let second = ClosureOperation { 2 }
        first.addDependency(second)
        let original = expectation(description: "original completion")
        first.completionBlock = { original.fulfill() }
        let batch = OperationCombiningService(operationManager: OperationManager()) {
            [CompoundOperationWrapper(targetOperation: first), CompoundOperationWrapper(targetOperation: second)]
        }
        let done = expectation(description: "both values")
        batch.start { result in
            XCTAssertEqual(try? result.get(), [1, 2])
            done.fulfill()
        }
        wait(for: [original, done], timeout: 3)
    }

    func testSetupFailureIsTerminalAndPreservesTheError() {
        let batch = OperationCombiningService<Int>(operationManager: Manager()) {
            throw LocalStorageFailure.offline
        }
        batch.start { result in
            guard case .failure(LocalStorageFailure.offline) = result else { return XCTFail("Lost setup error") }
        }
        XCTAssertEqual(batch.state, .finished)
        batch.start { result in
            guard case .failure(OperationCombiningServiceError.alreadyRunningOrFinished) = result else {
                return XCTFail("Retried a finished batch")
            }
        }
    }

    func testCancellationDuringSetupDiscardsTheUnsubmittedBatch() {
        let child = ClosureOperation { 3 }
        weak var assembling: OperationCombiningService<Int>?
        let batch = OperationCombiningService(operationManager: Manager()) {
            assembling?.cancel()
            return [CompoundOperationWrapper(targetOperation: child)]
        }
        assembling = batch
        var calls = 0
        batch.start { result in
            calls += 1
            guard case .failure(is CancellationError) = result else { return XCTFail("Lost cancellation") }
            assembling?.cancel()
        }
        XCTAssertEqual(calls, 1)
        XCTAssertTrue(child.isCancelled)
        XCTAssertEqual(batch.state, .finished)
    }

    func testAsyncParentReturnsBeforeChildrenFinishAndCancelsTheWholeGraph() {
        let manager = Manager()
        let queue = OperationQueue()
        queue.isSuspended = true
        defer { queue.isSuspended = false }
        let submitted = expectation(description: "children queued")
        manager.enqueue = { operations in
            queue.addOperations(operations, waitUntilFinished: false)
            submitted.fulfill()
        }
        let dependency = BlockOperation { XCTFail("Cancelled dependency ran") }
        let target = ClosureOperation { XCTFail("Cancelled target ran"); return 1 }
        target.addDependency(dependency)
        let batch = OperationCombiningService(operationManager: manager) {
            [CompoundOperationWrapper(targetOperation: target, dependencies: [dependency])]
        }
        let parent = batch.longrunOperation()
        guard parent.isAsynchronous else { return XCTFail("A batch must not block the calling thread") }
        let finished = expectation(description: "parent cancelled")
        parent.completionBlock = { finished.fulfill() }
        let returned = expectation(description: "start returned")
        DispatchQueue.global().async {
            parent.start()
            returned.fulfill()
        }
        wait(for: [submitted, returned], timeout: 3)
        XCTAssertTrue(parent.isExecuting)
        parent.cancel()
        wait(for: [finished], timeout: 3)
        XCTAssertTrue(target.isCancelled)
        XCTAssertTrue(dependency.isCancelled)
        XCTAssertEqual(batch.state, .finished)
        queue.isSuspended = false
        queue.waitUntilAllOperationsAreFinished()
        XCTAssertNil(parent.result)
    }
}

extension StorageDecodingFlowTests {
    private func primitiveItem(_ id: BigUInt, _ primitive: TypeMetadata.Def.Primitive) throws -> SchemaItem {
        let encoder = ScaleEncoder()
        try id.encode(scaleEncoder: encoder)
        try [String]().encode(scaleEncoder: encoder) // empty path
        try [TypeMetadata.Param]().encode(scaleEncoder: encoder)
        try TypeMetadata.Def.primitive(primitive).encode(scaleEncoder: encoder)
        try [String]().encode(scaleEncoder: encoder) // empty docs
        return try SchemaItem(scaleDecoder: ScaleDecoder(data: encoder.encode()))
    }

    func testSchemaLookupPreservesDenseAndDuplicateIDsAcrossCodable() throws {
        let huge = BigUInt(1) << 128
        let dense = try Schema(types: [primitiveItem(0, .u8), primitiveItem(1, .u32)])
        // A naive index lookup would return the second occurrence at offset 1.
        let sparse = try Schema(types: [primitiveItem(1, .u32), primitiveItem(1, .u8), primitiveItem(huge, .bool)])
        for schema in [dense, sparse] {
            let original = try Schema.Resolver(schema: schema)
            let encoded = try JSONEncoder().encode(original)
            let decoded = try JSONDecoder().decode(Schema.Resolver.self, from: encoded)
            XCTAssertEqual(original, decoded)
            for resolver in [original, decoded] {
                XCTAssertEqual(try resolver.typeName(for: 1), "u32")
                if schema.types.count == 2 {
                    XCTAssertEqual(try resolver.typeName(for: 0), "u8")
                    XCTAssertThrowsError(try resolver.typeMetadata(for: huge)) {
                        XCTAssertEqual($0 as? Schema.Resolver.Error, .keyNotFound)
                    }
                } else {
                    XCTAssertEqual(try resolver.typeName(for: huge), "bool")
                    XCTAssertThrowsError(try resolver.typeMetadata(for: 0)) {
                        XCTAssertEqual($0 as? Schema.Resolver.Error, .keyNotFound)
                    }
                }
            }
        }
    }

    func testSchemaLookupPreservesMissingAndNilErrors() throws {
        let empty = try Schema.Resolver(schema: Schema(types: []))
        XCTAssertThrowsError(try empty.typeMetadata(for: 0)) {
            XCTAssertEqual($0 as? Schema.Resolver.Error, .keyNotFound)
        }
        XCTAssertThrowsError(try empty.typeMetadata(for: nil)) {
            XCTAssertEqual($0 as? Schema.Resolver.Error, .wrongData)
        }
        let missing = try Schema.Resolver(schema: nil)
        XCTAssertThrowsError(try missing.typeMetadata(for: nil)) {
            XCTAssertEqual($0 as? Schema.Resolver.Error, .schemaNotProvided)
        }
    }
}

extension StorageDecodingFlowTests {
    func testCompactIntegerWidthsAndCursor() throws {
        let vectors: [([UInt8], BigUInt)] = [
            ([0], 0), ([0xfc], 63), ([0x01, 0x01], 64), ([0xfd, 0xff], 16_383),
            ([0x02, 0x00, 0x01, 0x00], 16_384), ([0xfe, 0xff, 0xff, 0xff], (BigUInt(1) << 30) - 1),
            ([0x03, 0, 0, 0, 0x40], BigUInt(1) << 30),
            ([0xff] + [UInt8](repeating: 0xff, count: 67), (BigUInt(1) << 536) - 1),
            // The original decoder also accepts zero in wider modes.
            ([1, 0], 0), ([2, 0, 0, 0], 0), ([3, 0, 0, 0, 0], 0)
        ]
        let decoder = try ScaleDecoder(data: Data(vectors.flatMap { $0.0 }))
        for (wire, value) in vectors {
            let previous = decoder.remained
            XCTAssertEqual(try BigUInt(scaleDecoder: decoder), value)
            XCTAssertEqual(decoder.remained, previous - wire.count)
        }
        XCTAssertEqual(decoder.remained, 0)
    }

    func testTruncatedCompactIntegersPreserveCursor() throws {
        let vectors: [[UInt8]] = [
            [0], [1, 1], [2, 0, 1, 0], [3, 0, 0, 0, 0x40],
            [0xff] + [UInt8](repeating: 0xff, count: 67)
        ]
        for wire in vectors {
            for length in wire.indices {
                let decoder = try ScaleDecoder(data: Data(wire.prefix(length)))
                XCTAssertThrowsError(try BigUInt(scaleDecoder: decoder)) {
                    XCTAssertEqual($0 as? ScaleDecoderError, .outOfBounds)
                }
                let consumed = length > 0 && wire[0] & 3 == 3 ? 1 : 0
                XCTAssertEqual(decoder.remained, length - consumed)
            }
        }
    }
}

// SPDX-License-Identifier: Apache-2.0
import BigInt
import Foundation
import IrohaCrypto
import RobinHood
import SSFUtils
import XCTest
@testable import SoraPassport

@MainActor
final class PortfolioBalanceReadFlowTests: XCTestCase {
    private var fixtures = [PortfolioReadFixture]()
    override func tearDown(){ fixtures.forEach{$0.queue.cancelAllOperations()}; fixtures = []; super.tearDown() }
    private func make() throws -> PortfolioReadFixture { let f = try PortfolioReadFixture(); fixtures.append(f); return f }
    private func equal<T:Equatable>(_ a:T,_ b:T,file:StaticString = #filePath,line:UInt = #line){ XCTAssertEqual(a,b,file:file,line:line) }
    private func rejected(_ run:() async throws -> Void,file:StaticString = #filePath,line:UInt = #line) async { do{ try await run(); XCTFail("Unverified balance was accepted",file:file,line:line) }catch{} }
    func testTokenBalanceDecodesFreeReservedAndFrozenInWireOrder() async throws { let f = try make(); let values = try await f.read(); equal(values[f.val],PortfolioRawBalance(free:1,reserved:0.3,frozen:0.2)); equal(values[f.val]?.total,1.3); equal(values[f.val]?.transferable,0.8) }
    func testNativeBalanceUsesRuntimeMetadataAndTheLockedFreePart() async throws { let f = try make(); let values = try await f.read([(f.xor,2)]); equal(values[f.xor],PortfolioRawBalance(free:1,reserved:0.3,frozen:0.2)); equal(f.runtime.calls,1) }
    func testMixedNativeAndTokenReadRetainsBothAssetsInOneRequest() async throws { let f = try make(); let values = try await f.read([(f.xor,2),(f.val,2)]); equal(Set(values.keys),Set([f.xor,f.val])); equal(values[f.xor],PortfolioRawBalance(free:1,reserved:0.3,frozen:0.2)); equal(values[f.val],PortfolioRawBalance(free:1,reserved:0.3,frozen:0.2)); equal(f.engine.queries.count,1); equal(Set(f.engine.queries[0]),Set([try StorageKeyFactory().accountInfoKeyForId(f.keyData).toHex(includePrefix:true),try f.key(f.val)])) }
    func testNativeIdentifierWithoutPrefixStillQueriesSystemAccount() async throws {
        let f = try make()
        let id = String(f.xor.dropFirst(2))
        let values = try await f.read([(id, 2)])
        XCTAssertEqual(values[id]?.free, 1)
        XCTAssertEqual(f.engine.queries, [[try StorageKeyFactory().accountInfoKeyForId(f.keyData).toHex(includePrefix: true)]])
    }

    func testAliasesAndNonASCIIIdentifiersAreRejectedBeforeQuerying() async throws {
        let f = try make()
        for id in [f.xor, f.val] {
            await rejected { _ = try await f.read([(id, 2), (String(id.dropFirst(2)), 2)]) }
        }
        await rejected { _ = try await f.read([(String(f.val.dropLast()) + "０", 2)]) }
        XCTAssertTrue(f.engine.queries.isEmpty)
    }

    func testMultipleTokensAreQueriedAsOneExactKeyBatch() async throws { let f = try make(); let values = try await f.read([(f.val,2),(f.pswap,2)]); equal(values.count,2); equal(f.engine.queries.count,1); equal(Set(f.engine.queries[0]),Set([try f.key(f.val),try f.key(f.pswap)])) }
    func testTokenResponseOrderDoesNotChangeAssetIdentity() async throws { let f = try make(); f.engine.reverse = true; f.engine.values[try f.key(f.pswap)] = PortfolioReadFixture.token(free: 200, reserved: 40, frozen: 30); let values = try await f.read([(f.val,2),(f.pswap,2)]); equal(values[f.val]?.free,1); equal(values[f.pswap]?.free,2) }
    func testExplicitNullTokenStorageIsAnAuthoritativeZero() async throws { let f = try make(); f.engine.nullValues = true; equal(try await f.read()[f.val],.zero) }
    func testExplicitNullNativeStorageIsAnAuthoritativeZero() async throws { let f = try make(); f.engine.nullValues = true; equal(try await f.read([(f.xor,2)])[f.xor],.zero) }
    func testEmptyAssetSelectionNeedsNoStorageRequest() async throws { let f = try make(); equal(try await f.read([]),[:]); equal(f.engine.queries.count,0) }
    func testUnavailableConnectionCannotProduceZeroBalances() async throws { let f = try make(); let r = PortfolioSora2BalanceReader(engine:{nil},runtime:{f.runtime},queue:f.queue); await rejected{ _ = try await r.balances(address:f.address,assets:[(f.val,2)]) } }
    func testMissingRuntimeCannotProduceZeroBalances() async throws { let f = try make(); let r = PortfolioSora2BalanceReader(engine:{f.engine},runtime:{nil},queue:f.queue); await rejected{ _ = try await r.balances(address:f.address,assets:[(f.val,2)]) }; equal(f.engine.queries.count,0) }
    func testMalformedWalletAddressCannotReadStorage() async throws { let f = try make(); await rejected{ _ = try await f.subject.balances(address:"not-an-address",assets:[(f.val,2)]) }; equal(f.engine.queries.count,0) }
    func testMalformedTokenIdentifierFailsInsteadOfOmittingTheAsset() async throws { let f = try make(); await rejected{ _ = try await f.read([("invalid",2)]) }; equal(f.engine.queries.count,0) }
    func testOneMalformedTokenPreventsAPartialSuccessfulPortfolio() async throws { let f = try make(); await rejected{ _ = try await f.read([(f.val,2),("invalid",2)]) } }
    func testNegativeTokenPrecisionIsRejectedBeforeStorage() async throws { let f = try make(); await rejected{ _ = try await f.read([(f.val,-1)]) }; equal(f.engine.queries.count,0) }
    func testDuplicateTokenWithDifferentPrecisionIsRejected() async throws { let f = try make(); await rejected{ _ = try await f.read([(f.val,2),(f.val,3)]) } }
    func testStorageTransportFailureIsNotConvertedToZero() async throws { let f = try make(); f.engine.failure = PortfolioReadError.offline; await rejected{ _ = try await f.read() } }
    func testCancelledStorageReadIsNotConvertedToZero() async throws { let f = try make(); f.engine.failure = CancellationError(); do { _ = try await f.read(); XCTFail("Cancelled read succeeded") } catch { XCTAssertTrue(error is CancellationError) } }
    func testMissingResponseKeyIsUnavailableInsteadOfZero() async throws { let f = try make(); f.engine.omitLast = true; await rejected{ _ = try await f.read() } }
    func testMissingOneOfTwoResponseKeysDoesNotReturnPartialBalances() async throws { let f = try make(); f.engine.omitLast = true; await rejected{ _ = try await f.read([(f.val,2),(f.pswap,2)]) } }
    func testDuplicateResponseKeyCannotOverwriteAnEarlierBalance() async throws { let f = try make(); f.engine.duplicate = true; await rejected{ _ = try await f.read() } }
    func testUnexpectedResponseKeyIsRejected() async throws { let f = try make(); f.engine.extra = true; await rejected{ _ = try await f.read() } }
    func testMalformedHexStorageIsUnavailableInsteadOfZero() async throws { let f = try make(); f.engine.values[try f.key(f.val)] = "0xgg"; await rejected{ _ = try await f.read() } }
    func testTruncatedTokenStorageCannotReturnABalance() async throws { let f = try make(); f.engine.values[try f.key(f.val)] = "0x01"; await rejected{ _ = try await f.read() } }
    func testTrailingTokenStorageBytesAreRejected() async throws { let f = try make(); f.engine.values[try f.key(f.val)] = PortfolioReadFixture.token(free: 100, reserved: 30, frozen: 20)+"00"; await rejected{ _ = try await f.read() } }
    func testOneCorruptTokenMakesTheWholeReadUnavailable() async throws { let f = try make(); f.engine.values[try f.key(f.pswap)] = "0x01"; await rejected{ _ = try await f.read([(f.val,2),(f.pswap,2)]) } }
    func testPrecisionConversionCannotSilentlyUnderflowToZero() async throws { let f = try make(); await rejected{ _ = try await f.read([(f.val,255)]) } }
    func testExactHighPrecisionTokenBalanceRetainsEveryDigit() async throws { let f = try make(); f.engine.values[try f.key(f.val)] = PortfolioReadFixture.token(free: 123456789, reserved: 3, frozen: 2); let r = try await f.read([(f.val,23)]); equal(r[f.val]?.free,Decimal(string:"0.00000000000000123456789")) }
    func testFrozenAboveFreeClampsTransferableWithoutReducingTotal() async throws { let f = try make(); f.engine.values[try f.key(f.val)] = PortfolioReadFixture.token(free: 100, reserved: 30, frozen: 200); let b = try await f.read()[f.val]; equal(b?.transferable,0); equal(b?.total,1.3) }
    func testNativeMetadataFailureIsPropagated() async throws { let f = try make(); f.runtime.failure = PortfolioReadError.offline; await rejected{ _ = try await f.read([(f.xor,2)]) }; await rejected{ _ = try await f.read([(f.xor,2),(f.val,2)]) } }
    func testMissingNativeResponseDoesNotPretendTheAccountIsEmpty() async throws { let f = try make(); f.engine.omitLast = true; await rejected{ _ = try await f.read([(f.xor,2)]) } }
    func testMalformedNativeStorageIsUnavailableInsteadOfZero() async throws { let f = try make(); f.engine.nativeBytes = "0xgg"; await rejected{ _ = try await f.read([(f.xor,2)]) } }
    func testTrailingNativeStorageBytesAreRejected() async throws { let f = try make(); f.engine.nativeBytes += "00"; await rejected{ _ = try await f.read([(f.xor,2)]) } }
    func testDuplicateNativeResponseIsRejected() async throws { let f = try make(); f.engine.duplicate = true; await rejected{ _ = try await f.read([(f.xor,2)]) } }
    func testForeignNativeResponseIsRejected() async throws { let f = try make(); f.engine.extra = true; await rejected{ _ = try await f.read([(f.xor,2)]) } }
    func testNegativeNativePrecisionIsRejectedBeforeStorage() async throws { let f = try make(); await rejected{ _ = try await f.read([(f.xor,-1)]) }; equal(f.engine.queries.count,0) }
    func testNativePrecisionUnderflowIsUnavailableWithoutCrashing() async throws { let f = try make(); await rejected{ _ = try await f.read([(f.xor,255)]) } }
    func testShortTokenIdentifierIsRejectedBeforeStorage() async throws { let f = try make(); await rejected{ _ = try await f.read([("0x01",2)]) }; equal(f.engine.queries.count,0) }
    func testRepeatedTokenIdentifierCannotProduceAmbiguousResponses() async throws { let f = try make(); await rejected{ _ = try await f.read([(f.val,2),(f.val,2)]) }; equal(f.engine.queries.count,0) }
    func testEmptyStorageUpdateListIsUnavailable() async throws { let f = try make(); f.engine.emptyUpdates = true; await rejected{ _ = try await f.read() } }
    func testStorageUpdateWithoutChangesIsUnavailable() async throws { let f = try make(); f.engine.missingChanges = true; await rejected{ _ = try await f.read() } }
    func testMalformedResponseKeyIsRejected() async throws { let f = try make(); f.engine.malformedKey = true; await rejected{ _ = try await f.read() } }
    func testMaximumU128RetainsItsExactIntegerValue() async throws { let f = try make(); f.engine.values[try f.key(f.val)] = "0x"+String(repeating:"ff",count:16)+String(repeating:"00",count:32); let value = try await f.read([(f.val,0)])[f.val]; equal(value?.free.stringWithPointSeparator,"340282366920938463463374607431768211455") }
    func testZeroBalanceIsExactEvenAtLargeSupportedScale() async throws { let f = try make(); f.engine.values[try f.key(f.val)] = PortfolioReadFixture.token(free: 0, reserved: 0, frozen: 0); equal(try await f.read([(f.val,255)])[f.val],.zero) }
    func testNativeStorageAndRuntimeTypesAreFetchedSideBySide() async throws { let f = try make(); let reply = DispatchSemaphore(value:0), coder = DispatchSemaphore(value:0); f.engine.replyGate = reply; f.runtime.gate = coder; defer { reply.signal(); coder.signal() }; let read = Task { try await f.read([(f.xor,2),(f.val,2)]) }; var both = false; for _ in 0..<400 { if f.engine.queries.count == 1 && f.runtime.started { both = true; break }; try await Task.sleep(nanoseconds:5_000_000) }; XCTAssertTrue(both,"The storage request and the runtime types must both be under way before either answers"); reply.signal(); coder.signal(); let values = try await read.value; equal(values[f.xor],PortfolioRawBalance(free:1,reserved:0.3,frozen:0.2)) }
    func testAnAbsentNativeAccountNeedsNoRuntimeTypes() async throws { let f = try make(); f.engine.nullValues = true; let coder = DispatchSemaphore(value:0); f.runtime.gate = coder; defer { coder.signal() }; let done = PortfolioReadDone(); let read = Task { defer { done.value = true }; return try await f.read([(f.xor,2),(f.val,2)]) }; for _ in 0..<400 where !done.value { try await Task.sleep(nanoseconds:5_000_000) }; XCTAssertTrue(done.value,"An absent account must not wait for the runtime types"); coder.signal(); let values = try await read.value; equal(values[f.xor],.zero); equal(values[f.val],.zero) }
    func testPreCancelledReadDoesNotIssueStorageRequests() async throws { let f = try make(); let task = Task { withUnsafeCurrentTask { $0?.cancel() }; return try await f.read() }; do { _ = try await task.value; XCTFail("Cancelled read succeeded") } catch {} ; equal(f.engine.queries.count,0) }
}

final class PortfolioStorageTests: XCTestCase {
    func testBatchKeysMatchTheSingleAssetFactoryAndKeepTheRequestedPrecision() throws {
        let factory = StorageKeyFactory()
        let xor = WalletAssetId.xor.rawValue
        let tokens = (3...18).map { Data(repeating: UInt8($0), count: 32) }
        var assets: [PortfolioStorage.Asset] = tokens.enumerated().map { index, token in
            (token.toHex(includePrefix: index.isMultiple(of: 2)), Int16(index))
        }
        assets.append((xor, 18))
        for byte: UInt8 in [0, 15, 255] {
            let account = Data(repeating: byte, count: 32)
            let request = try PortfolioStorage(accountId: account, assets: assets)
            XCTAssertEqual(request.keys.first, try factory.accountInfoKeyForId(account).toHex(includePrefix: true))
            XCTAssertEqual(request.keys.count, assets.count)
            for (index, id) in tokens.enumerated() {
                let key = try factory.accountsKey(account: account, asset: id).toHex(includePrefix: true)
                XCTAssertEqual(request.tokens[key]?.id, assets[index].id)
                XCTAssertEqual(request.tokens[key]?.precision, assets[index].precision)
            }
        }
    }

    func testIdentifierAliasesCannotChangeStorageMapsOrRepeatKeys() throws {
        let account = Data(repeating: 1, count: 32)
        let xor = WalletAssetId.xor.rawValue
        let bare = String(xor.dropFirst(2))
        let request = try PortfolioStorage(accountId: account, assets: [(bare, 18)])
        XCTAssertEqual(request.native?.asset.id, bare)
        XCTAssertTrue(request.tokens.isEmpty)
        for id in [xor, WalletAssetId.val.rawValue] {
            XCTAssertThrowsError(try PortfolioStorage(accountId: account, assets: [(id, 1), (String(id.dropFirst(2)), 2)]))
        }
        for precision: Int16 in [-1, 256] {
            XCTAssertThrowsError(try PortfolioStorage(accountId: account, assets: [(xor, precision)]))
        }
    }

    func testOnlyWholeASCIIHexBytesAreDecoded() {
        let expected = Data(0...255)
        let text = expected.toHex()
        XCTAssertEqual(Data(storageHex: text, count: 256), expected)
        XCTAssertEqual(Data(storageHex: "0x" + text.uppercased(), count: 256), expected)
        XCTAssertNil(Data(storageHex: text, count: 255))
        for bad in ["", "0x", "0x0", "0x00\n", "00 1", "0g", "0０", "٣0", "0\u{0}"] {
            XCTAssertNil(Data(storageHex: bad))
        }
    }

    func testReorderedAndNullResponsesConsumeTheirExactRequestedKeys() throws {
        let value = String(repeating: "FB", count: 48)
        let values = try PortfolioStorage.values([["CD", value], ["0xAB", nil], ["0x01", "0x1234"]],
                                                  keys: ["0xab", "0xcd", "0x01"], nativeKey: "0x01")
        XCTAssertEqual(values, ["0xcd": Data(repeating: 251, count: 48), "0x01": Data([18, 52])])
        let missing: [[String?]] = [["0xab", nil]]
        for bad in [missing, missing + [["AB", nil]], missing + [["0x02", nil]],
                    missing + [["0xcd"]], missing + [[nil, nil]], missing + [["0xc０", nil]]] {
            XCTAssertThrowsError(try PortfolioStorage.values(bad, keys: ["0xab", "0xcd"], nativeKey: nil))
        }
    }

    func testCorruptValueCannotBeMistakenForAnEmptyAccount() {
        for value in ["0x", "0x00", String(repeating: "00", count: 49), String(repeating: "０0", count: 48)] {
            XCTAssertThrowsError(try PortfolioStorage.values([["0xab", value]], keys: ["0xab"], nativeKey: nil))
        }
    }
}

final class PortfolioReadDeadlineTests: XCTestCase {
    func testCompletedReadsPreserveTheirValueOrOriginalError() async throws {
        let value = try await PortfolioReadDeadline.run(seconds: 60) { 42 }
        XCTAssertEqual(value, 42)
        do {
            try await PortfolioReadDeadline.run(seconds: 60) { throw PortfolioReaderError.invalidStorageResponse }
            XCTFail("Read error was lost")
        } catch PortfolioReaderError.invalidStorageResponse {}
    }

    func testInvalidTimeoutNeverStartsARead() async {
        for seconds in [0, -1, Double.nan, .infinity, .greatestFiniteMagnitude] {
            do {
                try await PortfolioReadDeadline.run(seconds: seconds) { XCTFail("Read started") }
                XCTFail("Invalid timeout was accepted")
            } catch PortfolioReaderError.noConnection {} catch { XCTFail("Unexpected error: \(error)") }
        }
    }

    func testAlreadyCancelledCallerDoesNotStartARead() async {
        let caller = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await PortfolioReadDeadline.run(seconds: 60) { XCTFail("Read started") }
        }
        do {
            try await caller.value
            XCTFail("Cancelled read succeeded")
        } catch is CancellationError {} catch { XCTFail("Unexpected error: \(error)") }
    }

    private actor HeldRead {
        private var pending: CheckedContinuation<Int, Never>?

        func read(started: XCTestExpectation) async -> Int {
            await withCheckedContinuation {
                pending = $0
                started.fulfill()
            }
        }

        func reply() {
            pending?.resume(returning: 42)
            pending = nil
        }
    }

    func testCancellationReleasesTheCallerBeforeAnUncooperativeReaderReplies() async {
        let held = HeldRead()
        let started = expectation(description: "Read started")
        let cancelled = expectation(description: "Underlying read cancelled")
        let finished = expectation(description: "Caller released")
        let caller = Task {
            defer { finished.fulfill() }
            do {
                _ = try await PortfolioReadDeadline.run(seconds: 60) {
                    await withTaskCancellationHandler {
                        await held.read(started: started)
                    } onCancel: {
                        cancelled.fulfill()
                    }
                }
                XCTFail("Cancelled read returned a balance")
            } catch is CancellationError {} catch { XCTFail("Unexpected error: \(error)") }
        }
        await fulfillment(of: [started], timeout: 5)
        caller.cancel()
        await fulfillment(of: [cancelled, finished], timeout: 5)
        await held.reply()
        await caller.value
    }

    func testTimeoutCancelsAReadAndDiscardsItsLateAnswer() async {
        let cancelled = expectation(description: "Read cancelled")
        do {
            _ = try await PortfolioReadDeadline.run(seconds: 0.1) {
                do { try await Task.sleep(nanoseconds: 60_000_000_000) } catch { cancelled.fulfill() }
                return 42
            }
            XCTFail("Late answer was accepted")
        } catch PortfolioReaderError.noConnection {} catch { XCTFail("Unexpected error: \(error)") }
        await fulfillment(of: [cancelled], timeout: 5)
    }
}
private enum PortfolioReadError: Error { case offline }
@MainActor private final class PortfolioReadDone { var value = false }
@MainActor
private final class PortfolioReadFixture {
    let xor = WalletAssetId.xor.rawValue, val = WalletAssetId.val.rawValue, pswap = WalletAssetId.pswap.rawValue
    let keyData = Data(repeating:3,count:32), queue = OperationQueue(), engine = PortfolioReadEngine(), runtime: PortfolioReadRuntime
    let address: String; var subject: PortfolioSora2BalanceReader!
    static let coder: Result<RuntimeCoderFactory,Error> = Result {
        let root = URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let snapshot = try RuntimeSnapshotFactory.makeOwnTypesSnapshot(chainId:PIIndexerClient.soraMainnetGenesis,runtimeMetadataItem:SoraPassport.RuntimeMetadataItem(chain:PIIndexerClient.soraMainnetGenesis,version:133,txVersion:131,metadata:Data(contentsOf:root.appendingPathComponent("Fixtures/Modernization/sora2-metadata-spec133.scale")),resolver:nil),ownTypes:Data(contentsOf:root.appendingPathComponent("SoraPassport/Resources/runtime-sora.json")),dataHasher:.twox256)
        return RuntimeCoderFactory(catalog:snapshot.typeRegistryCatalog,specVersion:133,txVersion:131,metadata:snapshot.metadata)
    }
    init() throws {
        runtime = PortfolioReadRuntime(coder:try Self.coder.get()); address = try SS58AddressFactory().addressFromAccountId(data:keyData,type:Chain.sora.addressType())
        let engine = engine, runtime = runtime; subject = PortfolioSora2BalanceReader(engine:{engine},runtime:{runtime},queue:queue)
        engine.values[try key(val)] = Self.token(free: 100, reserved: 30, frozen: 20); engine.values[try key(pswap)] = Self.token(free: 100, reserved: 30, frozen: 20)
        engine.nativeBytes = "0x" + String(repeating:"00",count:16) + Self.u128(100) + Self.u128(30) + Self.u128(50) + Self.u128(0)
    }
    func key(_ asset:String) throws -> String { try StorageKeyFactory().accountsKey(account:keyData,asset:Data.sora(hex:asset)).toHex(includePrefix:true) }
    func read(_ assets:[(String,Int16)]? = nil) async throws -> [String:PortfolioRawBalance] { try await subject.balances(address:address,assets:assets ?? [(val,2)]) }
    nonisolated static func u128(_ value:UInt64)->String { var little = value.littleEndian; return withUnsafeBytes(of:&little){Data($0)}.toHex()+String(repeating:"00",count:8) }
    nonisolated static func token(free: UInt64, reserved: UInt64, frozen: UInt64) -> String {
        "0x" + u128(free) + u128(reserved) + u128(frozen)
    }
}
private final class PortfolioReadRuntime: SoraPassport.RuntimeCodingServiceProtocol {
    let coder:RuntimeCoderFactoryProtocol; var calls = 0, failure:Error?, gate:DispatchSemaphore?; private let lock = NSLock(); private var didStart = false; var started:Bool { lock.lock(); defer { lock.unlock() }; return didStart }
    init(coder:RuntimeCoderFactoryProtocol){self.coder = coder}
    func fetchCoderFactoryOperation(with timeout:TimeInterval,closure:SoraPassport.RuntimeMetadataClosure?)->BaseOperation<RuntimeCoderFactoryProtocol>{ calls += 1; let gate = gate; return ClosureOperation { self.lock.lock(); self.didStart = true; self.lock.unlock(); gate?.wait(); if let failure = self.failure {throw failure}; return self.coder } }
}
private final class PortfolioReadEngine: JSONRPCEngine {
    var url:URL?; var pendingEngineRequests:[JSONRPCRequest]{[]}
    var emptyUpdates = false, missingChanges = false, malformedKey = false
    var values = [String:String](), nativeBytes = "", nullValues = false, reverse = false, omitLast = false, duplicate = false, extra = false, failure:Error?, replyGate:DispatchSemaphore?
    private let lock = NSLock(); private var recorded = [[String]]()
    var queries:[[String]]{ lock.lock();defer{lock.unlock()};return recorded }
    func callMethod<P:Codable,T:Decodable>(_ method:String,params:P?,options:JSONRPCOptions,completion closure:((Result<T,Error>)->Void)?) throws -> UInt16 {
        XCTAssertEqual(method,SoraPassport.RPCMethod.queryStorageAt)
        let params = try JSONSerialization.jsonObject(with:JSONEncoder().encode(params)) as? [Any]; let keys = try XCTUnwrap(params?.first as? [String]); lock.lock();recorded.append(keys);lock.unlock()
        let result = Result<T,Error> {
            if let failure {throw failure}
            var changes:[[Any]] = keys.map { [$0, nullValues ? NSNull() : values[$0] ?? nativeBytes] }
            if reverse {changes.reverse()}; if omitLast {changes = Array(changes.dropLast())}; if duplicate,let first = changes.first {changes.append(first)}; if extra {changes.append(["0x0102",PortfolioReadFixture.token(free: 1, reserved: 3, frozen: 2)])}
            if malformedKey, !changes.isEmpty { changes[0][0] = "0xgg" }
            var update:[String:Any] = ["block":"0x"+String(repeating:"ab",count:32)]
            if !missingChanges {update["changes"] = changes}
            let body:[[String:Any]] = emptyUpdates ? [] : [update]
            return try JSONDecoder().decode(T.self,from:JSONSerialization.data(withJSONObject:body))
        }
        let gate = replyGate; DispatchQueue.global().async{ gate?.wait(); gate?.signal(); closure?(result) };return 1
    }
    func subscribe<P:Codable,T:Decodable>(_ method:String,params:P?,updateClosure:@escaping(T)->Void,failureClosure:@escaping(Error,Bool)->Void)throws->UInt16{throw PortfolioReadError.offline}
    func cancelForIdentifier(_ identifier:UInt16){};func generateRequestId()->UInt16{1};func addSubscription(_ subscription:JSONRPCSubscribing){};func connectIfNeeded(){};func disconnectIfNeeded(){};func unsubsribe(_ identifier:UInt16)throws{}
}

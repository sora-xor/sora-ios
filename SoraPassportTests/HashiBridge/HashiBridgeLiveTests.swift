// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

import BigInt
import Foundation
import IrohaCrypto
import Security
import SSFModels
import SSFUtils
import XCTest
@testable import SoraPassport

/// LIVE NETWORK TEST, read only: SORA2 mainnet through the app's bounded HTTPS
/// transport and Ethereum mainnet through the public endpoints. Nothing is
/// signed for broadcast or sent; the fee check signs a throwaway in-memory
/// key's extrinsic only to price it and dry-run it. Runs only with
///
///     TEST_RUNNER_SORA_LIVE_NETWORK_TESTS=1 TEST_RUNNER_SORA_LIVE_NETWORK_NODE=wss://mof2.sora.org
final class HashiBridgeLiveTests: XCTestCase {
    private var node: URL!
    private var sora: HashiBridgeSoraRPC!
    private let ethereum = EthereumRPCClient()

    override func setUpWithError() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SORA_LIVE_NETWORK_TESTS"] == "1",
                          "Live-network test. Set TEST_RUNNER_SORA_LIVE_NETWORK_TESTS=1 to run it.")
        guard let endpoint = ProcessInfo.processInfo.environment["SORA_LIVE_NETWORK_NODE"], let url = URL(string: endpoint),
              url.scheme == "wss", SoraNodeConnectionPolicy.isAllowedEndpoint(url) else {
            throw XCTSkip("Select an approved node with TEST_RUNNER_SORA_LIVE_NETWORK_NODE.")
        }
        node = url
        sora = HashiBridgeSoraRPC(engine: Sora2BoundedHTTPJSONRPCEngine(nodeURL: url), runtime: nil)
    }

    /// Today: recovery complete on 142 (the legacy latch is still set but no longer
    /// read), no guardian halt, Initialized, no stalled request, no operator report in
    /// the config, and the three signers seen signing in the last days ⇒ open.
    func testAvailabilityToday() async throws {
        let inputs = try await sora.availabilityInputs(reports: HashiBridgeRemoteConfigReportFetcher())
        XCTAssertGreaterThanOrEqual(inputs.specVersion, 142)
        XCTAssertEqual(inputs.legacyHalt, Data([1]), "The legacy recovery latch is still present")
        XCTAssertNil(inputs.guardianHalt)
        XCTAssertEqual(inputs.bridgeStatus, Data([0]))
        XCTAssertEqual(inputs.peers, 3)
        XCTAssertFalse(inputs.pendingPeer)
        if case .complete = HashiBridgeRecoveryRule.evaluate({ inputs.recovery[$0] }) {} else {
            XCTFail("Recovery should read as complete: \(inputs.recovery.keys.sorted())")
        }
        XCTAssertNil(inputs.report, "The config has no hashi_bridge_status today")
        let availability = HashiBridgeAvailabilityRule.evaluate(inputs)
        print("HashiLive availability spec=\(inputs.specVersion) queue=\(inputs.queuedSubmissionHeights) reasons=\(availability.reasons)")
        print("HashiLive signers=\(inputs.signerActivity)")
        XCTAssertEqual(inputs.signerActivity.count, 3)
        XCTAssertTrue(inputs.signerActivity.allSatisfy(\.hasSigned))
        XCTAssertTrue(availability.allowsNewTransfers)
    }

    func testContractPinsAndDenominator() async throws {
        try await sora.verifyContracts()
        let denominator = try await sora.denominator()
        XCTAssertEqual(denominator, BigUInt(10).power(38))
        let lockedXor = try await sora.lockedAssets(HashiBridgeContract.xorAssetId)
        XCTAssertGreaterThan(lockedXor, 0)
        print("HashiLive lockedAssets XOR=\(lockedXor)")
    }

    func testRegisteredAssets() async throws {
        let assets = try await sora.registeredAssets()
        let counts = Dictionary(grouping: assets, by: \.kind).mapValues(\.count)
        print("HashiLive registered=\(assets.count) \(counts)")
        XCTAssertEqual(assets.count, 197)
        XCTAssertEqual(counts[.sidechain], 174)
        XCTAssertEqual(counts[.thischain], 22)
        XCTAssertEqual(counts[.sidechainOwned], 1)
        XCTAssertTrue(assets.contains { $0.isVal && $0.kind == .sidechainOwned })
        XCTAssertTrue(assets.contains { $0.isNativeEther })
    }

    func testThischainTokensOnTheBridge() async throws {
        let expected = [
            HashiBridgeContract.xorAssetId: "0x1D03EbBd6bE00B805702dDe42313dcF44aC1a6Eb",
            "0x0200050000000000000000000000000000000000000000000000000000000000": "0x519C1001D550C0a1DaE7d1fC220f7d14c2A521BB"
        ]
        for (assetId, token) in expected {
            let result = try await ethereum.ethCall(to: HashiBridgeContract.bridge,
                                                    data: try HashiBridgeABI.sidechainTokensCall(try EthereumHex.data(assetId, length: 32)))
            XCTAssertEqual(try EthereumABI.decodeAddress(result).checksummed, token)
            let mapped = try await ethereum.ethCall(to: HashiBridgeContract.bridge,
                                                    data: try HashiBridgeABI.sidechainTokensByAddressCall(try EthereumAddress(string: token)))
            XCTAssertEqual(EthereumHex.string(mapped.prefix(32)), assetId)
        }
        let chainId = try await ethereum.chainId()
        XCTAssertEqual(chainId, 1)
    }

    /// The two restored approved requests are already paid: used() is true and
    /// the exact claim reverts with "txHash already used". Nothing is sent.
    func testRestoredApprovedRequestsAreAlreadyReceived() async throws {
        let eth = try HashiBridgeFixture.object("eth")
        let claims = try XCTUnwrap(eth["approvedRequestToClaim"] as? [[String: Any]])
        let assets = [
            "0xb30918ae8c36f2e0bcbb7209e8442f0145f8b9e9bb829d2c6cba8dfdc9572761": "0x0200050000000000000000000000000000000000000000000000000000000000",
            "0xaeb31d2f7bf1eb4665a287c9f0d122ad6877207fd611f34b5e39343f6ff5654e": "0x00513be65493a7fc3e2128d4230061a530acf40478a4affa20bbba27a310673e"
        ]
        for claim in claims {
            let hashText = try XCTUnwrap(claim["requestHash"] as? String)
            let hash = try EthereumHex.data(hashText, length: 32)
            let status = try await sora.requestStatus(hash)
            XCTAssertEqual(status, .approvalsReady)
            let approved = try await sora.approvedRequest(hash)
            let request = try XCTUnwrap(approved)
            let plan = try HashiBridgeClaimRule.plan(for: request, expecting: .init(
                requestHash: hash, assetId: try EthereumHex.data(XCTUnwrap(assets[hashText]), length: 32), registeredToken: nil,
                ethereumAmount: try XCTUnwrap(BigUInt(XCTUnwrap(claim["amount"] as? String))), recipient: request.to))
            XCTAssertEqual(plan.calldata, try HashiBridgeFixture.hex(claim["calldata"]))
            let used = try EthereumABI.decodeBool(try await ethereum.ethCall(to: plan.contract, data: try HashiBridgeABI.usedCall(hash)))
            XCTAssertTrue(used, hashText)
            do {
                _ = try await ethereum.ethCall(to: plan.contract, data: plan.calldata, from: request.to)
                XCTFail("The claim must revert")
            } catch let EthereumRPCError.reverted(reason) {
                XCTAssertEqual(reason, "txHash already used")
            }
            do {
                _ = try await ethereum.estimateGas(from: request.to, to: plan.contract, value: 0, data: plan.calldata)
                XCTFail("The estimate must revert")
            } catch let EthereumRPCError.reverted(reason) {
                print("HashiLive estimate revert \(hashText): \(reason ?? "nil")")
            }
        }
    }

    /// The real XOR deposit (eth.json realTransactions[4]) is Done as an incoming transfer request.
    func testIncomingCompletionOfARealDeposit() async throws {
        let ethTx = try EthereumHex.data("0xdbd364b227386e144e17a652628c1813d6087c11f1428f61e95116193de341a1", length: 32)
        let loaded = try await sora.incomingRequestHash(ethereumTxHash: ethTx)
        let incoming = try XCTUnwrap(loaded)
        let status = try await sora.requestStatus(incoming)
        XCTAssertEqual(status, .done)
        let fetched = try await ethereum.receipt(EthereumHex.string(ethTx))
        let receipt = try XCTUnwrap(fetched)
        XCTAssertTrue(HashiBridgeReceiptRule.hasDeposit(
            receipt, destination: try EthereumHex.data("0x1ee82c15820c4a6b8ad9751b32d3b0c950d02d0018469833153048eedea27426", length: 32),
            amount: BigUInt("11614782706209520836"), token: try EthereumAddress(string: "0x1D03EbBd6bE00B805702dDe42313dcF44aC1a6Eb")))
    }

    /// A transferToSidechain built by the app's call and extrinsic code is priced
    /// by the live runtime (≈ 1 XOR) and dry-run; it is never submitted.
    func testTransferToSidechainFeeAndDryRun() async throws {
        let rpc = PolkamarktRPCClient(engine: Sora2BoundedHTTPJSONRPCEngine(nodeURL: node))
        let genesis = try await rpc.reviewedGenesisHash()
        let head = try await rpc.finalizedHead()
        let header = try await rpc.header(at: head)
        let version = try await rpc.runtimeVersion(at: head)
        let metadataHex = try await rpc.metadataHex(at: head)
        let snapshot = try RuntimeSnapshotFactory.makeOwnTypesSnapshot(
            chainId: genesis,
            runtimeMetadataItem: SoraPassport.RuntimeMetadataItem(chain: genesis, version: version.specVersion,
                                                                  txVersion: version.transactionVersion,
                                                                  metadata: try Data(hexStringSSF: metadataHex), resolver: nil),
            ownTypes: try ReviewedSoraRuntimeSnapshotAdmission.loadReviewedChainTypes(), dataHasher: .twox256)
        let factory = RuntimeCoderFactory(catalog: snapshot.typeRegistryCatalog, specVersion: snapshot.specVersion,
                                          txVersion: snapshot.txVersion, metadata: snapshot.metadata)
        var seed = Data(count: 32)
        _ = seed.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 32, $0.baseAddress!) }
        let keypair = try SNKeyFactory().createKeypair(fromSeed: seed)
        seed.resetBytes(in: 0 ..< seed.count)
        let publicKey = keypair.publicKey().rawData()
        let secret = keypair.privateKey().rawData()
        let numberHex = header.number.hasPrefix("0x") ? String(header.number.dropFirst(2)) : header.number
        let era = Era(blockNumber: try XCTUnwrap(UInt64(numberHex, radix: 16)),
                      eraLength: UInt64(Sora2SubmissionRecoveryContext.reviewedEraPeriod))
        let (extrinsic, _) = try ExtrinsicService.assembleSignedExtrinsic(
            codingFactory: factory,
            parameters: .init(genesisHash: genesis, accountId: publicKey, nonce: 0, era: era, eraBlockHash: head),
            cryptoType: .sr25519,
            customClosure: { builder in
                try builder.adding(call: RuntimeCall.ethBridgeTransferToSidechain(
                    assetId: HashiBridgeContract.xorAssetId,
                    to: try EthereumAddress(string: "0x94b3c5Fc67b0c63beFCC74D7Afcd333baa697B2A"),
                    amount: BigUInt(10).power(18)))
            },
            signingClosure: { payload in
                try ThrowawaySigner(secretKey: secret, publicKey: publicKey).sign(payload).rawData()
            })
        let hex = extrinsic.toHex(includePrefix: true)
        struct QueryInfo: Decodable { let partialFee: String }
        let info: QueryInfo = try await sora.call(SoraPassport.RPCMethod.paymentInfo, [hex])
        let fee = try XCTUnwrap(BigUInt(info.partialFee))
        print("HashiLive transferToSidechain partialFee=\(fee) spec=\(version.specVersion)")
        XCTAssertGreaterThan(fee, BigUInt(10).power(17))
        XCTAssertLessThan(fee, BigUInt(10).power(19))
        let outcome = try await sora.dryRun(hex)
        print("HashiLive dryRun => \(outcome)")
        // A zero-balance key cannot pay the fee: the dry run refuses it, so a real
        // wallet would see the reason instead of broadcasting.
        XCTAssertNotEqual(outcome, .ok)
    }

    private final class ThrowawaySigner: SigningWrapperProtocol {
        let secretKey: Data
        let publicKey: Data
        init(secretKey: Data, publicKey: Data) {
            self.secretKey = secretKey
            self.publicKey = publicKey
        }
        func sign(_ originalData: Data) throws -> IRSignatureProtocol {
            try signSr25519(originalData, secretKeyData: secretKey, publicKeyData: publicKey)
        }
    }

    func testOperatorReportIsMissingToday() async throws {
        let report = try await HashiBridgeRemoteConfigReportFetcher().fetchReport()
        XCTAssertNil(report)
    }

    /// The live runtime's call table and error names, the bridge's caps and locked
    /// liquidity, and what Ethereum charges today. Reads and estimates only.
    func testCallTableLimitsLiquidityAndEthereumFeesToday() async throws {
        let rpc = PolkamarktRPCClient(engine: Sora2BoundedHTTPJSONRPCEngine(nodeURL: node))
        let genesis = try await rpc.reviewedGenesisHash()
        let head = try await rpc.finalizedHead()
        let version = try await rpc.runtimeVersion(at: head)
        let metadataHex = try await rpc.metadataHex(at: head)
        let snapshot = try RuntimeSnapshotFactory.makeOwnTypesSnapshot(
            chainId: genesis,
            runtimeMetadataItem: SoraPassport.RuntimeMetadataItem(chain: genesis, version: version.specVersion,
                                                                  txVersion: version.transactionVersion,
                                                                  metadata: try Data(hexStringSSF: metadataHex), resolver: nil),
            ownTypes: try ReviewedSoraRuntimeSnapshotAdmission.loadReviewedChainTypes(), dataHasher: .twox256)
        let metadata = snapshot.metadata
        XCTAssertEqual(metadata.getModuleIndex(HashiBridgeContract.palletName), 31)
        XCTAssertEqual(try metadata.getCallIndex(in: HashiBridgeContract.palletName, callName: HashiBridgeContract.transferCallName), 3)
        let errors = HashiBridgeSoraRPC.moduleTables(metadata).errors[HashiBridgeEventParser.palletIndex] ?? []
        for (index, name) in HashiBridgeEventParser.palletErrors {
            XCTAssertEqual(errors.indices.contains(index) ? errors[index] : nil, name, "ethBridge error \(index)")
        }
        print("HashiLive spec=\(version.specVersion) tx=\(version.transactionVersion) ethBridge=31 transferToSidechain=0x1f03")

        let dai = "0x0200060000000000000000000000000000000000000000000000000000000000"
        let eth = "0x0200070000000000000000000000000000000000000000000000000000000000"
        let usdt = "0x0083a6b3fbc6edae06f115c8953ddd7cbfba0b74579d6ea190f96853073b76f4"
        for assetId in [HashiBridgeContract.xorAssetId, HashiBridgeContract.valAssetId, dai, eth] {
            let limit = try await sora.transferLimit(assetId: assetId)
            XCTAssertNotNil(limit, "\(assetId) is a limited asset")
            print("HashiLive limit \(assetId.prefix(10)) max=\(limit?.maximum ?? 0) period=\(limit?.periodBlocks ?? 0) consumed=\(limit?.consumed ?? 0)")
        }
        for assetId in [dai, eth, usdt, HashiBridgeContract.valAssetId] {
            let locked = try await sora.lockedAssets(assetId)
            print("HashiLive lockedAssets \(assetId.prefix(10))=\(locked)")
        }

        let baseFee = try await ethereum.latestBaseFee()
        let priority = try await ethereum.maxPriorityFeePerGas()
        let fees = HashiBridgeGasRule.fees(baseFee: baseFee, suggestedPriority: priority)
        XCTAssertGreaterThan(baseFee, 0)
        XCTAssertLessThanOrEqual(fees.maxPriorityFeePerGas, HashiBridgeGasRule.priorityCap)
        // An approval is what any account can estimate: USDT approve(Bridge, 0) from the test phrase's address.
        let usdtToken = try EthereumAddress(string: "0xdAC17F958D2ee523a2206206994597C13D831ec7")
        let owner = try EthereumAddress(string: "0x9858EfFD232B4033E47d90003D41EC34EcaEda94")
        let approveGas = try await ethereum.estimateGas(
            from: owner, to: usdtToken, value: 0,
            data: try HashiBridgeABI.approveCall(spender: HashiBridgeContract.bridge, amount: 0))
        XCTAssertGreaterThan(approveGas, 20_000)
        XCTAssertLessThan(approveGas, 100_000)
        let daiToken = try EthereumAddress(string: "0x6B175474E89094C44Da98b954EedeAC495271d0F")
        let bridgeDai = try EthereumABI.decodeUInt(try await ethereum.ethCall(to: daiToken, data: try HashiBridgeABI.balanceOfCall(HashiBridgeContract.bridge)))
        let claimCost = fees.maxFeePerGas * HashiBridgeContract.FallbackGas.receiveBySidechainAssetId
        print("HashiLive ethereum baseFee=\(baseFee) priority=\(priority) maxFee=\(fees.maxFeePerGas) approveGas=\(approveGas) "
              + "claimCost(XOR fallback)=\(claimCost) bridgeDAI=\(bridgeDai)")
    }
}

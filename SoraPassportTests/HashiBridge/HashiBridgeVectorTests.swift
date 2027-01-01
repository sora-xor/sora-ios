// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

import BigInt
import Foundation
import IrohaCrypto
import SoraKeystore
import SSFCrypto
import SSFUtils
import XCTest
@testable import SoraPassport

/// The golden vectors of sora_wallet/hashi-bridge-2026-11-24/vectors (ethers
/// 6.13.4 / polkadot.js against live mainnet, read only), copied into the test
/// bundle as `HashiBridgeFixtures`. Every byte must match.
enum HashiBridgeFixture {
    static func data(_ name: String, _ ext: String) throws -> Data {
        let bundle = Bundle(for: HashiBridgeVectorTests.self)
        let url = try XCTUnwrap(bundle.url(forResource: name, withExtension: ext, subdirectory: "HashiBridgeFixtures"),
                                "Missing fixture \(name).\(ext)")
        return try Data(contentsOf: url)
    }

    static func object(_ name: String) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: data(name, "json")) as? [String: Any])
    }

    static func json(_ value: Any) throws -> JSON {
        try JSONDecoder().decode(JSON.self, from: JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed]))
    }

    static func hex(_ text: Any?) throws -> Data {
        try EthereumHex.data(try XCTUnwrap(text as? String))
    }

    static func spec142Factory() throws -> RuntimeCoderFactory {
        let genesis = PIIndexerClient.soraMainnetGenesis
        let snapshot = try RuntimeSnapshotFactory.makeOwnTypesSnapshot(
            chainId: genesis,
            runtimeMetadataItem: SoraPassport.RuntimeMetadataItem(chain: genesis, version: 142, txVersion: 134,
                                                                  metadata: try data("sora2-metadata-spec142", "scale"), resolver: nil),
            ownTypes: try ReviewedSoraRuntimeSnapshotAdmission.loadReviewedChainTypes(),
            dataHasher: .twox256
        )
        return RuntimeCoderFactory(catalog: snapshot.typeRegistryCatalog, specVersion: snapshot.specVersion,
                                   txVersion: snapshot.txVersion, metadata: snapshot.metadata)
    }
}

final class HashiBridgeVectorTests: XCTestCase {
    private var eth: [String: Any] = [:]
    private var sora: [String: Any] = [:]

    override func setUpWithError() throws {
        eth = try HashiBridgeFixture.object("eth")
        sora = try HashiBridgeFixture.object("sora")
    }

    // MARK: Hex encoding

    func testHexOutputPreservesPrefixesAndSliceBoundaries() {
        let bytes = Data([0xfe, 0x00, 0x0a, 0xbc, 0xff, 0xee])
        for (data, digits) in [(Data(), ""), (bytes[1..<1], ""), (bytes[1..<5], "000abcff")] {
            XCTAssertEqual(data.soraHex, digits)
            XCTAssertEqual(data.soraHexWithPrefix, "0x" + digits)
            XCTAssertEqual(EthereumHex.string(data, prefix: false), digits)
            XCTAssertEqual(EthereumHex.string(data), "0x" + digits)
        }
    }

    func testHexOutputMatchesEveryByteAcrossBridgeAndTransferCalls() throws {
        let bytes = Data(UInt8.min...UInt8.max)
        let expected = "0x" + (bytes as NSData).toHexString()
        XCTAssertEqual(EthereumHex.string(bytes), expected)
        let array = try JSONEncoder().encode(bytes.map { String($0) })
        XCTAssertEqual(try JSONDecoder().decode(SoraPassport.ArrayCodable.self, from: array).wrappedValue, expected)
        let asset = try JSONEncoder().encode(["code": bytes])
        XCTAssertEqual(try JSONDecoder().decode(AssetId.self, from: asset).value, expected)
    }

    // MARK: Ethereum account

    func testKeyDerivationMatchesMetaMaskDefaultAccount() throws {
        let derivation = try XCTUnwrap(eth["keyDerivation"] as? [String: Any])
        XCTAssertEqual(derivation["path"] as? String, EthereumKeyDerivation.pathDescription)
        let cases = try XCTUnwrap(derivation["cases"] as? [[String: Any]])
        XCTAssertEqual(cases.count, 5)
        for item in cases {
            let mnemonic = try XCTUnwrap(item["mnemonic"] as? String)
            let seed = try EthereumKeyDerivation.seed(mnemonic: mnemonic)
            XCTAssertEqual(seed, try HashiBridgeFixture.hex(item["bip39SeedHex"]), mnemonic)
            var key = try EthereumKeyDerivation.derive(mnemonic: mnemonic)
            defer { key.wipe() }
            XCTAssertEqual(key.privateKey, try HashiBridgeFixture.hex(item["privateKey"]), mnemonic)
            XCTAssertEqual(try Secp256k1.decompress(key.compressedPublicKey), try HashiBridgeFixture.hex(item["publicKeyUncompressed"]))
            XCTAssertEqual(key.address.checksummed, item["address"] as? String)
            // The library's own decompression agrees.
            XCTAssertEqual(try key.compressedPublicKey.ethereumAddressFromPublicKey(), key.address.data)
        }
    }

    func testEIP55Checksums() throws {
        let cases = try XCTUnwrap(eth["checksum"] as? [[String: String]])
        XCTAssertEqual(cases.count, 5)
        for item in cases {
            let lower = try XCTUnwrap(item["lower"]), checksummed = try XCTUnwrap(item["checksummed"])
            XCTAssertEqual(try EthereumAddress(string: lower).checksummed, checksummed)
            XCTAssertEqual(try EthereumAddress(string: checksummed).lowercased, lower)
            XCTAssertEqual(try EthereumAddress(string: "0x" + lower.dropFirst(2).uppercased()).checksummed, checksummed)
            // One flipped letter breaks the checksum.
            if let index = checksummed.dropFirst(2).firstIndex(where: { $0.isLetter }) {
                var broken = checksummed
                let flipped = broken[index].isUppercase ? broken[index].lowercased() : broken[index].uppercased()
                broken.replaceSubrange(index ... index, with: flipped)
                XCTAssertThrowsError(try EthereumAddress(string: broken))
            }
        }
    }

    // MARK: ABI

    func testABICalldata() throws {
        let cases = try XCTUnwrap(eth["abi"] as? [[String: Any]])
        XCTAssertEqual(cases.count, 8)
        for item in cases {
            let args = try XCTUnwrap(item["args"] as? [String])
            let expected = try HashiBridgeFixture.hex(item["calldata"])
            let actual: Data
            switch try XCTUnwrap(item["fn"] as? String) {
            case "approve", "approve(0)":
                actual = try HashiBridgeABI.approveCall(spender: EthereumAddress(string: args[0]), amount: XCTUnwrap(BigUInt(args[1])))
            case "allowance":
                actual = try HashiBridgeABI.allowanceCall(owner: EthereumAddress(string: args[0]), spender: EthereumAddress(string: args[1]))
            case "balanceOf":
                actual = try HashiBridgeABI.balanceOfCall(EthereumAddress(string: args[0]))
            case "decimals":
                actual = try HashiBridgeABI.decimalsCall()
            case "used":
                actual = try HashiBridgeABI.usedCall(EthereumHex.data(args[0], length: 32))
            case "sendERC20ToSidechain":
                actual = try HashiBridgeABI.sendERC20Call(soraAccountId: EthereumHex.data(args[0], length: 32),
                                                          amount: XCTUnwrap(BigUInt(args[1])), token: EthereumAddress(string: args[2]))
            case "sendEthToSidechain":
                actual = try HashiBridgeABI.sendEthCall(soraAccountId: EthereumHex.data(args[0], length: 32))
            default:
                return XCTFail("Unknown vector \(item)")
            }
            XCTAssertEqual(actual, expected, item["fn"] as? String ?? "")
        }
    }

    /// Every address the app pins is written in its exact EIP-55 form, is not
    /// zero, and is read without a trap. (A mixed-case pin with a wrong
    /// checksum used to crash the first bridge read.)
    func testPinnedAddressesAreEIP55() throws {
        XCTAssertEqual(HashiBridgeContract.pinnedAddresses.count, 3)
        for pin in HashiBridgeContract.pinnedAddresses {
            XCTAssertFalse(pin.address.isZero, pin.text)
            XCTAssertEqual(pin.address.checksummed, pin.text, "Not written in EIP-55")
            XCTAssertEqual(try EthereumAddress(string: pin.text), pin.address)
        }
        XCTAssertEqual(HashiBridgeContract.valMaster.checksummed, "0xd1eEB2f30016FFfd746233Ee12c486E7Ca8eFeF1")
        XCTAssertEqual(HashiBridgeContract.legacyXorMaster.checksummed, "0xc08Edf13Be9b9cC584C5DA8004ce7E6Be63c1316")
        // The VAL master as ethers wrote it in a real mainnet claim (eth.json realTransactions).
        let real = try XCTUnwrap(eth["realTransactions"] as? [[String: Any]])
        XCTAssertTrue(real.contains { ($0["to"] as? String) == HashiBridgeContract.valMasterText })
        // A pin that is not an address, or whose mixed case is not its checksum,
        // never traps and never equals a contract: every check against it refuses.
        XCTAssertTrue(EthereumAddress(pinned: "0xnot-an-address").isZero)
        XCTAssertTrue(EthereumAddress(pinned: "").isZero)
        XCTAssertTrue(EthereumAddress(pinned: "0xD1EEB2f30016fffd746233Ee12C486e7CA8eFeF1").isZero, "The web's case is not EIP-55")
        XCTAssertTrue(EthereumAddress(pinned: "0xc08edf13Be9B9CC584c5Da8004CE7e6be63C1316").isZero, "The web's case is not EIP-55")
        XCTAssertThrowsError(try EthereumAddress(string: "0xD1EEB2f30016fffd746233Ee12C486e7CA8eFeF1"), "The web's case is not EIP-55")
        // All lower case carries no checksum and reads the same bytes.
        XCTAssertEqual(EthereumAddress(pinned: HashiBridgeContract.valMaster.lowercased), HashiBridgeContract.valMaster)
        XCTAssertThrowsError(try HashiBridgeAvailabilityRule.verifyContractPins(
            bridgeContract: HashiBridgeContract.bridge.lowercased, valMasterContract: EthereumAddress.zero.lowercased))
        let zero = "0x" + String(repeating: "00", count: 20)
        XCTAssertThrowsError(try HashiBridgeAvailabilityRule.verifyContractPins(bridgeContract: zero, valMasterContract: zero))
    }

    func testSidechainTokenLookups() throws {
        let contracts = try XCTUnwrap(eth["contracts"] as? [String: Any])
        XCTAssertEqual(contracts["bridge"] as? String, HashiBridgeContract.bridge.checksummed)
        // The vectors write every contract in its EIP-55 form, the same text the app pins.
        XCTAssertEqual(contracts["valMaster"] as? String, HashiBridgeContract.valMasterText)
        XCTAssertEqual(contracts["xorMasterLegacyDecommissioned"] as? String, HashiBridgeContract.legacyXorMasterText)
        XCTAssertNoThrow(try EthereumAddress(string: XCTUnwrap(contracts["valMaster"] as? String)))
        XCTAssertNoThrow(try EthereumAddress(string: XCTUnwrap(contracts["xorMasterLegacyDecommissioned"] as? String)))
        let tokens = try XCTUnwrap(contracts["thischainTokensFromBridge_sidechainTokens"] as? [String: [String: String]])
        XCTAssertEqual(tokens.count, 4)
        for (symbol, item) in tokens {
            let assetId = try EthereumHex.data(XCTUnwrap(item["assetId"]), length: 32)
            XCTAssertEqual(try HashiBridgeABI.sidechainTokensCall(assetId), try HashiBridgeFixture.hex(item["calldata"]), symbol)
            XCTAssertNoThrow(try EthereumAddress(string: XCTUnwrap(item["resultAtGeneration"])))
        }
        XCTAssertEqual(tokens["XOR"]?["resultAtGeneration"], "0x1D03EbBd6bE00B805702dDe42313dcF44aC1a6Eb")
    }

    /// The five real mainnet transactions: three claims of each kind and a deposit.
    func testRealMainnetTransactionInputs() throws {
        let transactions = try XCTUnwrap(eth["realTransactions"] as? [[String: Any]])
        XCTAssertEqual(transactions.count, 5)
        for item in transactions {
            let function = try XCTUnwrap(item["function"] as? String)
            let args = try XCTUnwrap(item["args"] as? [[String: Any]])
            let values: [EthereumABI.Value] = try args.map { arg in
                let type = try XCTUnwrap(arg["type"] as? String)
                switch type {
                case "address": return .address(try EthereumAddress(string: XCTUnwrap(arg["value"] as? String)))
                case "uint256": return .uint(try XCTUnwrap(BigUInt(XCTUnwrap(arg["value"] as? String))))
                case "bytes32": return .bytes32(try HashiBridgeFixture.hex(arg["value"]))
                case "uint8[]": return .uint8Array(try XCTUnwrap(arg["value"] as? [String]).map { try XCTUnwrap(UInt8($0)) })
                case "bytes32[]": return .bytes32Array(try XCTUnwrap(arg["value"] as? [String]).map { try EthereumHex.data($0, length: 32) })
                default: throw XCTSkip("unexpected type \(type)")
                }
            }
            let input = try EthereumABI.encodeCall(function, values)
            XCTAssertEqual(input, try HashiBridgeFixture.hex(item["input"]), item["label"] as? String ?? "")
            XCTAssertEqual(EthereumHex.string(input.prefix(4)), item["selector"] as? String)
        }
        // The selectors the app calls are these exact signatures.
        XCTAssertEqual(EthereumHex.string(try EthereumABI.selector(HashiBridgeABI.receiveByEthereumAssetAddress)), "0x135f14e2")
        XCTAssertEqual(EthereumHex.string(try EthereumABI.selector(HashiBridgeABI.receiveBySidechainAssetId)), "0x75273ece")
        XCTAssertEqual(EthereumHex.string(try EthereumABI.selector(HashiBridgeABI.mintTokensByPeers)), "0x78749620")
        XCTAssertEqual(EthereumHex.string(try EthereumABI.selector(HashiBridgeABI.sendERC20ToSidechain)), "0x03ef9d1f")
    }

    /// The two approved mainnet requests: parsed from the RPC (byte-array r/s,
    /// v 0/1), bound to their transfers and turned into the exact claim calldata.
    func testApprovedRequestsBecomeExactClaims() throws {
        let claims = try XCTUnwrap(eth["approvedRequestToClaim"] as? [[String: Any]])
        XCTAssertEqual(claims.count, 2)
        let assets: [String: String] = [
            "0xb30918ae8c36f2e0bcbb7209e8442f0145f8b9e9bb829d2c6cba8dfdc9572761": "0x0200050000000000000000000000000000000000000000000000000000000000",
            "0xaeb31d2f7bf1eb4665a287c9f0d122ad6877207fd611f34b5e39343f6ff5654e": "0x00513be65493a7fc3e2128d4230061a530acf40478a4affa20bbba27a310673e"
        ]
        for claim in claims {
            let requestHash = try XCTUnwrap(claim["requestHash"] as? String)
            let rows = try HashiBridgeParser.approvedRequests(try HashiBridgeFixture.json(XCTUnwrap(claim["rpcResponse"])))
            let request = try XCTUnwrap(rows.first)
            XCTAssertEqual(rows.count, 1)
            XCTAssertEqual(request.signatures.map(\.vValue), try XCTUnwrap(claim["vFromRpc"] as? [Int]).map(UInt8.init))
            XCTAssertEqual(request.signatures.map(\.contractV), try XCTUnwrap(claim["vForContract"] as? [Int]).map(UInt8.init))
            XCTAssertEqual(request.signatures.map { EthereumHex.string($0.rValue) }, claim["r"] as? [String])
            XCTAssertEqual(request.signatures.map { EthereumHex.string($0.sValue) }, claim["s"] as? [String])
            XCTAssertEqual(String(request.amount), claim["amount"] as? String)
            let plan = try HashiBridgeClaimRule.plan(for: request, expecting: .init(
                requestHash: try EthereumHex.data(requestHash, length: 32),
                assetId: try EthereumHex.data(XCTUnwrap(assets[requestHash]), length: 32),
                registeredToken: nil, ethereumAmount: try XCTUnwrap(BigUInt(XCTUnwrap(claim["amount"] as? String))),
                recipient: request.to))
            XCTAssertEqual(plan.method.rawValue, claim["function"] as? String)
            XCTAssertEqual(plan.contract, HashiBridgeContract.bridge)
            XCTAssertEqual(plan.calldata, try HashiBridgeFixture.hex(claim["calldata"]))
            XCTAssertNotEqual(plan.contract, HashiBridgeContract.legacyXorMaster)
        }
    }

    // MARK: EIP-1559

    func testEIP1559SigningMatchesEthers() throws {
        let cases = try XCTUnwrap(eth["eip1559"] as? [[String: Any]])
        XCTAssertEqual(cases.count, 3)
        for item in cases {
            let transaction = try Self.transaction(item)
            XCTAssertEqual(transaction.unsignedSerialized, try HashiBridgeFixture.hex(item["unsignedSerialized"]))
            XCTAssertEqual(try transaction.signingHash(), try HashiBridgeFixture.hex(item["signingHash"]))
            let signed = try EthereumTransactionSigner.sign(transaction, privateKey: try HashiBridgeFixture.hex(item["privateKey"]),
                                                            expectedSigner: try EthereumAddress(string: XCTUnwrap(item["from"] as? String)))
            let signature = try XCTUnwrap(item["signature"] as? [String: Any])
            XCTAssertEqual(EthereumHex.string(signed.signature.rValue), signature["r"] as? String)
            XCTAssertEqual(EthereumHex.string(signed.signature.sValue), signature["s"] as? String)
            XCTAssertEqual(Int(signed.signature.yParity), signature["yParity"] as? Int)
            XCTAssertEqual(signed.raw, try HashiBridgeFixture.hex(item["rawSigned"]))
            XCTAssertEqual(signed.hash, try HashiBridgeFixture.hex(item["txHash"]))
            // A different expected signer is refused.
            XCTAssertThrowsError(try EthereumTransactionSigner.sign(transaction, privateKey: try HashiBridgeFixture.hex(item["privateKey"]),
                                                                    expectedSigner: HashiBridgeContract.bridge))
            // The raw transaction reads back for a same-nonce speed-up.
            let fields = try HashiBridgeRawTransaction.decode(signed.raw)
            XCTAssertEqual(fields.nonce, transaction.nonce)
            XCTAssertEqual(fields.data, transaction.data)
            XCTAssertEqual(fields.to, transaction.to)
            XCTAssertEqual(fields.maxFeePerGas, transaction.maxFeePerGas)
            XCTAssertEqual(fields.value, transaction.value)
        }
    }

    static func transaction(_ item: [String: Any]) throws -> EthereumEIP1559Transaction {
        func number(_ key: String) throws -> BigUInt {
            if let value = item[key] as? Int { return BigUInt(value) }
            return try XCTUnwrap(BigUInt(XCTUnwrap(item[key] as? String)))
        }
        return EthereumEIP1559Transaction(chainId: try number("chainId"), nonce: try number("nonce"),
                                          maxPriorityFeePerGas: try number("maxPriorityFeePerGas"), maxFeePerGas: try number("maxFeePerGas"),
                                          gasLimit: try number("gasLimit"), to: try EthereumAddress(string: XCTUnwrap(item["to"] as? String)),
                                          value: try number("value"), data: try HashiBridgeFixture.hex(item["data"]))
    }

    /// The in-app signer: phrase → key at signing time → the vector's bytes.
    func testEthereumKeysSignTheVectorTransaction() throws {
        let item = try XCTUnwrap((eth["eip1559"] as? [[String: Any]])?.first)
        let account = AccountItem(address: "cnSBot6vTtpckdo7HQhjk2hiAAKfDJX34DZsyLVs7B5Y2Gv6T", cryptoType: .sr25519, networkType: 69,
                                  username: "test", publicKeyData: Data(repeating: 1, count: 32),
                                  settings: AccountSettings(visibleAssetIds: [], orderedAssetIds: []), order: 0, isSelected: true)
        let settings = InMemorySettingsManager()
        let keys = HashiBridgeEthereumKeys(settings: settings, phraseOverride: { _ in
            "abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon about"
        })
        XCTAssertEqual(try keys.address(for: account)?.checksummed, item["from"] as? String)
        XCTAssertEqual(settings.string(for: HashiBridgeEthereumKeys.cacheKey(for: account.address)), item["from"] as? String)
        let signed = try keys.sign(try Self.transaction(item), account: account,
                                   expectedSigner: try EthereumAddress(string: XCTUnwrap(item["from"] as? String)))
        XCTAssertEqual(signed.raw, try HashiBridgeFixture.hex(item["rawSigned"]))
        XCTAssertThrowsError(try keys.sign(try Self.transaction(item), account: account, expectedSigner: HashiBridgeContract.bridge))
        // No phrase: no Ethereum account.
        let seedOnly = HashiBridgeEthereumKeys(settings: InMemorySettingsManager(), phraseOverride: { _ in nil })
        XCTAssertNil(try seedOnly.address(for: account))
    }

    // MARK: SORA

    func testTransferToSidechainCallBytes() throws {
        let factory = try HashiBridgeFixture.spec142Factory()
        let call = try XCTUnwrap(sora["transferToSidechain"] as? [String: Any])
        let examples = try XCTUnwrap(call["examples"] as? [[String: Any]])
        XCTAssertEqual(examples.count, 3)
        for example in examples {
            let runtimeCall = RuntimeCall.ethBridgeTransferToSidechain(
                assetId: try XCTUnwrap(example["assetId"] as? String),
                to: try EthereumAddress(string: XCTUnwrap(example["to"] as? String)),
                amount: try XCTUnwrap(BigUInt(XCTUnwrap(example["amount"] as? String))))
            let encoder = factory.createEncoder()
            try encoder.append(runtimeCall, ofType: GenericType.call.name)
            XCTAssertEqual(try encoder.encode(), try HashiBridgeFixture.hex(example["callHex"]))
        }
        let pin = Sora2CallTable.Pin(pallet: HashiBridgeContract.palletName, call: HashiBridgeContract.transferCallName, shape: "")
        print("HashiShape spec142 \(String(describing: try Sora2CallTable.shape(of: pin, factory: factory)))")
        XCTAssertEqual(factory.metadata.getModuleIndex(HashiBridgeContract.palletName), 31)
        XCTAssertEqual(try factory.metadata.getCallIndex(in: HashiBridgeContract.palletName, callName: HashiBridgeContract.transferCallName), 3)
    }

    func testStorageKeysAndValues() throws {
        let storage = try XCTUnwrap(sora["storage"] as? [String: [String: Any]])
        let statuses = try XCTUnwrap(storage["requestStatuses"])
        let args = try XCTUnwrap(statuses["exampleArgs"] as? [Any])
        let hash = try HashiBridgeFixture.hex(args[1])
        XCTAssertEqual(HashiBridgeContract.requestStatusKey(requestHash: hash), try HashiBridgeFixture.hex(statuses["exampleKey"]))
        XCTAssertEqual(try HashiBridgeRequestStatus.decodeStorage(statuses["exampleValueHex"] as? String), .approvalsReady)
        XCTAssertEqual(HashiBridgeContract.bridgeStatusKey, try HashiBridgeFixture.hex(storage["bridgeStatuses"]?["key"]))
        XCTAssertEqual(HashiBridgeContract.bridgeContractAddressKey, try HashiBridgeFixture.hex(storage["bridgeContractAddress"]?["key"]))
        XCTAssertEqual(HashiBridgeContract.valMasterContractAddressKey, try HashiBridgeFixture.hex(storage["valMasterContractAddress"]?["key"]))
        XCTAssertEqual(HashiBridgeContract.legacyRecoveryHaltKey, storage["recoveryBridgeHaltKey"]?["keyHex"] as? String)
        XCTAssertEqual(HashiBridgeContract.guardianHaltKey, storage["guardianHaltKey"]?["keyHex"] as? String)
        XCTAssertNoThrow(try HashiBridgeAvailabilityRule.verifyContractPins(
            bridgeContract: storage["bridgeContractAddress"]?["valueHex"] as? String,
            valMasterContract: storage["valMasterContractAddress"]?["valueHex"] as? String))
        // The decommissioned XOR master is not a valid VAL master.
        XCTAssertThrowsError(try HashiBridgeAvailabilityRule.verifyContractPins(
            bridgeContract: storage["bridgeContractAddress"]?["valueHex"] as? String,
            valMasterContract: storage["xorMasterContractAddress"]?["valueHex"] as? String))
        XCTAssertThrowsError(try HashiBridgeAvailabilityRule.verifyContractPins(bridgeContract: nil, valMasterContract: nil))
        // Every request status decodes from its discriminant.
        XCTAssertEqual(try HashiBridgeRequestStatus.decodeStorage("0x00"), .pending)
        XCTAssertEqual(try HashiBridgeRequestStatus.decodeStorage("0x01"), .frozen)
        XCTAssertEqual(try HashiBridgeRequestStatus.decodeStorage("0x04"), .done)
        XCTAssertEqual(try HashiBridgeRequestStatus.decodeStorage("0x03000000"), .failed)
        XCTAssertEqual(try HashiBridgeRequestStatus.decodeStorage("0x05000000"), .broken)
        XCTAssertNil(try HashiBridgeRequestStatus.decodeStorage(nil))
        XCTAssertThrowsError(try HashiBridgeRequestStatus.decodeStorage("0x06"))
        XCTAssertThrowsError(try HashiBridgeRequestStatus.decodeStorage("0x0200"))
    }

    /// `bridgeProxy.lockedAssets({EVMLegacy: 0}, ETH)` exactly as the live node lists it (2026-11-24).
    func testLockedAssetsKey() throws {
        let eth = try EthereumHex.data("0x0200070000000000000000000000000000000000000000000000000000000000", length: 32)
        let expected = "0x" + "148ea4e4c47f737f97b4a6d3b61726f9" + "0200000000" + "0c83170ff27db98d8f09f1b84e01cab9"
            + "0200070000000000000000000000000000000000000000000000000000000000"
        let prefix = Data("BridgeProxy".utf8).twox128() + Data("LockedAssets".utf8).twox128()
        XCTAssertEqual(try HashiBridgeContract.lockedAssetsKey(assetId: eth), prefix + (try EthereumHex.data(expected)))
        let proxy = try XCTUnwrap(sora["bridgeProxy"] as? [String: Any])
        XCTAssertEqual((proxy["liveAtGeneration"] as? [String: String])?["ETH"], "423092632580004473104")
    }

    func testRPCResponses() throws {
        let rpc = try XCTUnwrap(sora["rpc"] as? [String: Any])
        let registered = try XCTUnwrap(rpc["getRegisteredAssets"] as? [String: Any])
        let rows = try HashiBridgeParser.registeredAssets(try HashiBridgeFixture.json(["Ok": XCTUnwrap(registered["sampleRows"])]))
        XCTAssertEqual(rows.count, 5)
        XCTAssertEqual(rows[0].kind, .sidechain)
        XCTAssertEqual(rows[0].registryToken?.checksummed, "0xdAC17F958D2ee523a2206206994597C13D831ec7")
        XCTAssertEqual(rows[0].registryDecimals, 6)
        XCTAssertEqual(rows[1].kind, .thischain)
        XCTAssertNil(rows[1].registryToken)
        XCTAssertEqual(rows[2].kind, .sidechainOwned)
        XCTAssertTrue(rows[2].isVal)
        XCTAssertThrowsError(try HashiBridgeParser.registeredAssets(try HashiBridgeFixture.json(["Err": "x"])))
        XCTAssertThrowsError(try HashiBridgeParser.registeredAssets(try HashiBridgeFixture.json(["Ok": [["Sidechain", ["0x01", 18], NSNull()]]])))

        let approved = try XCTUnwrap(rpc["getApprovedRequests"] as? [[String: Any]])
        for item in approved {
            let parsed = try HashiBridgeParser.approvedRequests(try HashiBridgeFixture.json(XCTUnwrap(item["response"])))
            XCTAssertEqual(parsed.count, 1)
            XCTAssertEqual(parsed.first?.networkId, 0)
            XCTAssertEqual(parsed.first?.signatures.count, 3)
        }
        let requests = try XCTUnwrap(rpc["getRequests"] as? [String: Any])
        let parsed = try HashiBridgeParser.requests(try HashiBridgeFixture.json(XCTUnwrap(requests["response"])))
        XCTAssertEqual(parsed, [HashiBridgeRequestRow(isIncoming: false, status: .approvalsReady)])
    }

    func testSoraAccountToBytes32() throws {
        let cases = try XCTUnwrap(sora["soraAccountToBytes32"] as? [[String: String]])
        XCTAssertEqual(cases.count, 2)
        for item in cases {
            let accountId = try SS58AddressFactory().accountId(fromAddress: XCTUnwrap(item["address"]), type: 69)
            XCTAssertEqual(EthereumHex.string(accountId), item["bytes32"])
        }
    }

    func testDenominationIsTenToThe38() throws {
        let denomination = try XCTUnwrap(sora["denomination"] as? [String: Any])
        let denominator = try XCTUnwrap(BigUInt(XCTUnwrap(denomination["denominatorRaw"] as? String)))
        XCTAssertEqual(denominator, BigUInt(10).power(38))
        XCTAssertEqual(HashiBridgeAmountRule.denominationFactor(assetId: HashiBridgeContract.tbcdAssetId, denominator: denominator),
                       BigUInt(10).power(38))
        XCTAssertEqual(HashiBridgeAmountRule.denominationFactor(assetId: HashiBridgeContract.xorAssetId, denominator: denominator), 1)
        XCTAssertEqual(denomination["legacyEthereumXorDecommissioned"] as? Bool, true)
    }

    // MARK: Availability (amendment A)

    func testRecoveryCompletionCases() throws {
        let section = try XCTUnwrap(sora["recoveryCompletion"] as? [String: Any])
        let cases = try XCTUnwrap(section["cases"] as? [[String: Any]])
        XCTAssertGreaterThanOrEqual(cases.count, 9)
        for item in cases {
            let values = try XCTUnwrap(item["values"] as? [String: Any])
            var recovery: [String: Data] = [:]
            for name in HashiBridgeRecoveryRule.allKeys {
                if let hex = values[":sora-nexus:recovery:\(name):v1"] as? String { recovery[name] = try EthereumHex.data(hex) }
            }
            let outcome = HashiBridgeRecoveryRule.evaluate { recovery[$0] }
            let expect = try XCTUnwrap(item["expect"] as? String)
            switch expect {
            case "complete": XCTAssertEqual(outcome, .complete(chunks: 983), item["name"] as? String ?? "")
            case let text where text.hasPrefix("none"): XCTAssertEqual(outcome, .noRecovery, item["name"] as? String ?? "")
            default: XCTAssertEqual(outcome, .incomplete, item["name"] as? String ?? "")
            }
        }
    }

    func testLastOperatorReportMeansDown() throws {
        let section = try XCTUnwrap(sora["operatorSignerReport"] as? [String: Any])
        XCTAssertEqual(section["configUrl"] as? String, HashiBridgeContract.operatorReportURL?.absoluteString)
        XCTAssertEqual(section["key"] as? String, HashiBridgeContract.operatorReportKey)
        XCTAssertEqual(section["maxAgeSeconds"] as? Int, Int(HashiBridgeContract.operatorReportMaximumAge))
        let seen = try XCTUnwrap((section["lastOperatorReportSeen"] as? [String: Any])?["value"])
        let report = try JSONDecoder().decode(HashiBridgeSignerReport.self, from: JSONSerialization.data(withJSONObject: seen))
        let reportedAt = try XCTUnwrap(ISO8601DateFormatter().date(from: report.reportedAt))
        XCTAssertEqual(HashiBridgeSignerReportRule.requiredSignatures(peers: 3, pendingPeer: false), 3)
        XCTAssertEqual(HashiBridgeSignerReportRule.verdict(report: report, peers: 3, pendingPeer: false,
                                                           now: reportedAt.addingTimeInterval(600)), .signersDown)
        XCTAssertEqual(HashiBridgeSignerReportRule.verdict(report: report, peers: 3, pendingPeer: false,
                                                           now: reportedAt.addingTimeInterval(7200)), .signersUnverified)
        // The config as it is today has no report: unverified.
        let config = try JSONSerialization.data(withJSONObject: ["soracard": true])
        XCTAssertNil(try HashiBridgeSignerReportRule.parse(configJSON: config))
        XCTAssertEqual(HashiBridgeSignerReportRule.verdict(report: nil, peers: 3, pendingPeer: false, now: Date()), .signersUnverified)
    }
}

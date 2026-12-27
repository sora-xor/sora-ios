import CoreData
import XCTest
import Foundation
import SSFUtils
import SSFStorageQueryKitFixed
import RobinHood
@testable import SoraPassport

class ApplicationConfigTests: XCTestCase {

    override func setUp() {
        // Put setup code here. This method is called before the invocation of each test method in the class.
    }

    override func tearDown() {
        // Put teardown code here. This method is called after the invocation of each test method in the class.
    }

    func testConfigurationIntegrity() {
        XCTAssertNotNil(ApplicationConfig(configName: "Dev"))
        XCTAssertNotNil(ApplicationConfig(configName: "Release"))
        XCTAssertNotNil(ApplicationConfig(configName: "Test"))
        XCTAssertNotNil(ApplicationConfig(configName: "Staging"))
        XCTAssertNotNil(ApplicationConfig.shared)

        XCTAssertNoThrow(ApplicationConfig.shared.termsURL)
        XCTAssertNoThrow(ApplicationConfig.shared.version)
    }

    func testSoraNetworkEndpoints() {
        XCTAssertEqual(ApplicationConfig.shared.polkaswapIndexerURL.absoluteString, "https://pi.soramitsu.io/graphql")
        XCTAssertEqual(ApplicationConfig.shared.subqueryUrl, ApplicationConfig.shared.polkaswapIndexerURL)

        let nodes = ApplicationConfig.shared.defaultChainNodes
        XCTAssertEqual(Set(nodes.map { $0.url.absoluteString }),
                       ["wss://mof2.sora.org"])
        XCTAssertTrue(nodes.allSatisfy { $0.apikey == nil && $0.url.scheme == "wss" })
    }

    func testRemoteConfigFallsBackFromInvalidURLs() {
        let fallback = ApplicationConfig.shared.polkaswapIndexerURL
        let config = RemoteConfig(
            polkaswapIndexerUrlString: "://not-a-valid-url",
            typesUrlString: "://not-a-valid-types-url",
            defaultNodes: []
        )

        XCTAssertEqual(config.polkaswapIndexerURL, fallback)
        XCTAssertEqual(config.subqueryURL, fallback)
        XCTAssertNil(config.typesURL)
        XCTAssertTrue(config.defaultNodes.isEmpty)
    }

    func testAppConfigExplorerURLsUseSorametrics() throws {
        let plistURL = try XCTUnwrap(Bundle.main.url(forResource: "appConfig", withExtension: "plist"))
        let data = try Data(contentsOf: plistURL)
        let plist = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        let strings = collectStrings(from: plist)
        let sorametricsURLs = strings.filter {
            $0 == "https://sorametrics.org/sorav2?tab=extrinsics&q={transaction}"
        }

        XCTAssertEqual(sorametricsURLs.count, 4)
        XCTAssertFalse(strings.contains { $0.contains("subscan") })
    }

    func testCocoaPodsArtifactsAreRemovedFromProject() throws {
        let root = RepositoryFixtures.root
        let fileManager = FileManager.default

        XCTAssertFalse(fileManager.fileExists(atPath: root.appendingPathComponent("Podfile").path))
        XCTAssertFalse(fileManager.fileExists(atPath: root.appendingPathComponent("Podfile.lock").path))
        XCTAssertFalse(fileManager.fileExists(atPath: root.appendingPathComponent("Pods").path))
        XCTAssertFalse(fileManager.fileExists(atPath: root.appendingPathComponent("SoraPassport.xcworkspace").path))

        let projectFile = root.appendingPathComponent("SoraPassport.xcodeproj/project.pbxproj")
        let project = try String(contentsOf: projectFile)
        XCTAssertFalse(project.contains("PODS_ROOT"))
        XCTAssertFalse(project.contains("[CP]"))
        XCTAssertFalse(project.contains("Pods-"))
        XCTAssertFalse(project.contains("pod install"))
    }

    func testUnusedFirebaseMessagingIsNotLinked() throws {
        // Nothing receives push: no push entitlement and no remote-notification
        // background mode, so FirebaseMessaging had nothing to do but fetch an
        // FCM token at launch.
        let root = RepositoryFixtures.root
        let entitlements = try String(contentsOf: root.appendingPathComponent("SoraPassport/SoraPassport.entitlements"))
        XCTAssertFalse(entitlements.contains("aps-environment"))
        let backgroundModes = Bundle.main.object(forInfoDictionaryKey: "UIBackgroundModes") as? [String] ?? []
        XCTAssertFalse(backgroundModes.contains("remote-notification"))

        let project = try String(contentsOf: root.appendingPathComponent("SoraPassport.xcodeproj/project.pbxproj"))
        XCTAssertFalse(project.contains("FirebaseMessaging"))
        XCTAssertNil(NSClassFromString("FIRMessaging"), "The app links no FirebaseMessaging code")
        XCTAssertNil(Bundle.main.url(forResource: "Firebase_FirebaseMessaging", withExtension: "bundle"))
    }

    func testNoClosedSourceSDKIsLinked() throws {
        // Firebase Analytics ships Google's closed GoogleAppMeasurement binary,
        // and Crashlytics needs Google's closed symbol-upload tool, so the app
        // uses neither. Crash reports come from Apple (Xcode Organizer).
        let root = RepositoryFixtures.root
        let project = try String(contentsOf: root.appendingPathComponent("SoraPassport.xcodeproj/project.pbxproj"))
        XCTAssertFalse(project.contains("firebase-ios-sdk"))
        XCTAssertFalse(project.contains("productName = Firebase"))
        let resolved = try String(contentsOf: root.appendingPathComponent(
            "SoraPassport.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"))
        for closed in ["googleappmeasurement", "google-ads-on-device-conversion-ios-sdk", "firebase-ios-sdk"] {
            XCTAssertFalse(resolved.contains("\"\(closed)\""), closed)
        }
        for name in ["FIRApp", "FIRAnalytics", "FIRCrashlytics", "APMMeasurement", "MPQRParser"] {
            XCTAssertNil(NSClassFromString(name), name)
        }
        XCTAssertNil(Bundle.main.object(forInfoDictionaryKey: "FIREBASE_ANALYTICS_COLLECTION_ENABLED"))
        XCTAssertNil(Bundle.main.url(forResource: "GoogleService-Info", withExtension: "plist"))
    }

    func testNodeFailoverTriesEveryCandidateBeforeOneOutageAlert() throws {
        let mainnet = configuredChain(custom: [additionalNode])
        let nodes = SoraNodeConnectionPolicy.candidates(for: mainnet)
        XCTAssertEqual(nodes.map { $0.url.absoluteString }, ["wss://mof2.sora.org", additionalNode.url.absoluteString])
        var failover = NodeConnectionFailover()
        let first = failover.failed(url: nodes[0].url, candidates: nodes)
        XCTAssertEqual(first.nextNode, nodes[1])
        XCTAssertFalse(first.shouldPresentUnavailable)
        let exhausted = failover.failed(url: nodes[1].url, candidates: nodes)
        XCTAssertEqual(exhausted.nextNode, nodes[0])
        XCTAssertTrue(exhausted.shouldPresentUnavailable)
        XCTAssertFalse(failover.failed(url: nodes[0].url, candidates: nodes).shouldPresentUnavailable)
        XCTAssertFalse(failover.failed(url: nodes[1].url, candidates: nodes).shouldPresentUnavailable)
        failover.connected()
        XCTAssertFalse(failover.failed(url: nodes[0].url, candidates: nodes).shouldPresentUnavailable)
        XCTAssertTrue(failover.failed(url: nodes[1].url, candidates: nodes).shouldPresentUnavailable)

        var singleton = NodeConnectionFailover()
        XCTAssertTrue(singleton.failed(url: nodes[0].url, candidates: [nodes[0]]).shouldPresentUnavailable)
        XCTAssertNil(singleton.failed(url: nodes[0].url, candidates: [nodes[0]]).nextNode)
        XCTAssertFalse(singleton.failed(url: nodes[0].url, candidates: []).shouldPresentUnavailable)
        XCTAssertNil(mainnet.selectedNode)
        let custom = ChainNodeModel(url: URL(string: "wss://custom.example")!, name: "User node", apikey: nil)
        let selected = configuredChain(selected: custom, custom: [custom])
        XCTAssertEqual(SoraNodeConnectionPolicy.candidates(for: selected).first, custom)
        let otherChain = configuredChain(chainId: "other-genesis", selected: custom, custom: [custom])
        XCTAssertEqual(SoraNodeConnectionPolicy.candidates(for: otherChain), [custom])
        XCTAssertTrue(SoraNodeConnectionPolicy.candidates(for: configuredChain(chainId: "other-genesis")).isEmpty)
        XCTAssertTrue(SoraNodeConnectionPolicy.candidates(for: configuredChain(prefix: 42)).isEmpty)
    }

    func testConnectionPoolPreservesActiveFallbackUntilUserChangesPreference() throws {
        let factory = NodeTestConnectionFactory()
        let pool = ConnectionPool(connectionFactory: factory)
        let chain = configuredChain(custom: [additionalNode])
        let first = try pool.setupConnection(for: chain)
        XCTAssertEqual(first.url, SoraNodeConnectionPolicy.bundledMainnetNodes[0].url)
        // The same subscribed engine has moved temporarily to its fallback.
        first.reconnect(url: additionalNode.url)
        XCTAssertTrue(first === (try pool.setupConnection(for: chain)))
        XCTAssertEqual(factory.createdURLs.count, 1)
        XCTAssertNil(chain.selectedNode)

        let custom = ChainNodeModel(url: URL(string: "wss://custom.example")!, name: "User node", apikey: nil)
        let explicitlyChanged = configuredChain(selected: custom, custom: [custom])
        let second = try pool.setupConnection(for: explicitlyChanged)
        XCTAssertTrue(first === second)
        XCTAssertEqual(second.url, custom.url)
        let recording = try XCTUnwrap(second as? NodeTestConnection)
        XCTAssertEqual(Array(recording.operations.suffix(3)), ["disconnect", "reconnect", "connect"])
        XCTAssertEqual(factory.createdURLs.count, 1)
        XCTAssertEqual(explicitlyChanged.selectedNode, custom)
        let ignored = try pool.setupConnection(for: chain, ignoredUrl: SoraNodeConnectionPolicy.bundledMainnetNodes[0].url)
        XCTAssertEqual(ignored.url, additionalNode.url)
        XCTAssertThrowsError(try pool.setupConnection(for: configuredChain(chainId: "other-genesis")))
    }

    func testLogRedactionDropsCredentialsQueryFragmentAndPath() {
        XCTAssertEqual(Logger.redacted(URL(string: "wss://alice:s3cret@node.example.com/ws")), "wss://node.example.com")
        XCTAssertEqual(Logger.redacted(URL(string: "https://alice@sora.org")), "https://sora.org")
        XCTAssertEqual(Logger.redacted(URL(string: "wss://node.example.com/ws?apikey=0123456789abcdef")), "wss://node.example.com")
        XCTAssertEqual(Logger.redacted(URL(string: "https://app.sora.org/#/send?to=cnTQ1kbv&amount=10")), "https://app.sora.org")
        XCTAssertEqual(Logger.redacted(URL(string: "https://sora.org/join/12345678")), "https://sora.org")
    }

    func testLogRedactionKeepsPortAndIPv6Host() {
        XCTAssertEqual(Logger.redacted(URL(string: "wss://node.example.com:9944/ws")), "wss://node.example.com:9944")
        XCTAssertEqual(Logger.redacted(URL(string: "ws://user:pass@10.0.0.2:9944/?token=t#frag")), "ws://10.0.0.2:9944")
        XCTAssertEqual(Logger.redacted(URL(string: "ws://[::1]:9944/rpc?apikey=k")), "ws://[::1]:9944")
        XCTAssertEqual(Logger.redacted(URL(string: "wss://[2001:db8::1]/ws#seed")), "wss://[2001:db8::1]")
    }

    func testLogRedactionOfMissingOrInvalidURL() {
        XCTAssertEqual(Logger.redacted(nil), "<redacted>")
        XCTAssertEqual(Logger.redacted(URL(string: "")), "<redacted>")
        // A URL without a scheme or a host keeps nothing.
        XCTAssertEqual(Logger.redacted(URL(string: "join/12345678?seed=abandon")), "<redacted>")
        XCTAssertEqual(Logger.redacted(URL(string: "mailto:alice@example.com")), "<redacted>")
        XCTAssertEqual(Logger.redacted(URL(string: "file:///var/mobile/wallet.json")), "<redacted>")
    }

    func testReleaseBuildsLogWarningsAndErrorsOnly() {
        // The test bundle has no F_* flags; the host app's configuration
        // name tells which flags the app's logger was built with.
        let levels = Logger.shared.log.destinations.map(\.minLevel)
        let configuration = Bundle.main.object(forInfoDictionaryKey: "AppConfigName") as? String
        if configuration == "Release" {
            XCTAssertEqual(levels, [.warning], "Release logs carry no info, debug or verbose messages")
        } else if configuration == "Dev" {
            XCTAssertEqual(levels, [.verbose])
        } else {
            XCTAssertEqual(levels, [.info])
        }
    }

    func testChainSyncKeepsNodesAndSavedChoiceWithoutRemoteWhitelist() throws {
        let repository = NodeTestRepository()
        let requestedWhitelist = expectation(description: "Optional whitelist starts after local chain is saved")
        let releaseWhitelist = DispatchSemaphore(value: 0)
        let fetchFactory = NodeTestDataFactory {
            XCTAssertEqual(repository.snapshot.count, 1)
            XCTAssertGreaterThanOrEqual(repository.snapshot.first?.nodes.count ?? 0, 1)
            requestedWhitelist.fulfill()
            return ClosureOperation {
                _ = releaseWhitelist.wait(timeout: .now() + 5)
                throw NSError(domain: "SyntheticOfflineWhitelist", code: 1)
            }
        }
        let queue = OperationQueue()
        let whitelistDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: whitelistDirectory) }
        let whitelistStore = AssetWhitelistStore(directory: whitelistDirectory, bundledURL: R.file.whitelistJson())
        let service = ChainSyncService(
            typesUrl: nil, assetsUrl: URL(string: "https://metadata.invalid/whitelist"),
            dataFetchFactory: fetchFactory, repository: AnyDataProviderRepository(repository),
            eventCenter: EventCenter(), operationQueue: queue, whitelistStore: whitelistStore
        )
        service.syncUp()
        wait(for: [requestedWhitelist], timeout: 3)
        releaseWhitelist.signal()
        queue.waitUntilAllOperationsAreFinished()
        XCTAssertEqual(repository.snapshot.count, 1)

        let custom = ChainNodeModel(url: URL(string: "wss://custom.example")!, name: "User node", apikey: nil)
        let local = configuredChain(selected: custom, custom: [custom])
        local.assets = [ChainAssetModel(assetId: AssetInfo.xor.assetId, type: .normal, asset: .xor, chain: local)]
        // Without the remote whitelist the bundled list (or, if even that is
        // unreadable, the predefined assets) decides; XOR stays listed.
        XCTAssertNil(AssetWhitelist.decode(Data("invalid metadata".utf8), source: .remote))
        for unavailableWhitelist in [whitelistStore.current(), AssetWhitelist.empty] {
            let synced = ChainSyncService.preparedChain(
                chainId: local.chainId, addressPrefix: 69, name: "SORA", nodes: [],
                typesURL: nil, local: local, assets: [], whitelist: unavailableWhitelist
            )
            XCTAssertEqual(synced.selectedNode, custom)
            XCTAssertEqual(synced.customNodes, [custom])
            XCTAssertEqual(Set(synced.nodes.map { $0.url }), Set(SoraNodeConnectionPolicy.bundledMainnetNodes.map { $0.url }))
            XCTAssertEqual(synced.assets.map { $0.assetId }, [AssetInfo.xor.assetId])
            XCTAssertTrue(synced.assets.allSatisfy { $0.chain === synced })
            XCTAssertEqual(local.selectedNode, custom)
            XCTAssertEqual(local.customNodes, [custom])
        }
        let cold = ChainSyncService.preparedChain(
            chainId: local.chainId, addressPrefix: 69, name: "SORA", nodes: [],
            typesURL: nil, local: nil, assets: [.xor], whitelist: .empty
        )
        XCTAssertEqual(cold.nodes.count, 1)
        XCTAssertEqual(cold.assets.count, 1)
        let different = ChainSyncService.preparedChain(
            chainId: "other-genesis", addressPrefix: 42, name: "Other", nodes: [],
            typesURL: nil, local: local, assets: [], whitelist: .empty
        )
        XCTAssertTrue(different.nodes.isEmpty)
        XCTAssertNil(different.selectedNode)
        XCTAssertNil(different.customNodes)

        // PI lists mof2 under another name. The store allows one node per
        // URL, so the chain keeps exactly one entry per URL, with the bundled
        // name. Other mainnet nodes from remote configuration are not kept.
        let renamedMof2 = ChainNodeModel(url: URL(string: "wss://mof2.sora.org")!, name: "Sora", apikey: nil)
        let extra = ChainNodeModel(url: URL(string: "wss://extra.sora.example")!, name: "Extra", apikey: nil)
        let merged = ChainSyncService.preparedChain(
            chainId: local.chainId, addressPrefix: 69, name: "SORA", nodes: [renamedMof2, extra],
            typesURL: nil, local: nil, assets: [.xor], whitelist: .empty
        )
        XCTAssertEqual(merged.nodes.count, 1)
        XCTAssertEqual(
            merged.nodes.first { $0.url == renamedMof2.url }?.name,
            "SORA Ministry of Finance 2"
        )
        XCTAssertFalse(merged.nodes.contains(extra))
    }

    /// Remote configuration is unsigned. On mainnet only the bundled nodes and
    /// nodes the user added are connected to, including after an earlier
    /// build saved a remote node or selected it.
    func testMainnetNeverConnectsToNodesFromRemoteConfiguration() throws {
        let remote = ChainNodeModel(url: URL(string: "wss://remote.sora.example")!, name: "Remote", apikey: nil)
        let saved = ChainModel(chainId: SoraNodeConnectionPolicy.mainnetGenesis, name: "SORA", nodes: [remote],
                               addressPrefix: 69, icon: nil, selectedNode: remote, customNodes: nil, iosMinAppVersion: nil)
        XCTAssertEqual(SoraNodeConnectionPolicy.candidates(for: saved).map(\.url),
                       SoraNodeConnectionPolicy.bundledMainnetNodes.map(\.url))
        let synced = ChainSyncService.preparedChain(
            chainId: saved.chainId, addressPrefix: 69, name: "SORA", nodes: [remote],
            typesURL: nil, local: saved, assets: [], whitelist: .empty
        )
        XCTAssertNil(synced.selectedNode, "A remote node that an earlier build selected is dropped")
        XCTAssertEqual(Set(synced.nodes.map(\.url)), Set(SoraNodeConnectionPolicy.bundledMainnetNodes.map(\.url)))
        let chosen = configuredChain(selected: remote, custom: [remote])
        XCTAssertEqual(SoraNodeConnectionPolicy.candidates(for: chosen).first, remote,
                       "A node the user added stays their choice")
        let testnet = ChainModel(chainId: "other-genesis", name: "Other", nodes: [remote], addressPrefix: 42,
                                 icon: nil, selectedNode: remote, customNodes: nil, iosMinAppVersion: nil)
        XCTAssertEqual(SoraNodeConnectionPolicy.candidates(for: testnet), [remote])
    }

    /// The signed amount is scaled by the asset's decimals. Predefined SORA2
    /// assets always use 18, whatever a node or a cache says.
    func testPredefinedAssetDecimalsCannotComeFromANode() throws {
        let predefined = [WalletAssetId.xor.rawValue, WalletAssetId.val.rawValue, WalletAssetId.pswap.rawValue,
                          WalletAssetId.xst.rawValue, WalletAssetId.xstusd.rawValue, WalletAssetId.tbcd.rawValue,
                          WalletAssetId.kusd.rawValue, WalletAssetId.eth, WalletAssetId.kxor]
        func nodeChange(_ id: String, precision: UInt8) throws -> StorageUpdateData.StorageUpdateChangeData {
            let encoder = ScaleEncoder()
            try "X".encode(scaleEncoder: encoder); try "X".encode(scaleEncoder: encoder)
            try precision.encode(scaleEncoder: encoder); try true.encode(scaleEncoder: encoder)
            let key = "0x" + String(repeating: "ab", count: 32) + id.dropFirst(2)
            return try XCTUnwrap(StorageUpdateData.StorageUpdateChangeData(
                change: [key, encoder.encode().toHex(includePrefix: true)]))
        }
        for id in predefined {
            let fromNode = AssetsInfoProvider.assetInfo(from: try nodeChange(id, precision: 6), chainId: "")
            XCTAssertEqual(fromNode?.precision, 18, id)
            let cached = try JSONDecoder().decode(AssetInfo.self, from: Data(
                #"{"symbol":"X","name":"X","asset_id":"\#(id.uppercased().replacingOccurrences(of: "0X", with: "0x"))","precision":"9"}"#.utf8))
            XCTAssertEqual(cached.precision, 18, id)
            XCTAssertNil(AssetsInfoProvider.assetInfo(from: try nodeChange(id, precision: 19), chainId: ""))
        }
        let other = "0x0003b1dbee890acfb1b3bc12d1bb3b4295f52755423f84d1751b2545cebf000b"
        XCTAssertEqual(AssetsInfoProvider.assetInfo(from: try nodeChange(other, precision: 6), chainId: "")?.precision, 6,
                       "Other assets keep their decimals")
        XCTAssertNil(AssetsInfoProvider.assetInfo(from: try nodeChange(other, precision: 19), chainId: ""),
                     "SORA2 cannot store more than 18 decimals, so the asset is left out")
        XCTAssertTrue(WalletAssetPrecision.isPossible(18))
        XCTAssertFalse(WalletAssetPrecision.isPossible(19))
        // A chain an earlier build saved with a node's decimals reads back pinned.
        let store = try ChainTestStore()
        defer { store.remove() }
        let saved = configuredChain()
        let val = AssetInfo(id: WalletAssetId.val.rawValue, symbol: "VAL", chainId: saved.chainId, precision: 6,
                            icon: nil, displayName: nil, visible: true)
        saved.assets = [ChainAssetModel(assetId: val.assetId, type: .normal, asset: val, chain: saved)]
        try store.save(saved)
        XCTAssertEqual(try store.stored().assets.first?.asset?.precision, 18)
    }

    /// Node rows have a store-wide unique URL. Chains saved by older releases
    /// (a custom node at a URL 3.9.0 bundles, a selected node under PI's
    /// name) must save again without a constraint conflict, and the next sync
    /// must see no change.
    @MainActor
    func testChainSyncPropagatesLookupFailuresWithoutInsertingReplacementRows() throws {
        let store = try ChainTestStore()
        defer { store.remove() }
        let node = try XCTUnwrap(SoraNodeConnectionPolicy.bundledMainnetNodes.first)
        let chain = store.legacyChain(nodes: [node], selected: node, custom: nil)
        let url = try XCTUnwrap(Bundle.main.url(forResource: "SubstrateDataModel", withExtension: "momd"))
        let model = try XCTUnwrap(NSManagedObjectModel(contentsOf: url))

        for name in ["CDAssetInfo", "CDChainNode"] {
            let coordinator = FailingChainLookupCoordinator(managedObjectModel: model)
            coordinator.rejectedEntity = name
            try coordinator.addPersistentStore(ofType: NSInMemoryStoreType, configurationName: nil, at: nil)
            let context = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
            context.persistentStoreCoordinator = coordinator
            let entity = try CDChain(walletContext: context)
            XCTAssertThrowsError(try ChainModelMapper().populate(entity: entity, from: chain, using: context)) {
                XCTAssertEqual(($0 as? CocoaError)?.code, .fileReadUnknown, name)
            }
            XCTAssertFalse(context.insertedObjects.contains { $0.entity.name == name }, name)
        }
    }

    func testChainSyncDropsCompromisedCustomNodeFromOlderRelease() throws {
        let store = try ChainTestStore()
        defer { store.remove() }
        let piMof2 = ChainNodeModel(url: URL(string: "wss://mof2.sora.org")!, name: "Sora", apikey: nil)
        let bundledMof2 = SoraNodeConnectionPolicy.bundledMainnetNodes[0]
        let customMof = ChainNodeModel(
            url: URL(string: "wss://ws.mof.sora.org")!, name: "My node", apikey: nil
        )

        // 3.8.6 saved PI's mof2 as "Sora" and selected it; PI did not list
        // ws.mof.sora.org, so the user added it as a custom node.
        try store.save(store.legacyChain(nodes: [piMof2], selected: piMof2, custom: [customMof]))

        let upgraded = store.sync(try store.stored(), piNodes: [piMof2])
        XCTAssertEqual(upgraded.nodes, [bundledMof2])
        XCTAssertTrue(upgraded.customNodes?.isEmpty ?? true)
        XCTAssertEqual(upgraded.selectedNode, bundledMof2)
        XCTAssertNoThrow(try store.save(upgraded))
        let afterUpgrade = try store.stored()
        XCTAssertEqual(store.nodeState(afterUpgrade), store.nodeState(upgraded))
        // The next sync finds no node change, so it does not rewrite the
        // chain and restart its connection.
        XCTAssertEqual(
            store.nodeState(store.sync(afterUpgrade, piNodes: [piMof2])),
            store.nodeState(afterUpgrade)
        )
    }

    /// An older release saved a selected node that was in neither list on its
    /// own row. When 3.9.0 bundles that URL, the row is reused.
    func testChainSyncReusesAStandaloneSelectedNodeRow() throws {
        let store = try ChainTestStore()
        defer { store.remove() }
        let piMof2 = additionalNode
        let bundledMof = SoraNodeConnectionPolicy.bundledMainnetNodes[0]
        let bundledMof2 = additionalNode
        let standalone = ChainNodeModel(url: bundledMof.url, name: "Old name", apikey: nil)

        try store.save(store.legacyChain(nodes: [piMof2], selected: standalone, custom: nil))

        let resynced = store.sync(try store.stored(), piNodes: [piMof2])
        // Mainnet keeps only its bundled nodes; the one PI listed is dropped.
        XCTAssertEqual(Set(resynced.nodes), [bundledMof])
        XCTAssertFalse(resynced.nodes.contains(bundledMof2))
        XCTAssertEqual(resynced.selectedNode, bundledMof)
        XCTAssertNoThrow(try store.save(resynced))
        let afterResync = try store.stored()
        XCTAssertEqual(store.nodeState(afterResync), store.nodeState(resynced))
        XCTAssertEqual(
            store.nodeState(store.sync(afterResync, piNodes: [piMof2])),
            store.nodeState(afterResync)
        )
    }

    func testChainSyncSavesOneNodePerURLWhenTheIndexerNamesABundledNodeDifferently() throws {
        // The Polkaswap indexer's mobile config names mof2 "Sora", while the
        // bundled list names it differently. A custom node at a bundled URL
        // stays the user's custom node and is not saved again as a default.
        let indexerNode = ChainNodeModel(url: URL(string: "wss://mof2.sora.org")!, name: "Sora", apikey: nil)
        let customCopy = ChainNodeModel(url: indexerNode.url, name: "My node", apikey: nil)
        let chain = ChainSyncService.preparedChain(
            chainId: SoraNodeConnectionPolicy.mainnetGenesis, addressPrefix: 69, name: "SORA",
            nodes: [indexerNode], typesURL: nil, local: configuredChain(custom: [customCopy]),
            assets: [], whitelist: .empty
        )

        XCTAssertTrue(chain.nodes.isEmpty)
        XCTAssertEqual(chain.customNodes, [customCopy])
        let saved = try XCTUnwrap(try savedChains([chain]).first)
        XCTAssertEqual(saved.nodes, chain.nodes)
        XCTAssertEqual(saved.customNodes, chain.customNodes)

        // A chain holding two entries for one URL used to fail every save on
        // CDChainNode.url's uniqueness constraint, which left the wallet
        // without a connection. The chain mapper now reuses the row that has
        // the URL, so such a chain saves with one row per URL.
        let duplicated = ChainModel(
            chainId: SoraNodeConnectionPolicy.mainnetGenesis, name: "SORA",
            nodes: Set(SoraNodeConnectionPolicy.bundledMainnetNodes + [indexerNode]), addressPrefix: 69,
            icon: nil, selectedNode: nil, customNodes: nil, iosMinAppVersion: nil
        )
        let savedDuplicate = try XCTUnwrap(try savedChains([duplicated]).first)
        XCTAssertEqual(Set(savedDuplicate.nodes.map(\.url)).count, savedDuplicate.nodes.count)
        XCTAssertEqual(
            Set(savedDuplicate.nodes.map(\.url)),
            Set(SoraNodeConnectionPolicy.bundledMainnetNodes.map(\.url))
        )
    }

    /// Uniqueness constraints are enforced by SQLite stores only.
    private final class TemporaryChainStore: SoraPassport.StorageFacadeProtocol {
        let databaseService: CoreDataServiceProtocol

        init(directory: URL) {
            let settings = CoreDataPersistentSettings(databaseDirectory: directory,
                                                      databaseName: "SubstrateDataModel.sqlite",
                                                      incompatibleModelStrategy: .removeStore)
            databaseService = CoreDataService(configuration: CoreDataServiceConfiguration(
                modelURL: Bundle.main.url(forResource: "SubstrateDataModel", withExtension: "momd")!,
                storageType: .persistent(settings: settings)
            ))
        }

        func createRepository<T, U>(filter: NSPredicate?,
                                    sortDescriptors: [NSSortDescriptor],
                                    mapper: AnyCoreDataMapper<T, U>) -> CoreDataRepository<T, U>
        where T: Identifiable, U: NSManagedObject {
            CoreDataRepository(databaseService: databaseService, mapper: mapper,
                               filter: filter, sortDescriptors: sortDescriptors)
        }
    }

    private func savedChains(_ chains: [ChainModel]) throws -> [ChainModel] {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ChainStore-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let repository = ChainRepositoryFactory(storageFacade: TemporaryChainStore(directory: directory))
            .createRepository()
        let save = repository.saveOperation({ chains }, { [] })
        let fetch = repository.fetchAllOperation(with: RepositoryFetchOptions())
        fetch.addDependency(save)
        OperationQueue().addOperations([save, fetch], waitUntilFinished: true)
        try save.extractResultData(throwing: BaseOperationError.parentOperationCancelled)
        return try fetch.extractResultData(throwing: BaseOperationError.parentOperationCancelled)
    }

    private var additionalNode: ChainNodeModel {
        ChainNodeModel(url: URL(string: "wss://fallback.example")!, name: "Test fallback", apikey: nil)
    }

    func testBundledSchemaFetchReadsTheReviewedResourceWithoutURLSession() throws {
        let url = try XCTUnwrap(ApplicationConfig.shared.commonTypesURL)
        let expected = try Data(contentsOf: url)
        let operation = DataOperationFactory().fetchData(from: url)
        operation.start()
        let actual = try operation.extractResultData(throwing: BaseOperationError.parentOperationCancelled)
        XCTAssertEqual(actual, expected)
    }

    func testSchemasStayBundledAndRemoteSchemasCannotOverrideThem() throws {
        let bundled = try XCTUnwrap(ApplicationConfig.shared.commonTypesURL)
        XCTAssertTrue(bundled.isFileURL)
        XCTAssertEqual(bundled.lastPathComponent, "runtime-sora.json")
        XCTAssertNil(ApplicationConfig.shared.nodesURL)
        XCTAssertEqual(Chain.sora.typeDefNetworkFileURL(), bundled)
        XCTAssertEqual(RemoteConfig().typesURL, bundled)
        XCTAssertNil(RemoteConfig(typesUrlString: "https://unreviewed.example/types.json").typesURL)
        XCTAssertNil(RemoteConfig(typesUrlString: "file:///tmp/types.json").typesURL)
    }

    func testCompromisedNodesCannotReturnThroughSavedOrRemoteConfiguration() throws {
        for host in ["ws.mof.sora.org", "MOF.SORA.ORG", "mof3.sora.org.", "207.254.29.218", "141.94.30.127"] {
            let url = try XCTUnwrap(URL(string: "wss://\(host)"))
            let node = ChainNodeModel(url: url, name: "Rejected", apikey: nil)
            XCTAssertFalse(SoraNodeConnectionPolicy.isAllowedEndpoint(url))
            XCTAssertTrue(RemoteConfig(defaultNodes: [node]).defaultNodes.isEmpty)
            let saved = configuredChain(selected: node, custom: [node])
            XCTAssertFalse(SoraNodeConnectionPolicy.candidates(for: saved).contains { $0.url == url })
            XCTAssertThrowsError(try Sora2BoundedHTTPJSONRPCEngine.httpEndpoint(for: url))
            let prepared = ChainSyncService.preparedChain(
                chainId: saved.chainId, addressPrefix: 69, name: "SORA", nodes: [node],
                typesURL: nil, local: saved, assets: [], whitelist: .empty
            )
            XCTAssertNil(prepared.selectedNode)
            XCTAssertTrue(prepared.customNodes?.isEmpty ?? true)
            XCTAssertFalse(prepared.nodes.contains { $0.url == url })
        }
        XCTAssertTrue(SoraNodeConnectionPolicy.isAllowedEndpoint(additionalNode.url))
    }

    private func configuredChain(
        chainId: String = SoraNodeConnectionPolicy.mainnetGenesis,
        prefix: UInt16 = 69,
        selected: ChainNodeModel? = nil,
        custom: Set<ChainNodeModel>? = nil
    ) -> ChainModel {
        ChainModel(chainId: chainId, name: "SORA", nodes: [], addressPrefix: prefix,
                   icon: nil, selectedNode: selected, customNodes: custom, iosMinAppVersion: nil)
    }

    private func collectStrings(from value: Any) -> [String] {
        if let string = value as? String {
            return [string]
        }

        if let array = value as? [Any] {
            return array.flatMap(collectStrings)
        }

        if let dictionary = value as? [String: Any] {
            return dictionary.values.flatMap(collectStrings)
        }

        return []
    }
}

private final class NodeTestConnectionFactory: ConnectionFactoryProtocol {
    var createdURLs: [URL] = []
    func createConnection(for url: URL, delegate: WebSocketEngineDelegate) -> ChainConnection {
        createdURLs.append(url)
        return NodeTestConnection(url: url)
    }
}

private final class NodeTestConnection: ChainConnection {
    var url: URL?
    var state: WebSocketEngine.State = .notConnected
    var ranking: [ConnectionRank] = []
    var pendingEngineRequests: [JSONRPCRequest] = []
    var operations: [String] = []
    init(url: URL) { self.url = url }
    func set(ranking: [ConnectionRank]) { self.ranking = ranking }
    func disconnectIfNeeded() { operations.append("disconnect"); state = .notConnected }
    func reconnect(url: URL) { operations.append("reconnect"); self.url = url }
    func connectIfNeeded() { operations.append("connect"); state = .connecting(attempt: 0) }
    func callMethod<P: Codable, T: Decodable>(
        _ method: String, params: P?, options: JSONRPCOptions,
        completion closure: ((Result<T, Error>) -> Void)?
    ) throws -> UInt16 { 0 }
    func subscribe<P: Codable, T: Decodable>(
        _ method: String, params: P?, updateClosure: @escaping (T) -> Void,
        failureClosure: @escaping (Error, Bool) -> Void
    ) throws -> UInt16 { 0 }
    func cancelForIdentifier(_ identifier: UInt16) {}
    func generateRequestId() -> UInt16 { 0 }
    func addSubscription(_ subscription: JSONRPCSubscribing) {}
    func unsubsribe(_ identifier: UInt16) throws {}
}

private final class NodeTestDataFactory: DataOperationFactoryProtocol {
    let makeOperation: () -> BaseOperation<Data>
    init(_ makeOperation: @escaping () -> BaseOperation<Data>) { self.makeOperation = makeOperation }
    func fetchData(from url: URL) -> BaseOperation<Data> { makeOperation() }
}

private final class NodeTestRepository: DataProviderRepositoryProtocol {
    typealias Model = ChainModel
    private let lock = NSLock()
    private var stored: [ChainModel] = []
    var snapshot: [ChainModel] {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }
    func fetchAllOperation(with options: RepositoryFetchOptions) -> BaseOperation<[ChainModel]> {
        ClosureOperation { self.snapshot }
    }
    func saveOperation(_ updates: @escaping () throws -> [ChainModel],
                       _ deletions: @escaping () throws -> [String]) -> BaseOperation<Void> {
        ClosureOperation {
            let changed = try updates()
            let removed = try deletions()
            self.lock.lock()
            defer { self.lock.unlock() }
            self.stored.removeAll { old in removed.contains(old.chainId) || changed.contains(where: { $0.chainId == old.chainId }) }
            self.stored.append(contentsOf: changed)
        }
    }
    func saveBatchOperation(_ updates: @escaping () throws -> [ChainModel],
                            _ deletions: @escaping () throws -> [String]) -> BaseOperation<Void> {
        saveOperation(updates, deletions)
    }
    func fetchOperation(by ids: @escaping () throws -> [String], options: RepositoryFetchOptions) -> BaseOperation<[ChainModel]> {
        ClosureOperation { let selected = try ids(); return self.snapshot.filter { selected.contains($0.chainId) } }
    }
    func fetchOperation(by id: @escaping () throws -> String, options: RepositoryFetchOptions) -> BaseOperation<ChainModel?> {
        ClosureOperation { let selected = try id(); return self.snapshot.first { $0.chainId == selected } }
    }
    func fetchOperation(by request: RepositorySliceRequest, options: RepositoryFetchOptions) -> BaseOperation<[ChainModel]> {
        fetchAllOperation(with: options)
    }
    func replaceOperation(_ models: @escaping () throws -> [ChainModel]) -> BaseOperation<Void> {
        saveOperation(models, { self.snapshot.map { $0.chainId } })
    }
    func deleteAllOperation() -> BaseOperation<Void> { replaceOperation { [] } }
    func fetchCountOperation() -> BaseOperation<Int> { ClosureOperation { self.snapshot.count } }
}

/// A chain store on disk (SQLite enforces the node URL uniqueness constraint
/// the way the app's store does).
private final class ChainTestStore {
    let directory: URL
    let repository: CoreDataRepository<ChainModel, CDChain>

    init() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let modelURL = try XCTUnwrap(
            Bundle.main.url(forResource: "SubstrateDataModel", withExtension: "momd")
        )
        let service = CoreDataService(configuration: CoreDataServiceConfiguration(
            modelURL: modelURL,
            storageType: .persistent(settings: CoreDataPersistentSettings(
                databaseDirectory: directory,
                databaseName: "Chains.sqlite",
                incompatibleModelStrategy: .removeStore
            ))
        ))
        repository = CoreDataRepository(
            databaseService: service,
            mapper: AnyCoreDataMapper(ChainModelMapper())
        )
    }

    func remove() {
        try? FileManager.default.removeItem(at: directory)
    }

    func legacyChain(
        nodes: Set<ChainNodeModel>,
        selected: ChainNodeModel?,
        custom: Set<ChainNodeModel>?
    ) -> ChainModel {
        let chain = ChainModel(
            chainId: SoraNodeConnectionPolicy.mainnetGenesis, name: "SORA", nodes: nodes,
            addressPrefix: 69, icon: nil, selectedNode: selected, customNodes: custom,
            iosMinAppVersion: nil
        )
        chain.assets = [ChainAssetModel(
            assetId: AssetInfo.xor.assetId, type: .normal, asset: .xor, chain: chain
        )]
        return chain
    }

    func save(_ chain: ChainModel) throws {
        let operation = repository.saveOperation({ [chain] }, { [] })
        OperationQueue().addOperations([operation], waitUntilFinished: true)
        switch operation.result {
        case .success:
            return
        case let .failure(error):
            throw error
        case .none:
            throw BaseOperationError.parentOperationCancelled
        }
    }

    func stored() throws -> ChainModel {
        let operation = repository.fetchAllOperation(with: RepositoryFetchOptions())
        OperationQueue().addOperations([operation], waitUntilFinished: true)
        guard case let .success(chains) = operation.result else {
            throw BaseOperationError.parentOperationCancelled
        }
        return try XCTUnwrap(chains.first)
    }

    struct NodeState: Equatable {
        let nodes: Set<ChainNodeModel>
        let selected: ChainNodeModel?
        let custom: Set<ChainNodeModel>
    }

    func nodeState(_ chain: ChainModel) -> NodeState {
        NodeState(nodes: chain.nodes, selected: chain.selectedNode, custom: chain.customNodes ?? [])
    }

    func sync(_ local: ChainModel, piNodes: Set<ChainNodeModel>) -> ChainModel {
        ChainSyncService.preparedChain(
            chainId: SoraNodeConnectionPolicy.mainnetGenesis,
            addressPrefix: 69,
            name: "SORA",
            nodes: piNodes,
            typesURL: nil,
            local: local,
            assets: [.xor],
            whitelist: .empty
        )
    }
}

private final class FailingChainLookupCoordinator: NSPersistentStoreCoordinator, @unchecked Sendable {
    var rejectedEntity: String?

    override func execute(_ request: NSPersistentStoreRequest, with context: NSManagedObjectContext) throws -> Any {
        if let fetch = request as? NSFetchRequest<NSFetchRequestResult>, fetch.entityName == rejectedEntity {
            throw CocoaError(.fileReadUnknown)
        }
        return try super.execute(request, with: context)
    }
}

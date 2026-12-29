// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

@testable import SoraPassport
import CryptoKit
import SoraFoundation
import SoraUIKit
import UIKit
import XCTest

/// The layouts every iPhone had before the folding-screen work, pinned frame by frame.
///
/// Each screen is laid out in a window of an iPhone 17 (402 × 874) and of an iPhone SE (375 × 667), and
/// the frame of every view in it is hashed. The hashes below were recorded on the commit before the
/// folding-screen work (2a350001) with this same file, so a change that moves anything on a classic
/// iPhone fails here. The home and the PIN were recorded again with the white-and-red materials: the
/// home's quick actions are pads (52 high where the domes' wells were 62) and its balance sheet has a
/// backdrop under it; the PIN stands on a page of its own and its places hold 12-point beads.
/// A failing test writes the frames it saw next to the hash, to compare by hand.
@MainActor
final class ClassicPhoneLayoutTests: XCTestCase {
    struct Phone {
        let name: String
        let size: CGSize
        let insets: UIEdgeInsets
    }

    static let phones = [
        Phone(name: "402x874", size: CGSize(width: 402, height: 874),
              insets: UIEdgeInsets(top: 62, left: 0, bottom: 34, right: 0)),
        Phone(name: "375x667", size: CGSize(width: 375, height: 667),
              insets: UIEdgeInsets(top: 20, left: 0, bottom: 0, right: 0))
    ]

    /// Recorded on 2a350001 (iOS 26.5 simulator, English); home and PIN with the white-and-red materials.
    /// Phrase and raw seed re-recorded 2026-11-23 without their clipboard Copy buttons.
    /// Home and launch re-recorded 2026-11-24: token amounts over their dollar values on the home's rows,
    /// and the launch scene of rings.
    /// Home re-recorded 2026-11-27 with its wallets read two and a half hours before the test ("Live · 2h"):
    /// only the freshness chip differs from the frames a390c348 and the combined build drew that day.
    /// Home re-recorded 2026-11-30 with the ring chart in place of the ball and its hoop: the sky is 44 points
    /// taller and everything under it that much lower.
    /// Home re-recorded 2026-12-22 with the rings filling the header: only the sky's own views grew, down behind the
    /// card and up above the screen's top; every other frame is where it was.
    /// Home re-recorded 2026-12-26 to include the hidden price chart. Removing that subtree and
    /// restoring sibling indices reproduces both previous hashes, including every quick action.
    /// The full-size home includes the two 68-point accessible network rows.
    /// Both home layouts leave a six-point minimum between each token and its balance.
    static let recorded: [String: String] = [
        "home-375x667": "a655f4352227a09f6e97fc9e5dbc7e6c39e27f4da57a13fd29094d351eea88e0",
        "home-402x874": "49a27da410c83e871cffbee561df24a8a89f5cc9f8a8229abff8022461b1b2c9",
        "launch-375x667": "6f4acdfc45f7a5765d6884a9a00851ceb93d9135636d3bc4b756b9b7119ede51",
        "launch-402x874": "2db57b290e9426e0506685b7b702dc3cf461c1cd4b8d2168fba57050e0d00a0f",
        "phrase-hidden-375x667": "5892589c50d285d2ac4ee5238c04ec63ee60e2bae32d9abe7dfa1378bc403dd4",
        "phrase-hidden-402x874": "a8b6d055a7e21f9ae6c976ed1ecfd1ce980d7811d5af3f3f9f0b7f89033ad7cd",
        "phrase-shown-375x667": "3cf14fc28ab032ea55a101a7f971244ef8e9557fe1b7d5edd3f03771fe816d3b",
        "phrase-shown-402x874": "7e6d33352ba4845985a92ddcf2a61aa1491eda8472fc98be06d283ec50c55a6e",
        "pin-entry-375x667": "84cc4bf050efaabd62c462c0840ae7809e5352a996f4c4eb4914e5348fa69d7e",
        "pin-entry-402x874": "860169971f1584365427b7a30117dfcfc1b1d5fdb20e864f78154ed87675a848",
        "pin-unlock-key-375x667": "84cc4bf050efaabd62c462c0840ae7809e5352a996f4c4eb4914e5348fa69d7e",
        "pin-unlock-key-402x874": "860169971f1584365427b7a30117dfcfc1b1d5fdb20e864f78154ed87675a848",
        "raw-seed-375x667": "5498c7848808d7b163af5c92f971bb3d1bfa49a16a3cd00e9ca8625103a1ebad",
        "raw-seed-402x874": "32563cc621332b63037e2529322a72f5d135863fb0d4cdfc2a0270227bdc3366",
    ]

    private var windows: [UIWindow] = []
    private var language: String?

    override func setUp() async throws {
        try await super.setUp()
        language = LocalizationManager.shared.selectedLocalization
        LocalizationManager.shared.selectedLocalization = "en"
    }

    override func tearDown() async throws {
        windows.forEach { $0.isHidden = true; $0.rootViewController = nil }
        windows = []
        if let language { LocalizationManager.shared.selectedLocalization = language }
        try await super.tearDown()
    }

    // MARK: Screens

    func testPinEntryKeepsItsFrames() {
        for phone in Self.phones {
            let controller = PincodeViewController()
            controller.mode = .securedInput
            controller.presenter = ClassicPinPresenter(view: controller, biometry: false)
            check("pin-entry", phone, controller)
        }
    }

    func testPinEntryWithTheUnlockKeyKeepsItsFrames() {
        for phone in Self.phones {
            let controller = PincodeViewController()
            controller.mode = .securedInput
            controller.presenter = ClassicPinPresenter(view: controller, biometry: true)
            check("pin-unlock-key", phone, controller)
        }
    }

    func testRecoveryPhraseKeepsItsFrames() throws {
        for phone in Self.phones {
            let controller = AccountCreateViewController()
            controller.localizationManager = LocalizationManager.shared
            controller.mode = .view
            controller.presenter = ClassicBackupPresenter()
            // viewDidLoad asks for the preferred body font before this controller
            // joins the test window. Use the same baseline traits during setup.
            if #available(iOS 17.0, *) {
                controller.traitOverrides.preferredContentSizeCategory = .large
            }
            UITraitCollection(preferredContentSizeCategory: .large).performAsCurrent {
                controller.loadViewIfNeeded()
            }
            controller.set(mnemonic: Self.words)
            controller.set(backupDerivationPath: "//public-preview")
            let window = show(controller, phone)
            let reveal = try XCTUnwrap(Self.descendants(of: controller.view)
                .first { $0.accessibilityIdentifier == "wallet-backup-reveal" } as? UIButton)
            compare("phrase-hidden", phone, window)
            reveal.sendActions(for: .touchUpInside)
            window.layoutIfNeeded()
            // The words are on screen only while the app is active; the frames are the point here.
            compare("phrase-shown", phone, window)
        }
    }

    func testRawSeedKeepsItsFrames() {
        for phone in Self.phones {
            let controller = AccountExportRawSeedViewController()
            controller.presenter = ClassicRawSeedPresenter()
            controller.loadViewIfNeeded()
            controller.set(rawSeed: "0xPUBLIC_SYNTHETIC_PREVIEW", derivationPath: "//public")
            check("raw-seed", phone, controller)
        }
    }

    func testReceiveCodeStaysSquareAndLeavesRoomForItsAddressAndShare() throws {
        let address = "cnVkoGs3rEMqLqY27c2nfVXJRGdzNJk2ns78DcqtppaSRe8qm"
        for phone in Self.phones {
            let qr = Self.square(.black)
            let item = ReceiveItem(name: "Fixture", address: address, qrImage: qr)
            item.shareHandler = {}
            item.accountTapHandler = {}
            let controller = ClassicTableController(rows: [item])
            let window = show(controller, phone)
            let views = Self.descendants(of: controller.view)
            let image = try XCTUnwrap(views.compactMap { $0 as? UIImageView }.first { $0.image === qr })
            let copy = try XCTUnwrap(views.first { $0.accessibilityLabel == "Fixture, " + address })
            let share = try XCTUnwrap(views.first { $0.accessibilityLabel == "Share" && $0 is UIControl })
            XCTAssertEqual(image.bounds.width, image.bounds.height, accuracy: 0.5)
            XCTAssertGreaterThan(image.bounds.width, 200)
            XCTAssertGreaterThan(copy.convert(copy.bounds, to: window).minY, image.convert(image.bounds, to: window).maxY)
            XCTAssertGreaterThan(share.convert(share.bounds, to: window).minY, copy.convert(copy.bounds, to: window).maxY)
            XCTAssertLessThanOrEqual(share.convert(share.bounds, to: window).maxY, window.bounds.height - phone.insets.bottom)
        }
    }

    // The home's capture host is only in debug test builds, like the capture tests that own it.
    #if DEBUG
    func testWalletHomeKeepsItsFrames() {
        // The freshness chip says how old the numbers are ("Live · 2h"). Read at the fixture's 1970 time it
        // counted the days since then, so its width, and the pin with it, changed from one day to the next.
        let fixture = PortfolioFixtures.snapshot()
        let readAt = Date().addingTimeInterval(-2.5 * 3_600)
        let snapshot = PortfolioSnapshot(
            wallets: fixture.wallets.map {
                PortfolioWallet(id: $0.id, name: $0.name, isSelected: $0.isSelected, order: $0.order, networks: $0.networks,
                                addresses: $0.addresses, freshness: .live(readAt))
            },
            holdings: fixture.holdings, networks: fixture.networks, swapsAvailable: fixture.swapsAvailable,
            swapDisclaimerAccepted: fixture.swapDisclaimerAccepted, liveNetworks: fixture.liveNetworks)
        for phone in Self.phones {
            let defaults = UserDefaults(suiteName: "classic.phone.layout")!
            defaults.removePersistentDomain(forName: "classic.phone.layout")
            let home = PortfolioHome(dataSource: PortfolioFakeSource(snapshot),
                                     preferences: PortfolioPreferences(defaults: defaults))
            // iOS 26 estimated unseen rows at 44 points. Pin only that input to
            // the footer position. Visible rows still use their own measured heights.
            let controller = PortfolioCaptureHomeController(home: home, variant: .full, estimatedRowHeight: 44)
            let window = show(controller, phone)
            home.viewWillAppear()
            settle(window)
            compare("home", phone, window)
            home.viewDidDisappear()
        }
    }
    #endif

    func testLaunchScreenKeepsItsFrames() {
        // The plain scene: one view, laid out at once, whatever the GPU is doing.
        let traced = SacredTenmonView.isEnabled
        SacredTenmonView.isEnabled = false
        defer { SacredTenmonView.isEnabled = traced }
        for phone in Self.phones {
            check("launch", phone, SplashViewController())
        }
    }

    // MARK: Recording and comparing

    private func check(_ name: String, _ phone: Phone, _ controller: UIViewController) {
        let window = show(controller, phone)
        compare(name, phone, window)
    }

    private func show(_ controller: UIViewController, _ phone: Phone) -> UIWindow {
        let window = UIWindow(frame: CGRect(origin: .zero, size: phone.size))
        // The baseline uses the default Dynamic Type size. Scope it to this
        // window so body labels and estimated table rows share the same metrics.
        if #available(iOS 17.0, *) {
            window.traitOverrides.preferredContentSizeCategory = .large
        }
        controller.additionalSafeAreaInsets = phone.insets
        window.rootViewController = controller
        window.isHidden = false
        windows.append(window)
        settle(window)
        return window
    }

    private func settle(_ window: UIWindow) {
        for _ in 0..<3 {
            window.setNeedsLayout()
            window.layoutIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        window.layoutIfNeeded()
    }

    // On the physical 27.2.1 runtime, the two labels containing a middle dot
    // measured 49 and 184 points instead of 48 and 182.5. The only other
    // changes were the adjacent spacers, pill bounds and the status light.
    // Select that recording by measuring an independent label, never by
    // matching the observed screen hash or the frames under test.
    private static let wideDotHome = [
        "home-375x667": "fe44f3f054dbfc86bc1a187638365b183d4e61ac9b4d1d84c8d7e1c02a5b4a72",
        "home-402x874": "a63d1584d255e8ee95f5e130181a69b446a84eeacafa7b0f7a5269d7cc3878bf",
    ]

    private static func baseline(_ key: String) -> String? {
        #if !targetEnvironment(simulator)
        let version = ProcessInfo.processInfo.operatingSystemVersion
        if version.majorVersion == 27, version.minorVersion == 2, let home = wideDotHome[key] {
            let sample = UILabel()
            sample.font = FontType.eyebrow.font
            sample.text = "LIVE · 2h"
            if (sample.intrinsicContentSize.width * 2).rounded() == 98 { return home }
        }
        #endif
        return recorded[key]
    }

    private func compare(_ name: String, _ phone: Phone, _ window: UIWindow,
                         file: StaticString = #filePath, line: UInt = #line) {
        let key = "\(name)-\(phone.name)"
        let frames = Self.frames(in: window)
        let hash = SHA256.hash(data: Data(frames.utf8)).map { String(format: "%02x", $0) }.joined()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("classic-layout-\(key).txt")
        try? frames.write(to: url, atomically: true, encoding: .utf8)
        print("CLASSIC-LAYOUT \(key) \(hash) \(url.path)")
        guard let expected = Self.baseline(key) else {
            XCTFail("No recorded layout for \(key): \(hash)", file: file, line: line)
            return
        }
        XCTAssertEqual(hash, expected, "\(key) moved on a classic iPhone; frames seen: \(url.path)",
                       file: file, line: line)
    }

    /// One line per view: its place in the tree, its class, its frame in the window, and whether it shows.
    static func frames(in window: UIWindow) -> String {
        var lines: [String] = []
        func walk(_ view: UIView, _ path: String, children: [UIView]? = nil) {
            let frame = view.convert(view.bounds, to: window)
            func half(_ value: CGFloat) -> String { String(format: "%.1f", (value * 2).rounded() / 2) }
            let name = String(describing: type(of: view))
            // With accessibility automation enabled, UIKit supplies asset names
            // for otherwise unlabelled image views. Keep app-defined identifiers.
            let identifier = view.accessibilityIdentifier.flatMap { id -> String? in
                if view is UIImageView, ["googleIcon", "Wallet/delete", "Wallet/faceId",
                                         "arrow.down.left", "arrow.up.right", "chevron.down", "info.circle"].contains(id) {
                    return nil
                }
                return id
            }
            lines.append("\(path) \(name) \(half(frame.minX)) \(half(frame.minY)) \(half(frame.width)) \(half(frame.height))"
                + (view.isHidden ? " hidden" : "") + (identifier.map { " #\($0)" } ?? ""))
            // What UIKit builds inside its own controls is its business and changes with the system.
            guard !(view is UILabel), !(view is UIImageView), !(view is UISwitch), !(view is UITextField),
                  !(view is UIActivityIndicatorView), !(view is UIVisualEffectView) else { return }
            // iOS 27 nests a configured button's title and image in a full-size
            // UIView inside its system background. Record the same controls at
            // their pre-27 paths, keeping the actual frames, background and stroke.
            if #available(iOS 27.0, *), let button = view as? UIButton,
               button.subviews.count == 1, let background = button.subviews.first,
               String(describing: type(of: background)) == "_UISystemBackgroundView",
               let wrapper = background.subviews.last, type(of: wrapper) == UIView.self,
               wrapper.frame == background.bounds, wrapper.transform.isIdentity,
               !wrapper.isHidden, wrapper.alpha == 1, wrapper.accessibilityIdentifier == nil,
               !wrapper.subviews.isEmpty,
               wrapper.subviews.allSatisfy({ $0 === button.titleLabel || $0 === button.imageView }) {
                walk(background, path + ".0", children: Array(background.subviews.dropLast()))
                for (index, child) in wrapper.subviews.enumerated() {
                    walk(child, path + "." + String(index + 1))
                }
                return
            }
            for (index, child) in (children ?? view.subviews).enumerated() {
                walk(child, path + "." + String(index))
            }
        }
        walk(window, "0")
        return lines.joined(separator: "\n")
    }

    static func descendants(of view: UIView) -> [UIView] {
        view.subviews.flatMap { [$0] + descendants(of: $0) }
    }

    static let words = ["public", "synthetic", "preview", "words", "never", "used", "for", "any",
                        "real", "wallet", "at", "all"]

    static func square(_ color: UIColor) -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: 64, height: 64)).image { context in
            color.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        }
    }
}

// MARK: - Fixtures

/// A PIN screen with six dots, two of them entered.
final class ClassicPinPresenter: PinSetupPresenterProtocol {
    weak var view: PincodeViewController?
    let biometry: Bool

    init(view: PincodeViewController, biometry: Bool) {
        self.view = view
        self.biometry = biometry
    }

    func start() {
        view?.updatePinCodeSymbolsCount(with: 6)
        view?.didChangeAccessoryState(enabled: biometry)
        view?.updateInputedCircles(with: 2)
        view?.setupDeleteButton(isHidden: false)
    }

    func cancel() {}
    func activateBiometricAuth() {}
    func submit(pin: String) {}
    func deleteButtonTapped() {}
    func padButtonTapped(with symbol: String) {}
    func updatePinButtonTapped() {}
}

final class ClassicBackupPresenter: AccountCreatePresenterProtocol {
    func setup() {}
    func activateInfo() {}
    func proceed() {}
    func restoredApp() {}
    func skip() {}
    func backupToGoogle() {}
}

final class ClassicRawSeedPresenter: AccountExportRawSeedPresenterProtocol {
    func exportRawSeed() {}
    func exportJSON() {}
}

/// A screen that is one table, pinned the way the wallet's table screens pin theirs.
final class ClassicTableController: SoramitsuViewController {
    let tableView = SoramitsuTableView()
    private let rows: [SoramitsuTableViewItemProtocol]

    init(rows: [SoramitsuTableViewItemProtocol]) {
        self.rows = rows
        super.init()
    }

    required init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.sora.estimatedRowHeight = UITableView.automaticDimension
        tableView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(tableView)
        NSLayoutConstraint.activate([
            tableView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        tableView.sora.sections = [SoramitsuTableViewSection(rows: rows)]
    }
}

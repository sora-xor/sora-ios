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

import UIKit
import GoogleSignIn
import SoraUIKit
import SoraFoundation
import SoraKeystore

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {

    /// The process-wide root window. It is created once by
    /// `attachRootWindow(to:)` and reached by many presenters through
    /// `UIApplication.shared.delegate?.window`.
    var window: UIWindow?

    private var migrationEvidenceDecision: RetainedMigrationEvidenceHarness.BootstrapDecision = .inactive
    private var hasEnteredBackground = false
    private var detachedSceneWindows: [UIWindow] = []
    private weak var detachedKeyWindow: UIWindow?

    var isUnitTesting: Bool {
        return ProcessInfo.processInfo.arguments.contains("-UNITTEST")
    }

    /// External URLs and universal links are routed only to the wallet UI,
    /// never to the migration-evidence screen or to a unit-test host.
    var acceptsExternalRoutes: Bool {
        window != nil && migrationEvidenceDecision != .evidenceOnly
    }

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        // Before anything reads or writes a wallet key. Unit tests install
        // their own seals over isolated keystores.
        if !isUnitTesting { WalletSecretSealPolicy.install() }
        if !isUnitTesting { applyFreshInstallAppearance() }
        migrationEvidenceDecision =
            RetainedMigrationEvidenceHarness.shared.bootstrap()
        if migrationEvidenceDecision == .evidenceOnly {
            return true
        }

        if !isUnitTesting {
            setupLanguage()
            protectLegacyAccountExports(application)
            // Not for a launch in the background: nobody is about to look at the hero.
            if application.applicationState != .background {
                // The launch scene's shader first, on a phone that will draw it (not one reducing
                // motion or effects, saving power or running hot): the splash plays it within the
                // half second.
                if SacredTenmonView.canFly, !FxPolicy.reduceEffects {
                    SacredTenmonPipeline.shared.prepare()
                }
                PearlChartView.preload()
                CloudView.preload()
            }
        }

        return true
    }

    /// JSON exports from before 3.9.2 stay in Documents but get complete file
    /// protection and no device backup (`LegacyAccountExportFiles`). That
    /// needs the device unlocked; a launch while it is locked leaves them for
    /// the next launch.
    private func protectLegacyAccountExports(_ application: UIApplication) {
        guard application.isProtectedDataAvailable,
              let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
            return
        }
        DispatchQueue.global(qos: .utility).async {
            let unprotected = LegacyAccountExportFiles.protect(in: documents)
            if !unprotected.isEmpty {
                // A count only: the file names contain account addresses.
                Logger.shared.warning("Could not protect \(unprotected.count) legacy JSON export file(s)")
            }
        }
    }

    /// A missing theme key also means an existing user's System choice.
    /// Only an otherwise empty installation may receive the new default.
    private func applyFreshInstallAppearance() {
        guard let identifier = Bundle.main.bundleIdentifier else { return }
        let manager = FileManager.default
        let directories = [FileManager.SearchPathDirectory.documentDirectory, .applicationSupportDirectory]
            .compactMap { manager.urls(for: $0, in: .userDomainMask).first }
        guard directories.count == 2 else { return }
        Self.applyFreshInstallAppearance(defaults: .standard, identifier: identifier,
            storageDirectories: directories,
            keychainIsEmpty: { (try? Keychain().allKeyIdentifiers().isEmpty) == true })
    }

    static func applyFreshInstallAppearance(defaults: UserDefaults, identifier: String,
                                           storageDirectories: [URL], keychainIsEmpty: () -> Bool) {
        let marker = "sora.neon.appearance-default-reviewed"
        guard !defaults.bool(forKey: marker), !storageDirectories.isEmpty else { return }
        let domain = defaults.persistentDomain(forName: identifier) ?? [:]
        let ignored = Set(["AppleLanguages", "AppleLocale"])
        let hasPreferences = domain.keys.contains { !ignored.contains($0) }
        let manager = FileManager.default
        var hasFiles = false
        for url in storageDirectories {
            if manager.fileExists(atPath: url.path) {
                hasFiles = hasFiles || ((try? manager.contentsOfDirectory(atPath: url.path).isEmpty) != true)
            }
        }
        // Do not write even an appearance marker into retained settings: an
        // interrupted upgrade may need to compare them with its saved snapshot.
        guard !hasPreferences && !hasFiles else { return }
        // Never interpret locked, unreadable or retained Keychain data as new.
        guard keychainIsEmpty() else { return }
        SoramitsuUI.shared.themeMode = .manual(.dark)
        defaults.set(true, forKey: marker)
    }

    // MARK: - Orientation

    /// Portrait on phone-sized screens, as Info.plist says; any way up on a roomy screen such as an
    /// unfolded inner one (see `WalletDisplay`). On iOS 27 the scene delegate answers this per scene.
    func application(_ application: UIApplication,
                     supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        WalletDisplay.supportedOrientations(for: window?.windowScene ?? application.soraWindowScene)
    }

    // MARK: - Scene life cycle

    func application(
        _ application: UIApplication,
        configurationForConnecting connectingSceneSession: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        Self.sceneConfiguration(for: connectingSceneSession.role)
    }

    /// Only the device's own interactive application scene hosts the wallet
    /// (the application role, or the Assistive Access application role on
    /// iOS 26+). Any other role (AirPlay mirroring, a USB-C/HDMI display)
    /// gets no delegate, so the system mirrors the phone screen and never
    /// moves the wallet's windows there or sends that scene's life-cycle
    /// events to the app.
    static func sceneConfiguration(for role: UISceneSession.Role) -> UISceneConfiguration {
        guard role.isSoraWalletScene else {
            return UISceneConfiguration(name: nil, sessionRole: role)
        }

        let configuration = UISceneConfiguration(
            name: "Default Configuration",
            sessionRole: role
        )
        configuration.delegateClass = SceneDelegate.self
        return configuration
    }

    /// Shows the app's UI in `windowScene` and returns the root window, or nil
    /// for a unit-test host.
    ///
    /// The root window and the Splash flow are created at most once per
    /// process: creating Splash starts wallet storage migration, so a scene
    /// that reconnects gets the existing windows moved to it instead.
    func attachRootWindow(to windowScene: UIWindowScene) -> UIWindow? {
        guard windowScene.session.role.isSoraWalletScene else {
            return nil
        }

        if let window {
            reattachWindows(rootWindow: window, to: windowScene)
            return window
        }

        if migrationEvidenceDecision == .evidenceOnly {
            let evidenceWindow = UIWindow(windowScene: windowScene)
            evidenceWindow.backgroundColor = .systemBackground
            evidenceWindow.rootViewController =
                RetainedMigrationEvidenceHarness.shared
                    .makeEvidenceOnlyViewController()
            window = evidenceWindow
            RetainedMigrationEvidenceHarness.shared
                .installStatusSurface(in: evidenceWindow)
            evidenceWindow.makeKeyAndVisible()
            return evidenceWindow
        }

        guard !isUnitTesting else {
            return nil
        }

        // The device appearance is known once the scene is connected. Read it
        // before the first screen is built, then make system UI (alerts,
        // keyboards, sheets, Liquid Glass) follow the in-app theme.
        SoramitsuUI.shared.refreshSystemTheme()
        let rootWindow = SoraWindow(windowScene: windowScene)
        SoramitsuUI.shared.applyInterfaceStyle(to: rootWindow)
        rootWindow.backgroundColor = SoramitsuUI.shared.theme.palette.color(.bgPage)
        window = rootWindow

        SplashPresenterFactory.createSplashPresenter(with: rootWindow)

        if migrationEvidenceDecision == .authorized {
            RetainedMigrationEvidenceHarness.shared
                .installStatusSurface(in: rootWindow)
        }

        rootWindow.makeKeyAndVisible()
        return rootWindow
    }

    func sceneDidDisconnect(_ scene: UIScene) {
        guard let windowScene = scene as? UIWindowScene,
              windowScene.session.role.isSoraWalletScene else {
            return
        }
        // Keep the app's own windows (root, PIN lock, loading and toast
        // overlays) so a later scene shows them unchanged. UIKit's private
        // windows (keyboard, text effects) belong to the old scene.
        detachedKeyWindow = windowScene.keyWindow
        detachedSceneWindows = windowScene.windows.filter { candidate in
            candidate === window ||
                candidate is SoraWindow ||
                candidate is SilentWindow ||
                type(of: candidate) == UIWindow.self
        }
    }

    func sceneWillEnterForeground() {
        // UIKit also calls this when the scene first connects. Match the old
        // applicationWillEnterForeground, which ran only after a background.
        guard !isUnitTesting, hasEnteredBackground else {
            return
        }
        resumePendingNexusTransactions()
    }

    func sceneDidEnterBackground() {
        hasEnteredBackground = true
        IrohaConnectCoordinator.shared.applicationDidEnterBackground()
    }

    private func reattachWindows(rootWindow: UIWindow, to windowScene: UIWindowScene) {
        let detachedWindows = detachedSceneWindows
        let previousKeyWindow = detachedKeyWindow
        detachedSceneWindows = []
        detachedKeyWindow = nil

        if rootWindow.windowScene !== windowScene {
            rootWindow.windowScene = windowScene
        }
        for detached in detachedWindows where detached !== rootWindow && detached.windowScene !== windowScene {
            detached.windowScene = windowScene
        }

        rootWindow.makeKeyAndVisible()

        // A PIN lock or loading window that was key stays key and on top.
        if let previousKeyWindow,
           previousKeyWindow !== rootWindow,
           previousKeyWindow.windowScene === windowScene,
           !previousKeyWindow.isHidden {
            previousKeyWindow.makeKey()
        }
    }

    func setupLanguage() {
        let semanticContentAttribute: UISemanticContentAttribute = LocalizationManager.shared.isRightToLeft ? .forceRightToLeft : .forceLeftToRight
        UIView.appearance().semanticContentAttribute = semanticContentAttribute
    }

    /// Third-party keyboards can send every key typed into them to their
    /// developer, and with Full Access they can read the pasteboard. The
    /// recovery phrase, raw seed, JSON and its password are typed in this
    /// app, so only Apple's keyboards are allowed anywhere in it.
    func application(_ application: UIApplication,
                     shouldAllowExtensionPointIdentifier extensionPointIdentifier: UIApplication.ExtensionPointIdentifier) -> Bool {
        AppKeyboardPolicy.allows(extensionPointIdentifier)
    }

    private func resumePendingNexusTransactions() {
        Task { @MainActor in
            // Reconcile every network journal entry regardless of selected
            // wallet or Taira visibility. This path performs status lookups
            // only and never retries, signs, or submits a transaction.
            NexusTransactionRuntime.shared.resumePendingAfterProcessStart()
            // Ordinary SORA2 ambiguity recovery is also status-only. Its
            // runtime independently requires both verified wallet storage and
            // a ready canonical SORA2 chain before doing any RPC work.
            Sora2PendingSubmissionRecoveryRuntime.shared
                .resumePendingAfterProcessStart()
        }
    }
}

fileprivate extension String {
    func groups(for regexPattern: String) -> [[String]] {
        do {
            let text = self
            let regex = try NSRegularExpression(pattern: regexPattern)
            let matches = regex.matches(in: text,
                                        range: NSRange(text.startIndex..., in: text))
            return matches.map { match in
                return (0..<match.numberOfRanges).map {
                    let rangeBounds = match.range(at: $0)
                    guard let range = Range(rangeBounds, in: text) else {
                        return ""
                    }
                    return String(text[range])
                }
            }
        } catch {
            print("Invalid application URL regex")
            return []
        }
    }
}

fileprivate extension Array {
    subscript(safe index: Int) -> Element? {
        guard index >= 0, index < endIndex else {
            return nil
        }
        return self[index]
    }
}

/// Which app extension points SORA accepts. Only custom keyboards are refused.
enum AppKeyboardPolicy {
    static func allows(_ extensionPointIdentifier: UIApplication.ExtensionPointIdentifier) -> Bool {
        extensionPointIdentifier != .keyboard
    }
}

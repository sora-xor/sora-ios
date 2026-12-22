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
import os
import SoraKeystore

enum Constants {
    static let apyTitle = "SB APY"
    static let aprTitle = "APR"
}

protocol ApplicationConfigProtocol {
    var projectDecentralizedId: String { get }
    var notificationDecentralizedId: String { get }
    var notificationOptions: UInt8 { get }
    var walletDecentralizedId: String { get }
    var didResolverUrl: String { get }
    var decentralizedDomain: String { get }
    var defaultCurrency: CurrencyItemData { get }
    var soranetExplorerTemplate: String { get }

    var supportEmail: String { get }
    var termsURL: URL { get }
    var privacyPolicyURL: URL { get }
    var version: String { get }
    var invitationHostURL: URL { get }
    var opensourceURL: URL { get }
    var telegramURL: URL { get }
    var siteURL: URL { get }
    var faqURL: URL { get }
    var pendingFailureDelay: TimeInterval { get }
    var combinedTransfersHandlingDelay: TimeInterval { get }
    var polkaswapURL: URL { get }
    var rewardsURL: URL { get }
    var parliamentURL: URL { get }
    var phishingListURL: URL { get }
    var shareURL: URL { get }
    var polkaswapIndexerURL: URL { get }
    var subqueryUrl: URL { get }
    var addressType: SNAddressType { get }
    var defaultChainNodes: Set<ChainNodeModel> { get }

    var assetListURL: URL? { get }
    var commonTypesURL: URL? { get }
    var chainListURL: URL? { get }
    var nodesURL: URL? { get }
}

private struct InternalConfig: Codable {
    enum CodingKeys: String, CodingKey {
        case projectDecentralizedId = "projectDID"
        case notificationDecentralizedId = "notificationDID"
        case notificationOptions = "notificationOptions"
        case walletDecentralizedId = "walletDID"
        case didResolverUrl = "didResolverUrl"
        case decentralizedDomain = "decentralizedDomain"
        case defaultCurrency = "currency"
        case soranetExplorerTemplate = "soranetExplorer"
        case ethereumExplorerTemplate = "ethereumExplorer"
    }

    var projectDecentralizedId: String
    var notificationDecentralizedId: String
    var notificationOptions: UInt8
    var walletDecentralizedId: String
    var didResolverUrl: String
    var decentralizedDomain: String
    var defaultCurrency: CurrencyItemData
    var soranetExplorerTemplate: String
    var ethereumExplorerTemplate: String
}

/// A Google account that completed a Drive backup operation for one wallet.
struct WalletGoogleBackupAccount: Codable, Equatable {
    let walletAddress: String
    /// Google's stable identifier of the account.
    let googleUserID: String
    let googleEmail: String?
    let verifiedAt: Date
}

/// Which Google accounts are known to hold a wallet's Drive backup.
///
/// An entry is written only after an operation for that exact wallet address
/// completed with that Google account: its backup was saved and read back,
/// read for a restore, or restored. Being signed in to Google alone records
/// nothing. The entry for an account goes when the backup is deleted from it,
/// and all of a wallet's entries go when the wallet is removed.
///
/// The record tells the owner where a backup is. It authorizes nothing: every
/// read, save, restore and deletion still proves the wallet and the Google
/// account itself. It holds no key material, only the wallet address and the
/// Google account's ID and email, beside the backed-up address list.
final class WalletGoogleBackupAccountStore {
    static let shared = WalletGoogleBackupAccountStore()

    static let defaultStorageKey = "walletGoogleBackupAccounts.v1"
    /// Entries kept per wallet; the oldest go first.
    static let maximumAccountsPerWallet = 8

    private let userDefaults: UserDefaults
    private let storageKey: String
    private let lock = NSLock()

    init(userDefaults: UserDefaults = .standard, storageKey: String = WalletGoogleBackupAccountStore.defaultStorageKey) {
        self.userDefaults = userDefaults
        self.storageKey = storageKey
    }

    /// The accounts recorded for a wallet, the most recently verified first.
    func accounts(for walletAddress: String) -> [WalletGoogleBackupAccount] {
        lock.lock(); defer { lock.unlock() }
        return stored()
            .filter { $0.walletAddress == walletAddress }
            .sorted { $0.verifiedAt > $1.verifiedAt }
    }

    @discardableResult
    func record(googleUserID: String, googleEmail: String?, for walletAddress: String,
                verifiedAt: Date = Date()) -> Bool {
        let userID = googleUserID.trimmingCharacters(in: .whitespacesAndNewlines)
        let email = googleEmail?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !walletAddress.isEmpty, !userID.isEmpty else { return false }

        lock.lock(); defer { lock.unlock() }
        var values = stored()
        values.removeAll { $0.walletAddress == walletAddress && $0.googleUserID == userID }
        values.append(WalletGoogleBackupAccount(
            walletAddress: walletAddress,
            googleUserID: userID,
            googleEmail: (email ?? "").isEmpty ? nil : email,
            verifiedAt: verifiedAt
        ))
        let kept = values.filter { $0.walletAddress == walletAddress }
            .sorted { $0.verifiedAt > $1.verifiedAt }
            .prefix(Self.maximumAccountsPerWallet)
        values = values.filter { $0.walletAddress != walletAddress } + kept
        return persist(values)
    }

    /// Removes one Google account's entry for a wallet, or all of the
    /// wallet's entries when no account is named.
    func remove(for walletAddress: String, googleUserID: String? = nil) {
        lock.lock(); defer { lock.unlock() }
        var values = stored()
        let count = values.count
        values.removeAll {
            $0.walletAddress == walletAddress && (googleUserID == nil || $0.googleUserID == googleUserID)
        }
        if values.count != count { _ = persist(values) }
    }

    private func stored() -> [WalletGoogleBackupAccount] {
        guard let data = userDefaults.data(forKey: storageKey),
              let values = try? JSONDecoder().decode([WalletGoogleBackupAccount].self, from: data) else {
            return []
        }
        return values
    }

    private func persist(_ values: [WalletGoogleBackupAccount]) -> Bool {
        guard let data = try? JSONEncoder().encode(values) else { return false }
        userDefaults.set(data, forKey: storageKey)
        return true
    }
}

final class ApplicationConfig {
    static let shared: ApplicationConfig! = ApplicationConfig()

    static var logger: LoggerProtocol = Logger.shared

    private struct Constants {
        static let infoConfigKey = "AppConfigName"
        static let configFilename = "appConfig"
        static let configFileExt = "plist"
        static let enabledCards = "enabledCardIdentifiers"
        static let backupedAddresses = "backupedAccountAddresses"
        static let savedAddresses = "savedAddresses"
        static let shortPhraseWarnedAddresses = "shortPhraseWarnedAddresses"
    }

    private var config: InternalConfig

    private convenience init?() {
        guard let configName = Bundle.main.object(forInfoDictionaryKey: Constants.infoConfigKey) as? String else {
            ApplicationConfig.logger.error("""
                Please, provide configuration in info.plist under
                \(Constants.infoConfigKey) key
                """)

            return nil
        }

        self.init(configName: configName)
    }

    init?(configName: String) {
        guard let configURL = Bundle.main
            .url(forResource: Constants.configFilename, withExtension: Constants.configFileExt) else {
                ApplicationConfig.logger
                    .error("Please, check that \(Constants.configFilename).\(Constants.configFileExt) exists")
                return nil
        }

        guard let configData = try? Data(contentsOf: configURL) else {
            ApplicationConfig.logger.error("Can't read config data at url \(configURL.absoluteString)")
            return nil
        }

        guard let root = try? PropertyListDecoder().decode([String: InternalConfig].self, from: configData) else {
            ApplicationConfig.logger.error("Can't parse config data at url \(configURL.absoluteString)")
            return nil
        }

        guard let config = root[configName] else {
            ApplicationConfig.logger.error("Can't find configuration with name \(configName)")
            return nil
        }

        self.config = config
    }
}

extension ApplicationConfig: ApplicationConfigProtocol {

    var projectDecentralizedId: String {
        config.projectDecentralizedId
    }

    var notificationDecentralizedId: String {
        config.notificationDecentralizedId
    }

    var notificationOptions: UInt8 {
        config.notificationOptions
    }

    var walletDecentralizedId: String {
        config.walletDecentralizedId
    }

    var didResolverUrl: String {
        config.didResolverUrl
    }

    var decentralizedDomain: String {
        config.decentralizedDomain
    }

    var defaultCurrency: CurrencyItemData {
        config.defaultCurrency
    }

    var soranetExplorerTemplate: String {
        config.soranetExplorerTemplate
    }

    var supportEmail: String {
        "support@sora.org"
    }

    var termsURL: URL {
        URL(string: "https://sora.org/terms")!
    }

    var privacyPolicyURL: URL {
        URL(string: "https://sora.org/privacy")!
    }
    
    var twitterURL: URL {
        URL(string: "https://twitter.com/sora_xor")!
    }
    
    var youtubeURL: URL {
        URL(string: "https://youtube.com/sora_xor")!
    }
    
    var instagramURL: URL {
        URL(string: "https://instagram.com/sora_xor")!
    }
    
    var mediumURL: URL {
        URL(string: "https://medium.com/sora-xor")!
    }
    
    var wikiURL: URL {
        URL(string: "https://wiki.sora.org")!
    }
    
    var announcementsURL: URL {
        URL(string: "https://t.me/sora_announcements")!
    }
    
    var supportURL: URL {
        URL(string: "https://t.me/sorahappiness")!
    }
    
    //swiftlint:disable force_cast
    var version: String {
        let bundle = Bundle(for: ApplicationConfig.self)

        let mainVersion = bundle.infoDictionary?["CFBundleShortVersionString"] as! String
        let buildNumber = bundle.infoDictionary?["CFBundleVersion"] as! String

        return "\(mainVersion).\(buildNumber)"
    }
    //swiftlint:enable force_cast

    var invitationHostURL: URL {
        URL(string: "https://sora-xor.github.io/sora-join-page/")!
    }

    var telegramURL: URL {
        URL(string: "https://t.me/sora_xor")!
    }

    var siteURL: URL {
        URL(string: "https://sora.org")!
    }

    var opensourceURL: URL {
        URL(string: "https://github.com/sora-xor/Sora-iOS")!
    }

    var faqURL: URL {
        URL(string: "https://wiki.sora.org/sora-faq.html")!
    }

    var shareURL: URL {
        URL(string: "https://sora.org/#rec229853503")!
    }

    var combinedTransfersHandlingDelay: TimeInterval { 1800 }

    var polkaswapURL: URL {
        URL(string: "https://polkaswap.io")!
    }

    var parliamentURL: URL {
        URL(string:"https://medium.com/sora-xor/the-sora-parliament-af8184dae384")!
    }

    var rewardsURL: URL {
        URL(string: "https://sora-xor.medium.com/sora-validator-rewards-419320e22df8")!
    }
    var pendingFailureDelay: TimeInterval { 86400 }

    var phishingListURL: URL {
        return URL(string: "https://polkadot.js.org/phishing/address.json")!
    }

    var addressType: SNAddressType {
        return SNAddressType(SettingsManager.shared.externalAddressPrefix ?? 69)
    }

    var defaultChainNodes: Set<ChainNodeModel> {
        Set(SoraNodeConnectionPolicy.bundledMainnetNodes)
    }

    var polkaswapIndexerURL: URL {
        return URL(string: "https://pi.soramitsu.io/graphql")!
    }

    var subqueryUrl: URL {
        return polkaswapIndexerURL
    }
    
    var isDisclamerShown: Bool {
        return UserDefaults.standard.bool(forKey: "isDisclamerShown")
    }
    
    var assetListURL: URL? {
        return URL(string: "https://whitelist.polkaswap2.io/whitelist.json")!
    }

    /// Asset ids the lists hide (`AssetBlacklist`); published next to the whitelist.
    var assetBlacklistURL: URL? {
        return URL(string: "https://whitelist.polkaswap2.io/blacklist.json")!
    }

    var caseName: String {
    #if F_RELEASE
    return "0"
    #else
    return "2"
    #endif
    }

    var nodesURL: URL? {
        // Nodes come from the bundled policy and the validated indexer response.
        nil
    }

    var commonTypesURL: URL? {
        // Preserve this build's reviewed schema without a remote repository dependency.
        let resourcePath: String? = R.file.runtimeSoraJson.path()
        guard let path = resourcePath else { return nil }
        return URL(fileURLWithPath: path)
    }

    var chainListURL: URL? {
        return GitHubUrl.url(suffix: "")
    }
    
    var backupedAccountAddresses: [String] {
        get {
            return UserDefaults.standard.array(forKey: Constants.backupedAddresses) as? [String] ?? []
        }
        set {
            let changed = newValue != backupedAccountAddresses
            UserDefaults.standard.set(newValue, forKey: Constants.backupedAddresses)
            // The Wallet home shows its backup reminder from this list.
            if changed { EventCenter.shared.notify(with: AccountBackuped()) }
        }
    }

    /// Wallets whose 3-, 6- or 9-word phrase warning was closed (`WalletShortPhraseWarning`).
    var shortPhraseWarnedAddresses: [String] {
        get {
            return UserDefaults.standard.array(forKey: Constants.shortPhraseWarnedAddresses) as? [String] ?? []
        }
        set {
            UserDefaults.standard.set(newValue, forKey: Constants.shortPhraseWarnedAddresses)
        }
    }
    
    /// The cards the Wallet home shows for the selected account. A card that
    /// cannot be turned off (Assets) is always included: the 3.9 portfolio
    /// builds had no Assets card and stored lists without it, which would
    /// otherwise hide it for good, as Edit view cannot turn it back on.
    func getAvailableApplicationSections() -> [Int] {
        let defaultIdentifiers = Cards.allCases.filter { $0.defaultState != .disabled }.map { $0.id }
        let lockedIdentifiers = Cards.allCases.filter { $0.defaultState == .unselected }.map { $0.id }

        if let address = SelectedWalletSettings.shared.currentAccount?.address,
           let allAccountConfig = UserDefaults.standard.object(forKey: Constants.enabledCards) as? [String : [Int]],
           let stored = allAccountConfig[address] {
            return stored + lockedIdentifiers.filter { !stored.contains($0) }
        }

        return defaultIdentifiers
    }
    
    func updateAvailableApplicationSections(cards: [Int]) {
        let address = SelectedWalletSettings.shared.currentAccount?.address ?? ""
        var allAccountConfig = (UserDefaults.standard.object(forKey: Constants.enabledCards) as? [String : [Int]]) ?? [:]
        allAccountConfig[address] = cards
        UserDefaults.standard.set(allAccountConfig, forKey: Constants.enabledCards)
    }
    
    func getAvailableBackupedAccounts() -> [String] {
        let shown = UserDefaults.standard.array(forKey: Constants.savedAddresses) as? [String] ?? []
        return Array(WalletBackupRecord.backedUp(shown: shown, drive: backupedAccountAddresses))
    }
    
    /// Called once the owner has the copy: the phrase or seed was uncovered on screen, or the JSON
    /// file was shared. Opening one of those screens is not enough.
    func updateAvailableBackupedAccounts(account: AccountItem) {
        let shown = UserDefaults.standard.array(forKey: Constants.savedAddresses) as? [String] ?? []
        let marked = WalletBackupRecord.adding(account.address, to: shown)
        if marked != shown {
            UserDefaults.standard.set(marked, forKey: Constants.savedAddresses)
            EventCenter.shared.notify(with: AccountBackuped())
        }
    }
    
    /// The settings kept by address for a removed account. The other accounts' stay.
    func forget(address: String) {
        let defaults = UserDefaults.standard
        backupedAccountAddresses = WalletBackupRecord.removing(address, from: backupedAccountAddresses)
        for key in [Constants.savedAddresses, Constants.shortPhraseWarnedAddresses] {
            guard let marks = defaults.array(forKey: key) as? [String], marks.contains(address) else { continue }
            defaults.set(WalletBackupRecord.removing(address, from: marks), forKey: key)
        }
        if var cards = defaults.object(forKey: Constants.enabledCards) as? [String: [Int]],
           cards.removeValue(forKey: address) != nil {
            defaults.set(cards, forKey: Constants.enabledCards)
        }
    }

    var commonConfigUrl: String {
        #if F_RELEASE
        return "https://config.polkaswap2.io/prod/common.json"
        #elseif F_STAGING || F_TEST
        return "https://config.polkaswap2.io/stage/common.json"
        #else
        return "https://config.polkaswap2.io/dev/common.json"
        #endif
    }
    
    var mobileConfigUrl: String {
        #if F_RELEASE
        return "https://config.polkaswap2.io/prod/mobile.json"
        #elseif F_STAGING || F_TEST
        return "https://config.polkaswap2.io/stage/mobile.json"
        #else
        return "https://config.polkaswap2.io/dev/mobile.json"
        #endif
    }
}
//swiftlint:enable line_length


private enum GitHubUrl {

    static var repoPrefix: String {
        #if F_RELEASE
            return "prod"
        #elseif F_STAGING
            return "stage"
        #elseif F_TEST
            return "test"
        #else
            return "dev"
        #endif
    }

    private static var baseUrl: URL? {
        URL(string: "https://raw.githubusercontent.com/sora-xor/")
    }

    private static let defaultBranch = repoPrefix

    static func url(suffix: String, branch: String = defaultBranch) -> URL? {
        baseUrl?.appendingPathComponent(branch).appendingPathComponent(suffix)
    }
}

/// The accounts whose backup reminder the Wallet home no longer shows.
enum WalletBackupRecord {
    /// `shown`: a phrase or seed uncovered, or a JSON file shared. `drive`: a Google Drive backup.
    static func backedUp(shown: [String], drive: [String]) -> Set<String> {
        Set(shown).union(drive)
    }

    static func adding(_ address: String, to marks: [String]) -> [String] {
        marks.contains(address) ? marks : marks + [address]
    }

    static func removing(_ address: String, from marks: [String]) -> [String] {
        marks.filter { $0 != address }
    }
}

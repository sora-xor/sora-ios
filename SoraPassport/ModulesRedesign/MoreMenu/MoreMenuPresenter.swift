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

import SoraFoundation
import SoraKeystore
import SoraUIKit


class MoreMenuSection {
    var id = UUID()
    var items: [MoreMenuItem]
    
    init(items: [MoreMenuItem]) {
        self.items = items
    }
}

extension MoreMenuSection: Hashable {
    
    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
    
    static func == (lhs: MoreMenuSection, rhs: MoreMenuSection) -> Bool {
        lhs.id == rhs.id
    }
}


final class MoreMenuPresenter: MoreMenuPresenterProtocol {
    weak var view: MoreMenuViewProtocol?
    var wireframe: MoreMenuWireframeProtocol!
    
    init() {
        SoramitsuUI.updates.addObserver(self)
        EventCenter.shared.add(observer: self)
    }

    func reload() {
        view?.set(title: R.string.localizable.commonMore(preferredLanguages: languages))
        
        let snapshot = createSnapshot()
        view?.update(snapshot: snapshot)
    }

    private func createSnapshot() -> MoreMenuSnapshot {
        var snapshot = MoreMenuSnapshot()
        
        let sections = [MoreMenuSection(items: firstSection().items + secondSection().items + thirdSection().items)]
        snapshot.appendSections(sections)
        sections.forEach { snapshot.appendItems($0.items, toSection: $0) }
        
        return snapshot
    }

    private func firstSection() -> MoreMenuSection {
        var items: [MoreMenuItem] = []
        let accounts = MoreMenuItem(title: R.string.localizable.settingsCryptoAccounts(preferredLanguages: languages),
                                    subtitle: "",
                                    picture: .icon(image: R.image.iconStar2()!,
                                                   color: .custom(uiColor: Lit.lacquerText)),
                                    onTap: { self.showAccounts() })
        items.append(accounts)
        // An unfinished bridge transfer shows its status here, so it is in sight after a restart.
        let bridge = MoreMenuItem(title: HashiBridgeL10n.title,
                                  subtitle: HashiBridgeFactory.pendingSummary() ?? "",
                                  picture: .icon(image: HashiBridgeGlyph.image(),
                                                 color: .custom(uiColor: Lit.lacquerText)),
                                  onTap: { self.showHashiBridge() })
        items.append(bridge)
        
        return MoreMenuSection(items: items)
    }

    private func secondSection() -> MoreMenuSection {
        var items: [MoreMenuItem] = []
        let nodes = MoreMenuItem(title: R.string.localizable.settingsNodes(preferredLanguages: languages),
                                 subtitle: nodeName(),
                                 picture: .icon(image: R.image.iconNode()!,
                                                color: .custom(uiColor: Lit.lacquerText)),
                                 onTap: { self.showNodes()}
        )
        // "Language" alone: the classic design is light only, so there is no Appearance row.
        let appSettings = MoreMenuItem(title: R.string.localizable.settingsHeaderApp(preferredLanguages: languages),
                                       subtitle: "",
                                       picture: .icon(image: R.image.iconSettingsAltFill()!,
                                                      color: .custom(uiColor: Lit.lacquerText)),
                                       onTap: { self.showAppSettings() }
        )
        let login = MoreMenuItem(title: R.string.localizable.settingsLoginTitle(preferredLanguages: languages),
                                 subtitle: "",
                                 picture: .icon(image: R.image.iconBiometric()!,
                                                color: .custom(uiColor: Lit.lacquerText)),
                                 onTap: { self.showLoginAndSecurity() }
        )
        items.append(nodes)
        items.append(appSettings)
        items.append(login)

        return MoreMenuSection(items: items)
    }

    private func nodeName() -> String {
        let node = ChainRegistryFacade.sharedRegistry.getActiveNode(for: Chain.sora.genesisHash())
        return node?.name ?? ""
    }

    private func thirdSection() -> MoreMenuSection {
        var items: [MoreMenuItem] = []
        let inviteFriends = MoreMenuItem(title: R.string.localizable.settingsInviteTitle(preferredLanguages: .currentLocale) ,
                                         subtitle: "",
                                         picture: .icon(image: R.image.about.support()! ,
                                                        color: .custom(uiColor: Lit.lacquerText)),
                                         onTap: { self.showInviteFriends() }
        )
        let information = MoreMenuItem(title: R.string.localizable.settingsInformationTitle(preferredLanguages: languages),
                                       subtitle: "",
                                       picture: .icon(image: R.image.iconInfo()!,
                                                      color: .custom(uiColor: Lit.lacquerText)),
                                       onTap: { self.showInformation() }
        )
        
        items.append(inviteFriends)
        items.append(information)
        
        return MoreMenuSection(items: items)
    }

    func showAppSettings() {
        performWalletUI { [weak self] in self?.wireframe.showAppSettings(from: self?.view) }
    }

    func showAccounts() {
        performWalletUI { [weak self] in self?.wireframe.showChangeAccountView(from: self?.view) }
    }

    func showPolkamarkt() {
        performWalletUI { [weak self] in self?.wireframe.showPolkamarkt(from: self?.view) }
    }

    func showNodes() {
        performWalletUI { [weak self] in self?.wireframe.showNodes(from: self?.view) }
    }

    func showHashiBridge() {
        performWalletUI { [weak self] in self?.wireframe.showHashiBridge(from: self?.view) }
    }

    func showInviteFriends() {
        performWalletUI { [weak self] in self?.wireframe.showFriendsView(from: self?.view) }
    }

    func showInformation() {
        performWalletUI { [weak self] in self?.wireframe.showInformation(from: self?.view) }
    }

    func showLoginAndSecurity() {
        performWalletUI { [weak self] in self?.wireframe.showSecurity(from: self?.view) }
    }
}

extension MoreMenuPresenter: Localizable {
    private var languages: [String]? {
        localizationManager?.preferredLocalizations
    }

    func applyLocalization() {
        reload()
    }
}

extension MoreMenuPresenter: EventVisitorProtocol {
    func processChainsUpdated(event: ChainsUpdatedEvent) {
        DispatchQueue.main.async { [weak self] in
            self?.reload()
        }
    }
    
    func processLanguageChanged(event: LanguageChanged) {
        DispatchQueue.main.async { [weak self] in
            self?.view?.refreshNavigationBar()
        }
    }
}

extension MoreMenuPresenter: SoramitsuObserver {
    func styleDidChange(options: UpdateOptions) {
        DispatchQueue.main.async { [weak self] in
            self?.view?.refreshNavigationBar()
        }
    }
}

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
import SoraUIKit

import RobinHood
import SoraFoundation
import sorawallet
import Combine

final class PoolDetailsViewModel {
    @Published var snapshot: PoolDetailsSnapshot = PoolDetailsSnapshot()
    var snapshotPublisher: Published<PoolDetailsSnapshot>.Publisher { $snapshot }
    
    private var cancellables: Set<AnyCancellable> = []
    private var catalogTask: Task<Void, Never>?
    private var subscriptionTask: Task<Void, Never>?
    private var loadID = UUID()
    
    var dismiss: (() -> Void)?
    var dismissHandler: (() -> Void)?
    weak var view: PoolDetailsViewProtocol?
    
    private var apyService: APYServiceProtocol
    private var fiatService: FiatServiceProtocol
    private var wireframe: PoolDetailsWireframeProtocol?
    private let farmingService: DemeterFarmingServiceProtocol
    private let itemFactory = PoolDetailsItemFactory()
    private let poolDetailsService: PoolDetailsItemServiceProtocol
    
    private var poolsService: PoolsServiceInputProtocol?
    private var poolInfo: PoolInfo
    
    private let assetManager: AssetManagerProtocol
    private let detailsFactory: DetailViewModelFactoryProtocol
    private var isDeletedPool = false
    
    private var detailsContent: [Farm] = []
    private let userFarmService: UserFarmsServiceProtocol

    init(
        wireframe: PoolDetailsWireframeProtocol?,
        poolInfo: PoolInfo,
        fiatService: FiatServiceProtocol,
        poolsService: PoolsServiceInputProtocol?,
        assetManager: AssetManagerProtocol,
        detailsFactory: DetailViewModelFactoryProtocol,
        farmingService: DemeterFarmingServiceProtocol,
        poolDetailsService: PoolDetailsItemServiceProtocol,
        userFarmService: UserFarmsServiceProtocol
    ) {
        self.poolInfo = poolInfo
        self.apyService = APYService.shared
        self.fiatService = fiatService
        self.wireframe = wireframe
        self.assetManager = assetManager
        self.detailsFactory = detailsFactory
        self.farmingService = farmingService
        self.poolDetailsService = poolDetailsService
        self.userFarmService = userFarmService
        self.poolsService = poolsService
        self.poolsService?.appendDelegate(delegate: self)
    }
    
    deinit {
        catalogTask?.cancel()
        subscriptionTask?.cancel()
    }
    
    func dismissIfNeeded() {
        if isDeletedPool {
            dismiss?()
        }
    }
}

extension PoolDetailsViewModel: PoolDetailsViewModelProtocol {
    func viewDidLoad() {
        catalogTask?.cancel()
        subscriptionTask?.cancel()
        cancellables.removeAll()
        let requestID = UUID()
        loadID = requestID
        snapshot = createSnapshot(with: poolInfo, farms: poolInfo.farms)
        let farmingService = farmingService
        catalogTask = Task { @MainActor [weak self] in
            let farms = (try? await farmingService.getAllFarms()) ?? []
            guard let self, !Task.isCancelled, loadID == requestID else { return }
            detailsContent = farms.filter {
                $0.baseAsset?.assetId == self.poolInfo.baseAssetId &&
                $0.poolAsset?.assetId == self.poolInfo.targetAssetId
            }
            snapshot = createSnapshot(with: poolInfo, farms: poolInfo.farms)
            poolDetailsService.setup(with: poolInfo)
        }
        let userFarmService = userFarmService
        subscriptionTask = Task { @MainActor [weak self] in
            let publisher = await userFarmService.userFarms
            guard let self, !Task.isCancelled, loadID == requestID else { return }
            publisher.receive(on: DispatchQueue.main)
                .sink { [weak self] values in
                    guard let self, loadID == requestID else { return }
                    let matching = values.filter {
                        $0.baseAssetId == self.poolInfo.baseAssetId &&
                        $0.poolAssetId == self.poolInfo.targetAssetId
                    }
                    poolInfo.farms = matching
                    snapshot = createSnapshot(with: poolInfo, farms: matching)
                    poolDetailsService.setup(with: poolInfo)
                }.store(in: &cancellables)
            try? await userFarmService.subscribeUserFarms(
                to: poolInfo.baseAssetId, targetAssetId: poolInfo.targetAssetId
            )
        }
    }

    private func createSnapshot(with poolInfo: PoolInfo, farms: [UserFarm]) -> PoolDetailsSnapshot {
        var snapshot = PoolDetailsSnapshot()
        
        let sections = [ contentSection(with: poolInfo, userFarms: farms) ]
        snapshot.appendSections(sections)
        sections.forEach { snapshot.appendItems($0.items, toSection: $0) }
        
        return snapshot
    }
    
    private func contentSection(with poolInfo: PoolInfo, userFarms: [UserFarm]) -> PoolDetailsSection {
        var items: [PoolDetailsSectionItem] = []
        
        let poolDetailsItem = itemFactory.createPoolDetailsItem(with: assetManager,
                                                                poolInfo: poolInfo,
                                                                detailsFactory: detailsFactory,
                                                                viewModel: self,
                                                                farms: userFarms,
                                                                service: poolDetailsService)
        
        items.append(contentsOf: [
            .details(poolDetailsItem),
            .space(SoramitsuTableViewSpacerItem(space: 8, color: .custom(uiColor: .clear)))
        ])
        
        if !userFarms.isEmpty {
            let farmViewModels = itemFactory.farmsItem(
                with: assetManager,
                poolInfo: poolInfo,
                farms: detailsContent
            )
            let activeFarmsItem = FarmListItem(
                title: R.string.localizable.poolDetailsActiveFarms(preferredLanguages: .currentLocale),
                farmViewModels: farmViewModels
            ) { [weak self] id in
                guard let self, let farm = self.stakedFarm(with: id) else { return }
                performWalletUI { [weak self] in
                    guard let self else { return }
                    self.wireframe?.showFarmDetails(
                        on: self.view?.controller,
                        poolsService: self.poolsService,
                        fiatService: self.fiatService,
                        assetManager: self.assetManager,
                        farmingService: self.farmingService,
                        poolInfo: self.poolInfo,
                        farm: farm
                    )
                }
            }
            
            items.append(contentsOf: [
                .staked(activeFarmsItem),
                .space(SoramitsuTableViewSpacerItem(space: 8, color: .custom(uiColor: .clear)))
            ])
        }
        
        let userFarmIds = userFarms.map { $0.id }
        let offerToStakeFarms = detailsContent.filter { !userFarmIds.contains($0.id) && !$0.isRemoved }
        if !offerToStakeFarms.isEmpty {
            let farmViewModels = itemFactory.farmsItem(with: offerToStakeFarms)
            
            let stakeItem = FarmListItem(
                title: R.string.localizable.polkaswapPoolFarmsTitle(preferredLanguages: .currentLocale),
                farmViewModels: farmViewModels
            ) { [weak self] id in
                guard let self, let farm = offerToStakeFarms.first(where: { $0.id == id }) else { return }
                performWalletUI { [weak self] in
                    guard let self else { return }
                    self.wireframe?.showFarmDetails(
                        on: self.view?.controller,
                        poolsService: self.poolsService,
                        fiatService: self.fiatService,
                        assetManager: self.assetManager,
                        farmingService: self.farmingService,
                        poolInfo: self.poolInfo,
                        farm: farm
                    )
                }
            }
            
            items.append(.staked(stakeItem))
        }
        
        return PoolDetailsSection(items: items)
    }
    
    /// The farm of one of the account's own stakes: its catalog entry, or, when the catalog has none,
    /// what the stake itself says. A stake always leads to the screen where it can be withdrawn.
    private func stakedFarm(with id: String) -> Farm? {
        detailsContent.first { $0.id == id } ??
            poolInfo.farms.first { $0.id == id }.map { Farm(of: $0, assetManager: assetManager) }
    }

    func apyInfoButtonTapped() {
        wireframe?.present(
            message: R.string.localizable.polkaswapSbApyInfo(),
            title: Constants.apyTitle,
            closeAction: R.string.localizable.commonOk(),
            from: view
        )
    }
    
    func dismissed() {
        dismissHandler?()
    }
    
    func infoButtonTapped(with type: Liquidity.TransactionLiquidityType) {
        performWalletUI { [weak self] in
            guard let self else { return }
            wireframe?.showLiquidity(on: view?.controller,
                                     poolInfo: poolInfo,
                                     farms: poolInfo.farms,
                                     type: type,
                                     assetManager: assetManager,
                                     poolsService: poolsService,
                                     fiatService: fiatService,
                                     farmingService: farmingService,
                                     completionHandler: dismissIfNeeded)
        }
    }
}

extension PoolDetailsViewModel: PoolsServiceOutput {
    func loaded(pools: [PoolInfo]) {
        guard let pool = pools.first(where: { $0.baseAssetId == self.poolInfo.baseAssetId && $0.targetAssetId == poolInfo.targetAssetId }) else {
            isDeletedPool = true
            dismiss?()
            return
        }

        isDeletedPool = false
        poolInfo = pool
        snapshot = createSnapshot(with: pool, farms: pool.farms)
        poolDetailsService.setup(with: pool)
    }
}

extension String {
    func components(withMaxLength length: Int) -> [String] {
        return stride(from: 0, to: self.count, by: length).map {
            let start = self.index(self.startIndex, offsetBy: $0)
            let end = self.index(start, offsetBy: length, limitedBy: self.endIndex) ?? self.endIndex
            return String(self[start..<end])
        }
    }
}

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
import SoraUIKit

import sorawallet
import Combine

final class InputSendInfoViewModel {

    enum Input {
        case choiseAsset
        case createQr
    }

    enum Output { }
    
    @Published var address: String?
    @Published var username: String?
    @Published var assetSymbol: String?
    @Published var assetImage: UIImage?
    @Published var balanceFiatText: String?
    @Published var inputedFiatAmountText: String?
    @Published var state: InputFieldState?
    
    var assetBalance: BalanceData = BalanceData(identifier: WalletAssetId.xor.rawValue, balance: AmountDecimal(value: 0)) {
        didSet {
            balanceFiatText = setupFullBalanceText(from: assetBalance)
        }
   }
    
    var asset: AssetInfo? {
        didSet {
            guard let asset else {
                assetImage = nil
                assetSymbol = nil
                balanceFiatText = nil
                inputedFiatAmountText = nil
                return
            }
            assetImage = WalletUX.amountFieldIcon(for: asset)
            assetSymbol = asset.symbol
            inputedFiatAmountText = setupInputedFiatText(from: inputedAmount, assetId: asset.assetId)
            setupBalanceDataProvider()
        }
    }
    
    var inputedAmount: Decimal = 0 {
        didSet {
            guard let asset = asset else { return }
            inputedFiatAmountText = setupInputedFiatText(from: inputedAmount, assetId: asset.assetId)
        }
    }
    
    private var prices = FiatPriceLookup()
    var fiatData: [PIExactFiatData] {
        get { prices.data }
        set {
            prices = FiatPriceLookup(newValue)
            guard let asset = asset else { return }
            balanceFiatText = setupFullBalanceText(from: assetBalance)
            inputedFiatAmountText = setupInputedFiatText(from: inputedAmount, assetId: asset.assetId)
        }
    }

    weak var fiatService: FiatServiceProtocol?
    weak var assetManager: AssetManagerProtocol?
    weak var assetsProvider: AssetProviderProtocol?

    private var balanceUnavailable = false
    private weak var wireframe: GenerateQRWireframeProtocol?
    private let accountId: String
    private let originalAddress: String
    private let isCurrent: () -> Bool
    private var selectionID: UUID?
    private var qrEncoder: WalletQREncoderProtocol
    private var sharingFactory: AccountShareFactoryProtocol
    private let marketCapService: MarketCapServiceProtocol
    private var pricesObservation: PIPricesObservation?
    private var priceTask: Task<Void, Never>?
    
    init(
        address: String,
        accountId: String,
        username: String,
        fiatService: FiatServiceProtocol?,
        assetManager: AssetManagerProtocol?,
        assetsProvider: AssetProviderProtocol?,
        wireframe: GenerateQRWireframeProtocol?,
        qrEncoder: WalletQREncoderProtocol,
        sharingFactory: AccountShareFactoryProtocol,
        marketCapService: MarketCapServiceProtocol,
        isCurrent: @escaping () -> Bool = { true }
    ) {
        self.originalAddress = address
        self.isCurrent = isCurrent
        self.address = address
        self.accountId = accountId
        self.username = username
        self.fiatService = fiatService
        self.assetManager = assetManager
        self.assetsProvider = assetsProvider
        self.wireframe = wireframe
        self.qrEncoder = qrEncoder
        self.sharingFactory = sharingFactory
        self.marketCapService = marketCapService
    }

    deinit {
        priceTask?.cancel()
        if pricesObservation != nil { assetsProvider?.remove(observer: self) }
    }
    
    var precisionHint: String? {
        guard let asset, !inputedAmount.isNaN, inputedAmount > 0,
              let precision = Int16(exactly: asset.precision),
              inputedAmount.exactSubstrateAmount(precision: precision) == nil else { return nil }
        return WalletUX.decimalLimit(Int(precision))
    }

    var canCreateRequest: Bool {
        guard isCurrent(), assetManager != nil, fiatService != nil, let asset,
              let address, address == originalAddress, !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let precision = Int16(exactly: asset.precision) else { return false }
        return inputedAmount.exactSubstrateAmount(precision: precision) != nil
    }

    func transform(input: AnyPublisher<Input, Never>) -> AnyPublisher<Output, Never> {
        input.compactMap { [weak self] event -> Output? in
            self?.handle(event)
            return nil
        }.eraseToAnyPublisher()
    }

    private func handle(_ event: Input) {
        guard let assetManager, let fiatService else { return }
        switch event {
        case .choiseAsset:
            guard isCurrent() else { return }
            let id = UUID()
            selectionID = id
            let assets = assetManager.getAssetList() ?? []
            let factory = AssetViewModelFactory(walletAssets: assets,
                                                assetManager: assetManager,
                                                fiatService: fiatService,
                                                selectedAssetId: asset?.assetId)
            wireframe?.showAssetSelection(assetManager: assetManager,
                                          fiatService: fiatService,
                                          assetViewModelFactory: factory,
                                          assetsProvider: assetsProvider,
                                          assetIds: assets.map { $0.assetId },
                                          marketCapService: marketCapService) { [weak self] selected in
                guard let self, selectionID == id else { return }
                selectionID = nil
                guard isCurrent() else { return }
                asset = assetManager.assetInfo(for: selected)
            }
        case .createQr:
            guard canCreateRequest, let asset, let address else { return }
            wireframe?.showReceive(selectedAsset: asset, accountId: accountId, address: address,
                                   amount: AmountDecimal(value: inputedAmount), qrEncoder: qrEncoder,
                                   sharingFactory: sharingFactory, fiatService: fiatService,
                                   assetProvider: assetsProvider, assetManager: assetManager)
        }
    }

    func viewDidLoad() {
        guard pricesObservation == nil else { return }
        asset = assetManager?.assetInfo(for: WalletAssetId.xor.rawValue)
        
        loadFiat()
        // The first answer can be the catalog of an earlier day, served at
        // once while PI is read. Ask again when that read ends.
        pricesObservation = PIPricesObservation { [weak self] in
            self?.loadFiat()
        }

        assetsProvider?.add(observer: self)
    }

    private func loadFiat() {
        priceTask?.cancel()
        priceTask = Task { @MainActor [weak self, fiatService] in
            let loaded = await fiatService?.getFiat() ?? []
            guard !Task.isCancelled else { return }
            self?.fiatData = loaded
        }
    }
    
    func setupBalanceDataProvider() {
        guard let asset else { return }
        let balance = assetsProvider?.availableBalance(for: asset.assetId)
        balanceUnavailable = balance == nil
        assetBalance = balance ?? BalanceData(identifier: asset.assetId, balance: AmountDecimal(value: 0))
    }

    func setupFullBalanceText(from balanceData: BalanceData) -> String {
        guard !balanceUnavailable else { return WalletUX.balanceUnavailableText }
        let assetId = assetManager?.assetInfo(for: balanceData.identifier)?.assetId
        return WalletUX.heldBalanceText(balanceData.balance.decimalValue,
                                        price: assetId.flatMap { prices.price(for: $0) })
    }
    
    func setupInputedFiatText(from inputedAmount: Decimal, assetId: String) -> String {
        guard !inputedAmount.isNaN, inputedAmount > 0, let asset = assetManager?.assetInfo(for: assetId) else { return "" }
        let price = prices.price(for: asset.assetId)
        return WalletUX.balanceFiatText(amount: inputedAmount, price: price)
    }
}

extension InputSendInfoViewModel: AssetProviderObserverProtocol {
    func processBalance(data: [BalanceData]) {
        if Thread.isMainThread {
            setupBalanceDataProvider()
        } else {
            DispatchQueue.main.async { [weak self] in self?.setupBalanceDataProvider() }
        }
    }
}

extension InputSendInfoViewModel: FiatServiceObserverProtocol {
    func processFiat(data: [PIExactFiatData]) {
        if Thread.isMainThread {
            priceTask?.cancel()
            fiatData = data
        } else {
            DispatchQueue.main.async { [weak self] in self?.processFiat(data: data) }
        }
    }
}

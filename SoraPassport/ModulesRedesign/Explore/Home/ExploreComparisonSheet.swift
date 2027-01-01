// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

import Combine
import SoraUIKit
import UIKit

struct ExploreComparisonSource {
    let stats: StatsStore
    let updates: AnyPublisher<ExploreComparison, Never>
}

/// Keep identities separate from symbols and ranks. Refreshing a price must not change the pair.
struct ExploreComparison: Equatable {
    let assets: [ExploreAssetViewModel]
    let pools: [ExplorePoolViewModel]

    func pair(keeping ids: [String]) -> [ExploreAssetViewModel] {
        var taken = Set<String>()
        let preferred = ids.compactMap { id in assets.first { $0.assetId == id } }
        var pair: [ExploreAssetViewModel] = []
        for token in preferred + assets {
            guard let id = token.assetId, !id.isEmpty, taken.insert(id).inserted else { continue }
            pair.append(token)
            if pair.count == 2 { break }
        }
        return pair
    }

    /// Include the ID when symbols repeat. Some asset IDs also share a prefix and suffix.
    func identifier(for asset: ExploreAssetViewModel, always: Bool = false) -> String? {
        guard let id = asset.assetId else { return nil }
        let short = PortfolioFormat.shortAddress(id)
        var repeated = false
        for other in assets where other.symbol == asset.symbol {
            guard let otherID = other.assetId, otherID != id else { continue }
            repeated = true
            if PortfolioFormat.shortAddress(otherID) == short { return id }
        }
        return always || repeated ? short : nil
    }

    func pools(for id: String) -> [ExplorePoolViewModel] {
        pools.filter { $0.poolId != nil && ($0.baseAssetId == id || $0.targetAssetId == id) }
            .sorted { ($0.tvlUSD ?? -1) > ($1.tvlUSD ?? -1) }
    }
}

final class ExploreComparisonSheet: PortfolioSheetViewController {
    var source: ExploreComparisonSource?
    var onPool: ((ExplorePoolViewModel) -> Void)?
    private var subscription: AnyCancellable?
    private var read: Task<Void, Never>?
    private var catalog = ExploreComparison(assets: [], pools: [])
    private var pair: [ExploreAssetViewModel] = []
    private var range = StatsRange.month
    private var history: [String: PriceHistory] = [:]
    private var daily: [String: PriceHistory] = [:]
    private var loading = true

    deinit { read?.cancel() }

    override func viewDidLoad() {
        super.viewDidLoad()
        subscription = source?.updates.sink { [weak self] update in
            guard let self else { return }
            let old = self.pair.compactMap(\.assetId)
            self.catalog = update
            self.pair = update.pair(keeping: old)
            if self.pair.compactMap(\.assetId) != old { self.load() } else { self.rebuild() }
        }
    }

    private func load() {
        read?.cancel()
        let ids = pair.compactMap(\.assetId)
        let range = self.range
        history = [:]
        daily = [:]
        loading = ids.count == 2
        rebuild()
        guard loading, let store = source?.stats else { return }
        read = Task { [weak self] in
            async let prices = store.history(of: ids, range: range)
            async let hours = store.history(of: ids, range: .day)
            let result = await (prices, hours)
            guard let self, !Task.isCancelled else { return }
            self.history = result.0
            self.daily = result.1
            self.loading = false
            self.rebuild()
        }
    }

    override func buildContent() {
        guard pair.count == 2 else {
            contentStack.addArrangedSubview(paragraph(WalletUX.text("Select two tokens")))
            return
        }
        let selectors = pair.enumerated().map { index, asset in
            let button = UIButton(type: .system)
            var config = UIButton.Configuration.filled()
            // The system's tinted style is blue here; this is the same fill as the sheet's close button.
            config.baseBackgroundColor = PortfolioTheme.tokens.surfaceVariant
            config.image = UIImage(systemName: "chevron.down")
            config.imagePlacement = .trailing
            config.imagePadding = 6
            config.title = asset.symbol ?? asset.title
            config.baseForegroundColor = Lit.lacquerText
            config.cornerStyle = .capsule
            button.configuration = config
            button.accessibilityIdentifier = "compare.token.\(index)"
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
            button.addAction(UIAction { [weak self] _ in self?.choose(index) }, for: .touchUpInside)
            return button
        }
        row(selectors)
        row(pair.map { asset in
            let logo = UIImageView(image: asset.logo(28))
            logo.accessibilityIdentifier = "compare.logo"
            logo.setContentHuggingPriority(.required, for: .horizontal)
            logo.setContentCompressionResistancePriority(.required, for: .horizontal)
            let name = UIStackView(arrangedSubviews: [
                logo, paragraph([asset.title, catalog.identifier(for: asset)].compactMap { $0 }.joined(separator: "\n"))
            ])
            name.alignment = .center
            name.spacing = 8
            return name
        })
        let control = LitRangeControl(titles: StatsRange.allCases.map { $0.title() },
                                      spoken: StatsRange.allCases.map { $0.spoken() },
                                      selected: StatsRange.allCases.firstIndex(of: range) ?? 0)
        control.addAction(UIAction { [weak self, weak control] _ in
            guard let self, let control else { return }
            self.range = StatsRange.allCases[control.selectedIndex]
            self.load()
        }, for: .valueChanged)
        contentStack.addArrangedSubview(control)
        let now = Date()
        row(pair.map { chart(for: $0, now: now) })
        figures("Volume (24h)", pair.map { asset in
            let hours = daily[asset.assetId ?? ""]?.points ?? []
            return PriceDay(hours, current: nil, now: now)?.volumeUSD.map(StatsFormat.compactFiat) ?? (loading ? "…" : "—")
        })
        figures("Liquidity", pair.map { $0.liquidityUSD.map { StatsFormat.compactFiat(NSDecimalNumber(decimal: $0).doubleValue) } ?? "—" })
        contentStack.addArrangedSubview(eyebrow(R.string.localizable.commonPools(preferredLanguages: .currentLocale)))
        row(pair.map { poolList(for: $0.assetId ?? "") })
    }

    private func row(_ views: [UIView]) {
        let stack = UIStackView(arrangedSubviews: views)
        stack.distribution = .fillEqually
        stack.alignment = .top
        stack.spacing = 16
        contentStack.addArrangedSubview(stack)
    }

    private func figures(_ key: String, _ values: [String]) {
        let name = WalletUX.text(key)
        contentStack.addArrangedSubview(eyebrow(name))
        row(values.enumerated().map { index, value in
            let label = paragraph(value, color: PortfolioTheme.textPrimary)
            label.accessibilityLabel = [pair[index].symbol, name, value].compactMap { $0 }.joined(separator: ", ")
            return label
        })
    }

    private func chart(for asset: ExploreAssetViewModel, now: Date) -> UIView {
        let id = asset.assetId ?? ""
        let symbol = asset.symbol ?? ""
        let current = asset.priceUSD.flatMap { $0 > 0 ? NSDecimalNumber(decimal: $0).doubleValue : nil }
        let series = ValueSeries.price(history[id]?.points ?? [], range: range, current: current, now: now)
        let model = StatsChartModel(selected: range, range: range, series: series)
        let price = current.map(TokenStatsView.priceText) ?? "—"
        let figure = paragraph(price, color: PortfolioTheme.textPrimary)
        let change = series.isDrawable ? series.relativeChange.map(StatsFormat.percent) ?? "—" : (loading ? "…" : "—")
        let detail = paragraph(change)
        let chart = LitLineChart()
        chart.heightAnchor.constraint(equalToConstant: 86).isActive = true
        chart.isWaiting = loading
        chart.set(series.isDrawable ? model.points : [], animated: false)
        chart.isAccessibilityElement = series.isDrawable
        chart.accessibilityLabel = StatsSpeech.summary(symbol, model, value: TokenStatsView.priceText)
        chart.chartDescription = { StatsSpeech.graph(symbol, model, value: TokenStatsView.priceText) }
        chart.onScrub = { index in
            guard let index, series.points.indices.contains(index) else {
                figure.text = price
                detail.text = change
                return
            }
            let point = series.points[index]
            figure.text = TokenStatsView.priceText(point.value)
            detail.text = StatsFormat.moment(point.time, range: model.range)
        }
        let stack = UIStackView(arrangedSubviews: [figure, chart, detail])
        stack.axis = .vertical
        stack.spacing = 4
        return stack
    }

    private func poolList(for id: String) -> UIView {
        let pools = catalog.pools(for: id)
        let stack = UIStackView()
        stack.axis = .vertical
        if pools.isEmpty {
            let known = catalog.pools.contains { $0.poolId != nil }
            stack.addArrangedSubview(paragraph(known ? "0" : "—"))
        }
        for pool in pools.prefix(3) {
            let button = UIButton(type: .system)
            var config = UIButton.Configuration.plain()
            config.baseForegroundColor = Lit.lacquerText
            config.title = pool.title
            config.subtitle = pool.tvl
            config.image = UIImage.coins([pool.baseAssetIcon, pool.targetAssetIcon].compactMap { $0 }, side: 22)
            config.imagePadding = 6
            config.contentInsets = .init(top: 6, leading: 0, bottom: 6, trailing: 0)
            button.configuration = config
            button.contentHorizontalAlignment = .leading
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
            button.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                self.dismiss(animated: true) { [onPool = self.onPool] in onPool?(pool) }
            }, for: .touchUpInside)
            stack.addArrangedSubview(button)
        }
        return stack
    }

    private func choose(_ index: Int) {
        let picker = ComparisonTokenPicker(style: .insetGrouped)
        picker.catalog = catalog
        picker.tokens = catalog.assets.filter { $0.assetId?.isEmpty == false && $0.assetId != pair[1 - index].assetId }
        picker.pick = { [weak self] id in
            guard let self, self.pair.count == 2, self.pair[1 - index].assetId != id,
                  let token = self.catalog.assets.first(where: { $0.assetId == id }) else { return }
            self.pair[index] = token
            self.load()
        }
        present(UINavigationController(rootViewController: picker), animated: true)
    }
}

final class ComparisonTokenPicker: UITableViewController, UISearchResultsUpdating {
    var catalog = ExploreComparison(assets: [], pools: [])
    var tokens: [ExploreAssetViewModel] = []
    var pick: ((String) -> Void)?
    private var matches: [ExploreAssetViewModel] = []

    override func viewDidLoad() {
        super.viewDidLoad()
        title = WalletUX.text("Choose a token")
        navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })
        let search = UISearchController(searchResultsController: nil)
        search.obscuresBackgroundDuringPresentation = false
        search.searchResultsUpdater = self
        navigationItem.searchController = search
        navigationItem.hidesSearchBarWhenScrolling = false
        definesPresentationContext = true
        matches = tokens
    }

    func updateSearchResults(for searchController: UISearchController) {
        let query = (searchController.searchBar.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        matches = tokens.filter { token in
            query.isEmpty || [token.symbol, token.title, token.assetId].contains { $0?.localizedCaseInsensitiveContains(query) == true }
        }
        tableView.reloadData()
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { matches.count }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "asset") ?? UITableViewCell(style: .subtitle, reuseIdentifier: "asset")
        let asset = matches[indexPath.row]
        cell.imageView?.image = asset.logo(36)
        cell.textLabel?.text = asset.symbol
        cell.detailTextLabel?.numberOfLines = 0
        cell.detailTextLabel?.text = [asset.title, catalog.identifier(for: asset, always: true)].compactMap { $0 }.joined(separator: " · ")
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        guard let id = matches[indexPath.row].assetId else { return }
        navigationController?.presentingViewController?.dismiss(animated: true) { [pick] in pick?(id) }
    }
}

private extension ExploreAssetViewModel {
    func logo(_ side: CGFloat) -> UIImage? {
        let image = icon ?? WalletUX.fallbackIcon(for: assetId ?? "").map { $0.isSymbolImage ? $0.withTintColor(WalletUX.secondary) : $0 }
        return image.flatMap { UIImage.coins([$0], side: side) }
    }
}

private extension UIImage {
    /// Round token logos side by side, each `side` points wide.
    static func coins(_ logos: [UIImage], side: CGFloat) -> UIImage? {
        guard !logos.isEmpty else { return nil }
        let step = side * 0.72
        let size = CGSize(width: side + step * CGFloat(logos.count - 1), height: side)
        return UIGraphicsImageRenderer(size: size).image { context in
            for (index, logo) in logos.enumerated().reversed() {
                let disc = CGRect(x: step * CGFloat(index), y: 0, width: side, height: side)
                context.cgContext.saveGState()
                UIBezierPath(ovalIn: disc).addClip()
                logo.draw(in: disc)
                context.cgContext.restoreGState()
            }
        }.withRenderingMode(.alwaysOriginal)
    }
}

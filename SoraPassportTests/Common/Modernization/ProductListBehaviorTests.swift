// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0
import BigInt
import RobinHood
import SoraFoundation
import SoraUIKit
import SSFUtils
import CoreText
import UIKit
import XCTest
@testable import SoraPassport

/// `label` shows its whole text, never "…": every line fits its width at the smallest scale it may
/// shrink to, a wrapping label's lines fit its height, and no word is broken.
@MainActor
func assertLabelShowsAllItsText(_ label: UILabel, _ context: String = "", file: StaticString = #filePath, line: UInt = #line) {
    let font: UIFont = label.font
    let text = label.attributedText ?? NSAttributedString(string: label.text ?? "", attributes: [.font: font])
    guard text.length > 0, !text.string.trimmingCharacters(in: .whitespaces).isEmpty else { return }
    XCTAssertGreaterThan(label.bounds.width, 0, "\(text.string) \(context)", file: file, line: line)
    let scale = label.adjustsFontSizeToFitWidth ? label.minimumScaleFactor : 1
    let attributes = text.attributes(at: 0, effectiveRange: nil)
    func width(_ piece: String) -> CGFloat {
        drawnWidth(NSAttributedString(string: piece, attributes: attributes).size().width * scale, in: label)
    }
    let style = attributes[.paragraphStyle] as? NSParagraphStyle
    // A kit label's paragraph style decides: truncating keeps each line whole. A plain multi-line label
    // wraps between words. Lines broken by hand are measured one by one.
    let truncatingParagraph = label is SoramitsuLabel && (style?.lineBreakMode ?? .byTruncatingTail) != .byWordWrapping
    let wraps = label.numberOfLines != 1 && !text.string.contains("\n") && !truncatingParagraph
    // A number wider than its row on purpose runs on from line to line (character wrapping, no line limit):
    // all of it is shown when the label is as tall as its wrapped lines.
    let breaksInsideWords = label.numberOfLines == 0
        && (label.lineBreakMode == .byCharWrapping || style?.lineBreakMode == .byCharWrapping)
    if breaksInsideWords {
        let measuring = NSMutableAttributedString(attributedString: text)
        let wrapping = NSMutableParagraphStyle()
        wrapping.lineBreakMode = .byCharWrapping
        measuring.addAttribute(.paragraphStyle, value: wrapping, range: NSRange(location: 0, length: measuring.length))
        let needed = ceil(measuring.boundingRect(with: CGSize(width: label.bounds.width, height: .greatestFiniteMagnitude),
                                                 options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil).height)
        XCTAssertLessThanOrEqual(needed, label.bounds.height + 1,
                                 "\(text.string) wraps past \(label.bounds.height) pt \(context)", file: file, line: line)
        return
    }
    if wraps {
        func height(at factor: CGFloat) -> CGFloat {
            let measuring = NSMutableAttributedString(attributedString: text)
            let wrapping = NSMutableParagraphStyle()
            wrapping.lineBreakMode = .byWordWrapping
            measuring.addAttribute(.paragraphStyle, value: wrapping, range: NSRange(location: 0, length: measuring.length))
            measuring.enumerateAttribute(.font, in: NSRange(location: 0, length: measuring.length)) { value, range, _ in
                let current = (value as? UIFont) ?? font
                measuring.addAttribute(.font, value: current.withSize(current.pointSize * factor), range: range)
            }
            return ceil(measuring.boundingRect(with: CGSize(width: label.bounds.width, height: .greatestFiniteMagnitude),
                                               options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil).height)
        }
        XCTAssertTrue(height(at: 1) <= label.bounds.height + 1 || height(at: scale) <= label.bounds.height + 1,
                      "\(text.string) wraps past \(label.bounds.height) pt \(context)", file: file, line: line)
        for word in text.string.components(separatedBy: .whitespacesAndNewlines) where !word.isEmpty {
            XCTAssertLessThanOrEqual(width(word), label.bounds.width + 0.01, "\(word) is broken \(context)", file: file, line: line)
        }
    } else {
        let lines = text.string.components(separatedBy: "\n")
        if label.numberOfLines > 0 {
            XCTAssertLessThanOrEqual(lines.count, label.numberOfLines, "\(text.string) \(context)", file: file, line: line)
        }
        for piece in lines {
            XCTAssertLessThanOrEqual(width(piece), label.bounds.width + 0.01,
                                     "\(piece) is cut in \(label.bounds.width) pt \(context)", file: file, line: line)
        }
    }
}

/// The width a label takes for text `width` points wide: rounded up to whole pixels, as UIKit sizes a
/// label, not to whole points (a label 95.33 points wide holds text 95.2 points wide).
@MainActor
func drawnWidth(_ width: CGFloat, in label: UILabel) -> CGFloat {
    let pixels = label.window?.screen.scale ?? label.traitCollection.displayScale
    let scale = pixels > 0 ? pixels : UIScreen.main.scale
    return ceil(width * scale - 0.001) / scale
}

/// `label` draws every line of its text whole at the size it is set in: none is wider than the label,
/// so nothing is left to the label's own shrinking, and nothing is cut.
@MainActor
func assertLabelDrawsItsLinesAtItsOwnSize(_ label: UILabel, _ context: String = "", file: StaticString = #filePath, line: UInt = #line) {
    guard let text = label.attributedText, text.length > 0 else { return XCTFail("no text \(context)", file: file, line: line) }
    let attributes = text.attributes(at: 0, effectiveRange: nil)
    let lines = text.string.components(separatedBy: "\n")
    if label.numberOfLines > 0 {
        XCTAssertLessThanOrEqual(lines.count, label.numberOfLines, "\(text.string) \(context)", file: file, line: line)
    }
    for piece in lines {
        let width = drawnWidth(NSAttributedString(string: piece, attributes: attributes).size().width, in: label)
        XCTAssertLessThanOrEqual(width, label.bounds.width + 0.01,
                                 "\(piece) needs \(width) pt, has \(label.bounds.width) pt \(context)", file: file, line: line)
    }
    let font: UIFont = (attributes[.font] as? UIFont) ?? label.font
    XCTAssertGreaterThanOrEqual(label.bounds.height + 1, CGFloat(lines.count) * font.lineHeight,
                                "\(lines.count) lines in \(label.bounds.height) pt \(context)", file: file, line: line)
}

/// The paragraph alignment `label` draws its text with.
@MainActor
func drawnAlignment(of label: UILabel) -> NSTextAlignment? {
    guard let text = label.attributedText, text.length > 0 else { return nil }
    return (text.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)?.alignment
}

private final class BatchListRow: NSObject, SoramitsuTableViewItemProtocol {
    let id: Int
    var comparisons = 0
    var cellType: AnyClass { UITableViewCell.self }
    override var hash: Int { id }

    init(_ id: Int) { self.id = id }
    override func isEqual(_ object: Any?) -> Bool {
        comparisons += 1
        return (object as? BatchListRow)?.id == id
    }
}

@MainActor
final class TableBatchUpdateTests: XCTestCase {
    func testDeleteMatchesOriginalRowsOnceAcrossSections() {
        checkBatchDelete(in: nil)
        checkBatchDelete(in: UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 600)))
    }

    private func checkBatchDelete(in window: UIWindow?) {
        let table = SoramitsuTableView(type: .plain)
        if let window {
            table.frame = window.bounds
            window.addSubview(table)
        }
        defer { table.removeFromSuperview() }
        table.sora.context = SoramitsuTableViewContext(scrollView: table)
        let rows = (0..<8).map(BatchListRow.init)
        let first = SoramitsuTableViewSection(rows: Array(rows.prefix(5)))
        let second = SoramitsuTableViewSection(rows: Array(rows.suffix(3)))
        table.sora.sections = [first, second]
        table.layoutIfNeeded()
        XCTAssertEqual(table.numberOfRows(inSection: 0), 5)
        let requested = [rows[1], rows[7], BatchListRow(3), rows[1], rows[5], BatchListRow(99)]
        table.reloadItems(items: requested, with: .none)
        table.deleteItems(items: requested)
        XCTAssertEqual(first.rows.compactMap { ($0 as? BatchListRow)?.id }, [0, 2, 4])
        XCTAssertEqual(second.rows.compactMap { ($0 as? BatchListRow)?.id }, [6])
        XCTAssertEqual(table.numberOfRows(inSection: 0), 3)
        XCTAssertEqual(table.numberOfRows(inSection: 1), 1)
    }

    func testEqualRowsKeepFirstMatchSemanticsAndIgnoreStalePaths() {
        let table = SoramitsuTableView(type: .plain)
        table.sora.context = SoramitsuTableViewContext(scrollView: table)
        let last = BatchListRow(1)
        let section = SoramitsuTableViewSection(rows: [BatchListRow(1), BatchListRow(2), last])
        table.sora.sections = [section]
        XCTAssertEqual(table.numberOfRows(inSection: 0), 3)
        table.deleteItems(items: [BatchListRow(1), BatchListRow(1)])
        XCTAssertEqual(table.numberOfRows(inSection: 0), 2)
        XCTAssertTrue(section.rows.last === last)
        for path in [IndexPath(), IndexPath(row: -1, section: 0), IndexPath(row: 2, section: 0), IndexPath(row: 0, section: 1)] {
            XCTAssertFalse(table.tableView(table, canMoveRowAt: path))
            XCTAssertFalse(table.tableView(table, canEditRowAt: path))
            XCTAssertEqual(table.tableView(table, heightForRowAt: path), 0)
            table.tableView(table, didSelectRowAt: path)
        }
    }

    func testSharedSectionMutationUpdatesBothRowCounts() {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 600))
        let table = SoramitsuTableView(type: .plain)
        table.frame = window.bounds
        window.addSubview(table)
        defer { table.removeFromSuperview() }
        table.sora.context = SoramitsuTableViewContext(scrollView: table)
        let section = SoramitsuTableViewSection(rows: [BatchListRow(1), BatchListRow(2)])
        table.sora.sections = [section, section]
        table.layoutIfNeeded()
        XCTAssertEqual(table.numberOfRows(inSection: 1), 2)
        table.deleteItems(items: [BatchListRow(1)])
        XCTAssertEqual(table.numberOfRows(inSection: 0), 1)
        XCTAssertEqual(table.numberOfRows(inSection: 1), 1)
    }

    func testBulkLookupDoesNotRescanTheCatalogForEachRow() {
        let rows = (0..<512).map(BatchListRow.init)
        let table = SoramitsuTableView(type: .plain)
        let section = SoramitsuTableViewSection(rows: rows)
        table.sora.sections = [section]
        let requested = rows.reversed().map { BatchListRow($0.id) }
        table.deleteItems(items: requested)
        XCTAssertTrue(section.rows.isEmpty)
        let comparisons = (rows + requested).reduce(0) { $0 + $1.comparisons }
        XCTAssertLessThan(comparisons, rows.count * 20)
    }
}

@MainActor
final class ProductListBehaviorTests: XCTestCase {
    private var language = "en"
    private let manager = ProductAssets()
    private let fiat = ProductFiat()
    private let provider = ProductBalances()
    private let prices = ProductPrices()
    private var shown: [SoramitsuTableViewItemProtocol] = []
    override func setUp() { super.setUp(); language = LocalizationManager.shared.selectedLocalization; LocalizationManager.shared.selectedLocalization = "en" }
    override func tearDown() { LocalizationManager.shared.selectedLocalization = language; super.tearDown() }
    private func item(_ asset: AssetInfo, balance: Decimal = 1, owned: Decimal? = nil, unavailable: Bool = false) -> AssetListItem {
        let result = AssetListItem(assetInfo: asset,
            assetViewModel: AssetViewModel(identifier: asset.identifier, title: asset.name, subtitle: asset.symbol,
                fiatText: unavailable ? WalletUX.balanceUnavailableText : "$2", mode: .selection, isFavorite: asset.visible), balance: balance, owned: owned)
        result.balanceUnavailable = unavailable; return result
    }
    private func selection(current: String? = nil) -> SelectAssetViewModel {
        let model = SelectAssetViewModel(assetViewModelFactory: AssetViewModelFactory(walletAssets: manager.assets, assetManager: manager, fiatService: fiat, selectedAssetId: current),
            fiatService: fiat, assetManager: manager, assetsProvider: provider, assetIds: manager.assets.map(\.identifier), marketCapService: ProductMarket(), priceInfoService: prices)
        model.setupItems = { [weak self] in self?.shown = $0 }
        return model
    }
    private var identifiers: [String] { shown.compactMap { ($0 as? AssetListItem)?.assetInfo.identifier } }
    private func manage() -> ManageAssetListViewModel {
        let network = WalletNetworkOperationFactoryProtocolMock()
        let model = ManageAssetListViewModel(assetViewModelFactory: AssetViewModelFactory(walletAssets: manager.assets, assetManager: manager, fiatService: fiat),
            fiatService: fiat, assetManager: manager,
            providerFactory: BalanceProviderFactory(accountId: "", cacheFacade: CoreDataCacheFacade.shared, networkOperationFactory: network, identifierFactory: SingleProviderIdentifierFactory()),
            poolsService: ProductPools(), networkFacade: network, accountId: "", address: "",
            polkaswapNetworkFacade: PolkaswapNetworkOperationFactory(engine: ProductEngine()), qrEncoder: ProductQR(), sharingFactory: ProductShare(),
            referralFactory: ProductReferrals(), assetsProvider: provider, marketCapService: ProductMarket(), farmingService: ProductFarms(),
            wireframe: ProductRoute(), updateHandler: nil, priceInfoService: prices)
        model.setupItems = { [weak self] in self?.shown = $0 }; return model
    }
    func testSelectionSearchMatchesSymbolIdentifierAndDisplayNameIgnoringCase() {
        let model = selection(); model.assetItems = manager.assets.map { item($0) }; model.isActiveSearch = true
        for query in ["vAl", manager.assets[1].identifier.uppercased(), "VALIDATOR"] {
            model.searchText = query
            XCTAssertEqual(identifiers, [manager.assets[1].identifier], query)
        }
    }
    func testNarrowingSearchPreservesCatalogOrderWhenAnExactMatchBecomesPartial() {
        let assets = [
            AssetInfo(id: "one", symbol: "WVAL", chainId: "", precision: 18, icon: nil, displayName: "Wrapped", visible: true),
            AssetInfo(id: "two", symbol: "V", chainId: "", precision: 18, icon: nil, displayName: "Validator", visible: true),
            AssetInfo(id: "three", symbol: "VAL", chainId: "", precision: 18, icon: nil, displayName: "Validator", visible: true)
        ]
        let model = selection()
        model.assetItems = assets.map { item($0) }
        model.isActiveSearch = true
        model.searchText = "v"
        XCTAssertEqual(identifiers, ["two", "one", "three"])
        model.searchText = " va "
        XCTAssertEqual(identifiers, ["one", "two", "three"])
        model.searchText = "VAL"
        XCTAssertEqual(identifiers, ["three", "one", "two"])
        model.searchText = "validato"
        XCTAssertEqual(identifiers, ["two", "three"])
        model.searchText = "v"
        XCTAssertEqual(identifiers, ["two", "one", "three"])
        model.searchText = "wrapped"
        XCTAssertEqual(identifiers, ["one"])
        model.searchText = "absent"
        XCTAssertTrue(identifiers.isEmpty)
        model.assetItems = [item(AssetInfo(id: "new", symbol: "ABSENT", chainId: "", precision: 18,
                                           icon: nil, displayName: nil, visible: true))]
        XCTAssertEqual(identifiers, ["new"])
    }

    func testEquivalentQueriesDoNotRepublishAndLeavingSearchClearsIDHighlights() throws {
        let model = selection()
        model.assetItems = manager.assets.map { item($0) }
        model.isActiveSearch = true
        var publishes = 0
        model.setupItems = { _ in publishes += 1 }
        model.searchText = "0x"
        let first = try XCTUnwrap(model.filteredAssetItems.first)
        XCTAssertTrue(first.matchingAssetId)
        model.searchText = "  0X\n"
        XCTAssertEqual(publishes, 1)
        model.isActiveSearch = false
        XCTAssertFalse(first.matchingAssetId)
        model.isActiveSearch = true
        XCTAssertEqual(model.filteredAssetItems.count, manager.assets.count)
    }

    func testOldFilteredOrMismatchedPickerActionsCannotChooseAnotherToken() async throws {
        let model = selection()
        model.assetBlacklist = FixedAssetBlacklist(.empty)
        var picked: [String] = []
        var dismissals = 0
        model.selectionCompletion = { picked.append($0) }
        model.dismiss = { _ in dismissals += 1 }
        model.viewDidLoad()
        await settleRows(model)
        let old = try XCTUnwrap(model.assetItems.first)
        let id = old.assetInfo.identifier
        old.assetHandler?(manager.assets[1].identifier)
        model.isActiveSearch = true
        model.searchText = "VAL"
        old.itemActionTap(with: nil)
        model.processBalance(data: [BalanceData(identifier: id, balance: AmountDecimal(value: 7))])
        await until { model.assetItems.first?.balance == 7 }
        model.searchText = ""
        old.itemActionTap(with: nil)
        XCTAssertTrue(picked.isEmpty)
        XCTAssertEqual(dismissals, 0)
        let live = try XCTUnwrap(model.assetItems.first)
        live.itemActionTap(with: nil)
        XCTAssertEqual(picked, [id])
        XCTAssertEqual(dismissals, 1)
    }

    func testClosingPickerCancelsTheReadAndIgnoresFurtherCallbacks() async throws {
        let started = expectation(description: "Picker read started")
        let cancelled = expectation(description: "Picker read cancelled")
        let (pending, release) = AsyncStream<Void>.makeStream()
        defer { release.finish() }
        prices.reply = { _ in
            started.fulfill()
            for await _ in pending {}
            if Task.isCancelled { cancelled.fulfill() }
            return PriceInfo(fiatData: [], marketCapInfo: [])
        }
        let model = selection()
        model.viewDidLoad()
        model.viewDidLoad()
        await fulfillment(of: [started], timeout: 3)
        let row = try XCTUnwrap(model.assetItems.first)
        model.setupItems = { _ in XCTFail("Closed picker published rows") }
        model.reloadItems = { _ in XCTFail("Closed picker published prices") }
        model.selectionCompletion = { _ in XCTFail("Closed picker selected a token") }
        model.viewdismissed()
        model.processBalance(data: [])
        model.isActiveSearch = true
        model.searchText = "late edit"
        model.isActiveSearch = false
        row.itemActionTap(with: nil)
        await fulfillment(of: [cancelled], timeout: 3)
        await Task.yield()
        XCTAssertEqual(prices.calls, 1)
        XCTAssertEqual(provider.additions, 1)
        XCTAssertEqual(provider.removals, 1)
    }

    func testPickerReplacesPricesAndHidesInvalidProductsWithoutHidingRealZero() throws {
        let model = selection()
        let asset = manager.assets[1]
        let row = item(asset, balance: 3)
        model.assetItems = [row]
        func quote(_ text: String) throws -> PIExactFiatData {
            PIExactFiatData(id: asset.identifier, priceUsd: try PIQuantity(text))
        }
        model.priceInfo = PriceInfo(fiatData: [try quote("2"), try quote("5")], marketCapInfo: [])
        XCTAssertEqual(row.assetViewModel.fiatText, "$6")
        model.priceInfo = PriceInfo(fiatData: [try quote("-2")], marketCapInfo: [])
        XCTAssertEqual(row.assetViewModel.fiatText, "")
        row.balance = Decimal.greatestFiniteMagnitude
        model.priceInfo = PriceInfo(fiatData: [try quote("10")], marketCapInfo: [])
        XCTAssertEqual(row.assetViewModel.fiatText, "")
        row.balance = 0
        model.priceInfo = PriceInfo(fiatData: [try quote("2")], marketCapInfo: [])
        XCTAssertEqual(row.assetViewModel.fiatText, "$0")
        model.priceInfo = nil
        XCTAssertEqual(row.assetViewModel.fiatText, "")
    }

    func testSelectionStartsSearchWithTheCurrentCatalog() {
        let model = selection(); model.assetItems = manager.assets.map { item($0) }; model.isActiveSearch = true
        XCTAssertEqual(identifiers, manager.assets.map(\.identifier))
    }
    func testPickingCurrentTokenClosesOnceWithoutResettingTheEditor() async throws {
        let current = manager.assets[1].identifier
        let model = selection(current: current)
        var dismissed = [Bool]()
        model.dismiss = { dismissed.append($0) }
        model.selectionCompletion = { _ in XCTFail("Reapplying the token would erase the entered amount") }
        model.viewDidLoad()
        await settleRows(model)
        let row = try XCTUnwrap(model.assetItems.first)
        XCTAssertTrue(row.isCurrentToken)
        XCTAssertEqual(row.assetInfo.identifier, current)
        XCTAssertEqual(model.assetItems.filter(\.isCurrentToken).count, 1)
        row.itemActionTap(with: nil)
        model.assetItems.last?.itemActionTap(with: nil)
        XCTAssertEqual(dismissed, [true])
    }
    func testPickerPreservesSearchAndRepricesWhenFirstBalanceArrives() async throws {
        provider.isAwaitingFirstRead = true
        let model = selection()
        model.viewDidLoad()
        await until { model.priceInfo != nil }
        XCTAssertEqual(provider.additions, 1)
        XCTAssertEqual(identifiers, manager.assets.map(\.identifier))
        XCTAssertTrue(model.assetItems.allSatisfy { $0.assetViewModel.balanceIsLoading && !$0.balanceUnavailable })
        let id = manager.assets[1].identifier
        model.priceInfo = PriceInfo(fiatData: [PIExactFiatData(id: id, priceUsd: try PIQuantity("0.001"))], marketCapInfo: [])
        model.isActiveSearch = true
        model.searchText = "VAL"
        provider.isAwaitingFirstRead = false
        model.processBalance(data: [BalanceData(identifier: id, balance: AmountDecimal(value: 2))])
        await until { model.filteredAssetItems.first?.balance == 2 }
        XCTAssertEqual(identifiers, [id])
        let row = try XCTUnwrap(model.filteredAssetItems.first)
        XCTAssertFalse(row.assetViewModel.balanceIsLoading)
        XCTAssertEqual(AmountThreshold.spoken(row.assetViewModel.fiatText), "less than $0.01")
        XCTAssertEqual(prices.calls, 1)
    }
    func testPickerNeverValuesFailedUnreadOrDuplicateBalancesAsZero() async {
        let ids = manager.assets.map(\.identifier)
        provider.balances = [
            BalanceData(identifier: ids[0], balance: AmountDecimal(value: 7)),
            .unavailable(identifier: ids[1], notRead: true),
            BalanceData(identifier: ids[2], balance: AmountDecimal(value: 0)),
            BalanceData(identifier: ids[3], balance: AmountDecimal(value: 4)),
            BalanceData(identifier: ids[3], balance: AmountDecimal(value: 9))
        ]
        provider.unavailable = [ids[0]]
        let model = selection()
        model.viewDidLoad()
        await settleRows(model)
        XCTAssertEqual(identifiers, ids)
        XCTAssertEqual(model.assetItems.map(\.balanceUnavailable), [true, true, false, true])
        XCTAssertTrue(model.assetItems.allSatisfy { $0.balance == 0 })
    }
    func testExactTickerPrecedesPartialMatchesAndSharedSymbolsStayIdentifiable() async throws {
        let ids = ["0x123456AAA000000", "0x123456BBB000000"]
        manager.assets = [AssetInfo(id: "prefix", symbol: "WVAL", chainId: "", precision: 18,
                                    icon: nil, displayName: "Wrapped VAL", visible: true)] + ids.map {
            AssetInfo(id: $0, symbol: "VAL", chainId: "", precision: 18, icon: nil, displayName: "Validator", visible: true)
        }
        let model = selection()
        model.assetBlacklist = FixedAssetBlacklist(.empty)
        model.viewDidLoad()
        await settleRows(model)
        model.isActiveSearch = true
        model.searchText = " val "
        XCTAssertEqual(identifiers, ids + ["prefix"])
        XCTAssertEqual(model.filteredAssetItems.compactMap(\.pickerIdentifier), ids)
        model.searchText = "bbb"
        XCTAssertEqual(identifiers, [ids[1]])
        XCTAssertEqual(model.filteredAssetItems.first?.pickerIdentifier, ids[1])
    }
    func testPickerCellResetsSelectedAndUnavailableStateOnReuse() {
        let cell = TokenPickerCell(style: .default, reuseIdentifier: nil)
        let first = item(manager.assets[1], unavailable: true)
        first.isCurrentToken = true
        first.pickerIdentifier = "0x020004…000000"
        cell.set(item: first, context: nil)
        XCTAssertTrue(cell.isAccessibilityElement)
        XCTAssertTrue(cell.accessibilityTraits.contains(.selected))
        XCTAssertTrue(cell.accessibilityLabel?.contains(first.assetInfo.identifier) == true)
        XCTAssertEqual(cell.accessibilityValue, WalletUX.balanceUnavailableText)
        cell.set(item: item(manager.assets[0], balance: 1), context: nil)
        XCTAssertFalse(cell.accessibilityTraits.contains(.selected))
        XCTAssertEqual(cell.accessibilityLabel, "XOR")
        XCTAssertEqual(cell.accessibilityValue, "1, $2")
    }
    func testPickerRowsFitLongAmountsAndLargeText() {
        let row = item(manager.assets[1], balance: Decimal(string: "123456789123456789.125")!)
        row.pickerIdentifier = row.assetInfo.identifier
        for (width, category) in sizes {
            let cell = TokenPickerCell(style: .default, reuseIdentifier: nil)
            if #available(iOS 17.0, *) { cell.traitOverrides.preferredContentSizeCategory = category }
            cell.set(item: row, context: nil)
            measureThenLayOut(cell, width: width)
            let labels = descendants(UILabel.self, in: cell.contentView).filter { !$0.isHidden }
            XCTAssertTrue(labels.contains { $0.text == NumberFormatter.holdingAmounts.holdingAmountString(row.balance) })
            for label in labels {
                let frame = label.convert(label.bounds, to: cell)
                XCTAssertTrue(cell.bounds.insetBy(dx: -1, dy: -1).contains(frame), "\(frame) in \(cell.bounds)")
                assertLabelShowsAllItsText(label, "\(width) \(category)")
            }
        }
    }
    func testSelectionNormalizesPastedSearchWhitespace() {
        let model = selection(); model.assetItems = manager.assets.map { item($0) }; model.isActiveSearch = true; model.searchText = "  VAL\n"
        XCTAssertEqual(identifiers, [manager.assets[1].identifier])
    }
    func testLookupByAssetIDShowsTheExactIDOnlyWhileSearching() throws {
        let model = selection()
        let row = item(manager.assets[1])
        model.assetItems = [row]
        model.isActiveSearch = true
        model.searchText = "  \(row.assetInfo.identifier.uppercased())\n"
        let cell = TokenPickerCell(style: .default, reuseIdentifier: nil)
        cell.set(item: try XCTUnwrap(model.filteredAssetItems.first), context: nil)
        XCTAssertTrue(cell.accessibilityLabel?.contains(row.assetInfo.identifier) == true)
        model.searchText = ""
        cell.set(item: row, context: nil)
        XCTAssertFalse(cell.accessibilityLabel?.contains(row.assetInfo.identifier) == true)
    }
    func testSelectionKeepsSearchAppliedWhenBalancesReplaceRows() {
        let model = selection(); model.assetItems = manager.assets.map { item($0) }; model.isActiveSearch = true; model.searchText = "VAL"
        model.assetItems = manager.assets.map { item($0, balance: 9) }
        XCTAssertEqual(identifiers, [manager.assets[1].identifier])
        XCTAssertEqual((shown.first as? AssetListItem)?.balance, 9)
    }
    func testClearingSelectionSearchDoesNotRestoreStaleQueryOnReopen() {
        let model = selection(); model.assetItems = manager.assets.map { item($0) }; model.isActiveSearch = true; model.searchText = "VAL"; model.searchText = ""
        model.isActiveSearch = false; model.isActiveSearch = true
        XCTAssertEqual(identifiers, manager.assets.map(\.identifier))
    }
    func testSelectionPriceFailureLeavesUnknownBalanceTextIntact() async {
        let model = selection(); let unknown = item(manager.assets[1], unavailable: true); model.assetItems = [unknown]
        model.priceInfo = PriceInfo(fiatData: [], marketCapInfo: [])
        await Task.yield()
        XCTAssertEqual(unknown.assetViewModel.fiatText, WalletUX.balanceUnavailableText)
        XCTAssertNil(unknown.assetViewModel.deltaPriceText)
    }
    func testManageHidesOnlyNonfavoriteKnownZeroBalances() {
        let model = manage()
        model.assetItems = [item(manager.assets[0], balance: 0), item(manager.assets[1], balance: 0), item(manager.assets[2], balance: 0), item(manager.assets[3], balance: 0, unavailable: true)]
        XCTAssertEqual(identifiers, [manager.assets[0].identifier, manager.assets[1].identifier, manager.assets[3].identifier])
        XCTAssertEqual(shown.compactMap { $0 as? ZeroBalanceItem }.count, 1)
    }
    /// A balance that is all reserved is owned, not zero: it stays above the fold.
    func testManageKeepsAReservedOnlyBalanceAboveTheZeroFold() {
        let model = manage()
        model.assetItems = [item(manager.assets[0]), item(manager.assets[2], balance: 0, owned: 5), item(manager.assets[3], balance: 0)]
        XCTAssertEqual(identifiers, [manager.assets[0].identifier, manager.assets[2].identifier])
    }
    func testManageShowZeroToggleCanExpandAndCollapseRepeatedly() throws {
        let model = manage(); model.assetItems = [item(manager.assets[0]), item(manager.assets[2], balance: 0)]
        try XCTUnwrap(shown.compactMap { $0 as? ZeroBalanceItem }.first).buttonHandler?()
        XCTAssertEqual(identifiers, [manager.assets[0].identifier, manager.assets[2].identifier])
        try XCTUnwrap(shown.compactMap { $0 as? ZeroBalanceItem }.first).buttonHandler?()
        XCTAssertEqual(identifiers, [manager.assets[0].identifier])
    }
    func testManageEditingExposesZeroRowsAndUpdatesEveryRowMode() {
        let model = manage(); model.assetItems = manager.assets.map { item($0, balance: 0) }; model.mode = .edit
        XCTAssertEqual(identifiers, manager.assets.map(\.identifier)); XCTAssertFalse(shown.contains { $0 is ZeroBalanceItem })
        XCTAssertTrue(model.assetItems.allSatisfy { $0.assetViewModel.mode == .edit })
    }
    func testManageSavingPreservesNewWalletAssetsWithoutRows() {
        let model = manage(); model.assetItems = [item(manager.assets[1]), item(manager.assets[0])]; model.mode = .edit; model.mode = .view
        XCTAssertEqual(manager.saved.last?.map(\.identifier), [manager.assets[1], manager.assets[0], manager.assets[2], manager.assets[3]].map(\.identifier))
    }
    func testManageSearchStartsWithAllAssetsIncludingZeroRows() {
        let model = manage(); model.assetItems = manager.assets.map { item($0, balance: 0) }; model.isActiveSearch = true
        XCTAssertEqual(identifiers, manager.assets.map(\.identifier)); XCTAssertFalse(shown.contains { $0 is ZeroBalanceItem })
    }
    func testManageSearchRemainsAppliedAfterBalanceRefresh() {
        let model = manage(); model.assetItems = manager.assets.map { item($0) }; model.isActiveSearch = true; model.searchText = "VAL"
        model.assetItems = manager.assets.map { item($0, balance: 9) }
        XCTAssertEqual(identifiers, [manager.assets[1].identifier]); XCTAssertEqual((shown.first as? AssetListItem)?.balance, 9)
    }
    func testManageSearchMatchesHumanNameAndTrimsWhitespace() {
        let model = manage(); model.assetItems = manager.assets.map { item($0) }; model.isActiveSearch = true; model.searchText = "  validator \n"
        XCTAssertEqual(identifiers, [manager.assets[1].identifier])
    }
    func testManageClearedQueryStaysClearedWhenModeChanges() {
        let model = manage(); model.assetItems = manager.assets.map { item($0) }; model.isActiveSearch = true; model.searchText = "VAL"; model.searchText = ""; model.mode = .edit
        XCTAssertEqual(identifiers, manager.assets.map(\.identifier))
    }
    private func settleRows(_ model: SelectAssetViewModel) async {
        for _ in 0..<100 where model.assetItems.isEmpty { try? await Task.sleep(nanoseconds: 10_000_000) }
    }
    private func postBlacklist(_ blacklist: FixedAssetBlacklist, _ ids: [String]) {
        blacklist.list = AssetBlacklist(assetIds: ids, source: .remote)
        NotificationCenter.default.post(name: AssetBlacklistStore.didChange, object: nil)
    }
    private func until(_ condition: () -> Bool) async {
        for _ in 0..<300 where !condition() { try? await Task.sleep(nanoseconds: 10_000_000) }
    }
    /// Every token chooser leaves out blacklisted tokens, also when the list changes while it is open.
    func testSelectionLeavesOutBlacklistedTokensAndFollowsANewList() async {
        provider.balances = manager.assets.map { BalanceData(identifier: $0.identifier, balance: AmountDecimal(value: 1)) }
        let blacklist = FixedAssetBlacklist(AssetBlacklist(assetIds: [manager.assets[1].identifier], source: .remote))
        let model = selection(); model.assetBlacklist = blacklist
        model.viewDidLoad(); await settleRows(model)
        XCTAssertEqual(Set(model.assetItems.map(\.assetInfo.identifier)), Set([0, 2, 3].map { manager.assets[$0].identifier }))
        let staleRow = model.assetItems.first { $0.assetInfo.identifier == manager.assets[2].identifier }
        XCTAssertNotNil(staleRow)
        let newlyAllowed = manager.assets[1]
        model.isActiveSearch = true
        model.searchText = newlyAllowed.identifier
        XCTAssertTrue(model.filteredAssetItems.isEmpty)
        var selection: String?
        model.selectionCompletion = { selection = $0 }
        postBlacklist(blacklist, [manager.assets[2].identifier])
        let expected = Set([0, 1, 3].map { manager.assets[$0].identifier })
        await until { Set(model.assetItems.map(\.assetInfo.identifier)) == expected }
        XCTAssertEqual(Set(model.assetItems.map(\.assetInfo.identifier)), expected)
        XCTAssertEqual(model.filteredAssetItems.map(\.assetInfo.identifier), [newlyAllowed.identifier])
        staleRow?.assetHandler?(manager.assets[2].identifier)
        XCTAssertNil(selection)
        model.filteredAssetItems.first?.assetHandler?(newlyAllowed.identifier)
        XCTAssertEqual(selection, newlyAllowed.identifier)
    }
    /// The full asset list follows a list that arrives while it is open: a blacklisted token
    /// with a known zero balance goes, a held one stays, marked.
    func testManageListFollowsANewBlacklist() async throws {
        provider.balances = [BalanceData(identifier: manager.assets[0].identifier, balance: AmountDecimal(value: 1)),
                             BalanceData(identifier: manager.assets[1].identifier, balance: AmountDecimal(value: 0)),
                             BalanceData(identifier: manager.assets[2].identifier, balance: AmountDecimal(value: 2))]
        let blacklist = FixedAssetBlacklist(AssetBlacklist(assetIds: [], source: .remote))
        let model = manage(); model.assetBlacklist = blacklist
        model.viewDidLoad(); await until { model.assetItems.count == 3 }
        XCTAssertEqual(model.assetItems.count, 3)
        postBlacklist(blacklist, [manager.assets[1].identifier, manager.assets[2].identifier])
        let expected = Set([0, 2].map { manager.assets[$0].identifier })
        await until { Set(model.assetItems.map(\.assetInfo.identifier)) == expected }
        XCTAssertEqual(Set(model.assetItems.map(\.assetInfo.identifier)), expected)
        XCTAssertTrue(try XCTUnwrap(model.assetItems.first { $0.assetInfo.identifier == manager.assets[2].identifier }).isHiddenByBlacklist)
    }
    func testSelectionLoadsKnownAndUnavailableBalancesBeforePricesAndChoosesCurrentAsset() async throws {
        provider.balances = [BalanceData(identifier: manager.assets[0].identifier, balance: AmountDecimal(value: 3))]
        provider.unavailable = [manager.assets[1].identifier]
        let model = selection(); var selected: [String] = []; var dismissals: [Bool] = []
        model.selectionCompletion = { selected.append($0) }; model.dismiss = { dismissals.append($0) }
        model.viewDidLoad(); await settleRows(model)
        let row = try XCTUnwrap(model.assetItems.first { $0.assetInfo.identifier == manager.assets[1].identifier })
        XCTAssertTrue(row.balanceUnavailable); XCTAssertEqual(row.assetViewModel.subtitle, WalletUX.balanceUnavailableText)
        XCTAssertEqual(row.assetViewModel.fiatText, "")
        row.itemActionTap(with: nil)
        XCTAssertEqual(selected, [manager.assets[1].identifier]); XCTAssertEqual(dismissals, [true])
    }
    func testSelectionLoadsThroughInjectedPriceServiceAndPublishesOnMainThread() async {
        provider.balances = [BalanceData(identifier: manager.assets[0].identifier, balance: AmountDecimal(value: 3))]
        let model = selection(); let updated = expectation(description: "Rows priced")
        model.reloadItems = { _ in XCTAssertTrue(Thread.isMainThread); updated.fulfill() }
        model.setupItems = { _ in XCTAssertTrue(Thread.isMainThread) }
        model.viewDidLoad(); await fulfillment(of: [updated], timeout: 2)
        XCTAssertEqual(prices.calls, 1)
    }
    func testManagedInitialLoadDoesNotFetchPricesTwice() async {
        provider.balances = [BalanceData(identifier: manager.assets[0].identifier, balance: AmountDecimal(value: 3))]
        let model = manage(); model.viewDidLoad()
        for _ in 0..<100 where prices.calls == 0 { try? await Task.sleep(nanoseconds: 10_000_000) }
        try? await Task.sleep(nanoseconds: 20_000_000)
        XCTAssertEqual(prices.calls, 1); XCTAssertEqual(provider.additions, 1)
        XCTAssertFalse(model.assetItems.isEmpty)
    }

    func testClosingManagedListCancelsPricesAndStopsPublishingOnce() async {
        let started = expectation(description: "Reading prices")
        let cancelled = expectation(description: "Price read cancelled")
        let (pending, release) = AsyncStream<Void>.makeStream()
        defer { release.finish() }
        prices.reply = { _ in
            started.fulfill()
            for await _ in pending {}
            if Task.isCancelled { cancelled.fulfill() }
            return PriceInfo(fiatData: [], marketCapInfo: [])
        }
        provider.balances = [BalanceData(identifier: manager.assets[0].identifier, balance: AmountDecimal(value: 2))]
        let model = manage()
        var changes = 0
        model.updateHandler = { _ in changes += 1 }
        model.viewDidLoad()
        model.viewDidLoad()
        await fulfillment(of: [started], timeout: 3)
        model.setupItems = { _ in XCTFail("Closed list published balances") }
        model.reloadItems = { _ in XCTFail("Closed list published prices") }
        model.processBalance(data: provider.balances)
        model.viewdismissed()
        model.viewdismissed()
        model.viewDidLoad()
        model.processBalance(data: [])
        model.isActiveSearch = true
        model.searchText = "late edit"
        await fulfillment(of: [cancelled], timeout: 3)
        await Task.yield()
        XCTAssertEqual(changes, 1)
        XCTAssertEqual(prices.calls, 1)
        XCTAssertEqual(provider.additions, 1)
        XCTAssertEqual(provider.removals, 1)
    }

    func testManageRejectsAmbiguousAndFailedBalancesWithoutPricingThem() async {
        let ids = manager.assets.map(\.identifier)
        let model = manage()
        model.processBalance(data: [
            BalanceData(identifier: ids[0], balance: AmountDecimal(value: 1)),
            BalanceData(identifier: ids[0], balance: AmountDecimal(value: 5)),
            .unavailable(identifier: ids[1]),
            BalanceData(identifier: ids[2], balance: AmountDecimal(value: -1)),
            BalanceData(identifier: ids[3], balance: AmountDecimal(value: .nan))
        ])
        await until { !model.assetItems.isEmpty }
        XCTAssertEqual(identifiers, ids)
        XCTAssertTrue(model.assetItems.allSatisfy { $0.balanceUnavailable && $0.assetViewModel.amountText.isEmpty })
        await Task.yield()
        XCTAssertEqual(prices.calls, 0)
    }

    func testNewAssetWithFailedBalanceKeepsItsRowAfterTheListOpens() async throws {
        let added = manager.assets.removeLast()
        let model = manage()
        manager.assets.append(added)
        model.processBalance(data: [.unavailable(identifier: added.identifier)])
        await until { !model.assetItems.isEmpty }
        let row = try XCTUnwrap(model.assetItems.first)
        XCTAssertEqual(row.assetInfo.identifier, added.identifier)
        XCTAssertTrue(row.balanceUnavailable)
        XCTAssertEqual(row.assetViewModel.title, added.name)
        XCTAssertEqual(identifiers, [added.identifier])
    }

    func testCollapsedReplacedAndClosedRowsCannotOpenAssetDetails() async throws {
        let id = manager.assets[2].identifier
        let route = ProductRoute()
        let model = manage()
        model.wireframe = route
        model.processBalance(data: [BalanceData(identifier: id, balance: AmountDecimal(value: 0))])
        await until { !model.assetItems.isEmpty }
        model.isNeedZeroBalance = true
        let zero = try XCTUnwrap(model.assetItems.first)
        zero.itemActionTap(with: nil)
        XCTAssertEqual(route.opened, [id])
        model.isNeedZeroBalance = false
        zero.itemActionTap(with: nil)
        model.processBalance(data: [BalanceData(identifier: id, balance: AmountDecimal(value: 4))])
        await until { model.assetItems.first?.balance == 4 }
        model.isNeedZeroBalance = true
        zero.itemActionTap(with: nil)
        let current = try XCTUnwrap(model.assetItems.first)
        model.viewdismissed()
        current.itemActionTap(with: nil)
        XCTAssertEqual(route.opened, [id])
    }

    func testSavedQuotesCannotAppearCurrentInAssetLists() throws {
        let asset = manager.assets[1]
        var prices = PriceInfo(fiatData: [PIExactFiatData(id: asset.identifier, priceUsd: try PIQuantity("5"))],
                               marketCapInfo: [MarketCapInfo(assetId: asset.identifier, hourDelta: 3)])
        let picker = selection()
        let managed = manage()
        let pickerRow = item(asset)
        let managedRow = item(asset)
        picker.assetItems = [pickerRow]
        managed.assetItems = [managedRow]
        picker.priceInfo = prices
        managed.updatePrices(prices)
        XCTAssertEqual(pickerRow.assetViewModel.fiatText, "$5")
        XCTAssertEqual(managedRow.assetViewModel.fiatText, "$5")
        prices.pricesAsOf = Date(timeIntervalSince1970: 1)
        picker.priceInfo = prices
        managed.updatePrices(prices)
        XCTAssertEqual(pickerRow.assetViewModel.fiatText, "")
        XCTAssertEqual(managedRow.assetViewModel.fiatText, "")
        XCTAssertNil(managedRow.assetViewModel.deltaPriceText)
    }

    func testManagedIconsLoadInCellsAndClearOnReuse() async throws {
        let data = UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4)).pngData { context in
            context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        }
        manager.assets[0].icon = "data:image/png;base64," + data.base64EncodedString()
        manager.assets[1].icon = manager.assets[0].icon
        provider.unavailable = [manager.assets[1].identifier]
        let model = manage()
        model.processBalance(data: [BalanceData(identifier: manager.assets[0].identifier, balance: AmountDecimal(value: 1))])
        await until { model.assetItems.count == 2 }
        XCTAssertEqual(model.assetItems.count, 2)
        let cell = AssetListCell(style: .default, reuseIdentifier: nil)
        let view = try XCTUnwrap(descendants(AssetView.self, in: cell).first)
        for row in model.assetItems {
            XCTAssertNil(row.assetViewModel.icon)
            cell.set(item: row, context: nil)
            XCTAssertNotNil(view.assetImageView.image)
            cell.set(item: item(manager.assets[2]), context: nil)
            XCTAssertNil(view.assetImageView.image)
        }
    }
    func testManagedPriceRefreshKeepsSubCentValuesAndClearsMissingPrices() throws {
        let model = manage()
        let xor = item(manager.assets[0]), val = item(manager.assets[1], balance: 3)
        let missing = item(manager.assets[2], unavailable: true)
        model.assetItems = [xor, val, missing]
        model.updatePrices(PriceInfo(fiatData: [
            PIExactFiatData(id: val.assetInfo.identifier, priceUsd: try PIQuantity("2")),
            PIExactFiatData(id: xor.assetInfo.identifier, priceUsd: try PIQuantity("0.001")),
            PIExactFiatData(id: val.assetInfo.identifier, priceUsd: try PIQuantity("5")),
            PIExactFiatData(id: missing.assetInfo.identifier, priceUsd: try PIQuantity("7")),
        ], marketCapInfo: [MarketCapInfo(assetId: val.assetInfo.identifier, hourDelta: 3)]))
        XCTAssertEqual(xor.assetViewModel.fiatText, "<$0.01")
        XCTAssertEqual(val.assetViewModel.fiatText, "$6")
        XCTAssertEqual(val.assetViewModel.deltaPriceText?.attributedString.string, "+3%")
        XCTAssertEqual(missing.assetViewModel.fiatText, WalletUX.balanceUnavailableText)
        model.updatePrices(PriceInfo(fiatData: [], marketCapInfo: []))
        XCTAssertEqual(val.assetViewModel.fiatText, "")
        XCTAssertNil(val.assetViewModel.deltaPriceText)
    }
    func testManagedListDoesNotShowAnAmountInvalidatedSinceDelivery() async throws {
        let id = manager.assets[1].identifier
        provider.unavailable = [id]
        let model = manage()
        model.processBalance(data: [BalanceData(identifier: id, balance: AmountDecimal(value: 42))])
        await until { !model.assetItems.isEmpty }
        let row = try XCTUnwrap(model.assetItems.first)
        XCTAssertTrue(row.balanceUnavailable)
        XCTAssertEqual(row.assetViewModel.amountText, "")
        XCTAssertEqual(row.assetViewModel.fiatText, "")
    }
    func testManagedBalanceChangeCancelsThePreviousPriceRead() async throws {
        let id = manager.assets[0].identifier
        let started = expectation(description: "Initial price read started")
        let cancelled = expectation(description: "Superseded price read cancelled")
        let (pending, release) = AsyncStream<Void>.makeStream()
        defer { release.finish() }
        let old = PIExactFiatData(id: id, priceUsd: try PIQuantity("8"))
        let current = PIExactFiatData(id: id, priceUsd: try PIQuantity("2"))
        prices.reply = { call in
            if call == 1 {
                started.fulfill()
                for await _ in pending {}
                if Task.isCancelled { cancelled.fulfill() }
                return PriceInfo(fiatData: [old], marketCapInfo: [])
            }
            return PriceInfo(fiatData: [current], marketCapInfo: [])
        }
        provider.balances = [BalanceData(identifier: id, balance: AmountDecimal(value: 1))]
        let model = manage()
        var values: [String] = []
        model.reloadItems = { rows in
            if let row = rows.first as? AssetListItem { values.append(row.assetViewModel.fiatText) }
        }
        model.viewDidLoad()
        await fulfillment(of: [started], timeout: 3)
        model.processBalance(data: [BalanceData(identifier: id, balance: AmountDecimal(value: 3))])
        await fulfillment(of: [cancelled], timeout: 3)
        await until { values.contains("$6") }
        XCTAssertEqual(values, ["$6"])
    }
    func testManagedBalanceObserverRetainsCurrentSearchAndIgnoresOtherWalletAssets() async {
        provider.balances = [BalanceData(identifier: manager.assets[1].identifier, balance: AmountDecimal(value: 3))]
        let model = manage(); model.assetItems = manager.assets.map { item($0) }; model.isActiveSearch = true; model.searchText = "VAL"
        model.processBalance(data: provider.balances + [BalanceData(identifier: "unrelated", balance: AmountDecimal(value: 99))])
        for _ in 0..<100 where (model.assetItems.first { $0.assetInfo.identifier == manager.assets[1].identifier })?.balance != 3 { try? await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(identifiers, [manager.assets[1].identifier]); XCTAssertEqual((shown.first as? AssetListItem)?.balance, 3)
        XCTAssertFalse(model.assetItems.contains { $0.assetInfo.identifier == "unrelated" })
    }
    func testManagedLoadedRowFavoriteActionIsPersistedWhenEditingEnds() async throws {
        provider.balances = [BalanceData(identifier: manager.assets[2].identifier, balance: AmountDecimal(value: 3))]
        let model = manage(); model.processBalance(data: provider.balances)
        for _ in 0..<100 where model.assetItems.isEmpty { try? await Task.sleep(nanoseconds: 10_000_000) }
        let row = try XCTUnwrap(model.assetItems.first { $0.assetInfo.identifier == manager.assets[2].identifier })
        XCTAssertFalse(row.assetInfo.visible); row.favoriteHandle?(row); XCTAssertTrue(row.assetInfo.visible)
        model.mode = .edit; model.mode = .view
        XCTAssertEqual(manager.saved.last?.first { $0.identifier == manager.assets[2].identifier }?.visible, true)
    }
    func testManagedListKeepsAHeldBlacklistedAssetMarkedHiddenAndDropsAnUnheldOne() async throws {
        let val = manager.assets[1].identifier, zero = manager.assets[2].identifier
        provider.balances = [BalanceData(identifier: val, balance: AmountDecimal(value: 3)),
                             BalanceData(identifier: zero, balance: AmountDecimal(value: 0))]
        let model = manage()
        model.assetBlacklist = FixedAssetBlacklist(AssetBlacklist(assetIds: [val, zero], source: .remote))
        model.processBalance(data: provider.balances)
        for _ in 0..<100 where model.assetItems.isEmpty { try? await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(model.assetItems.map(\.assetInfo.identifier), [val])
        XCTAssertEqual(identifiers, [val], "the held token is listed, not behind the zero-balance toggle")
        let row = try XCTUnwrap(model.assetItems.first)
        XCTAssertTrue(row.isHiddenByBlacklist); XCTAssertFalse(row.canFavorite)
        XCTAssertTrue(row.assetViewModel.subtitle.hasSuffix(AssetBlacklist.hiddenNote))
        model.isActiveSearch = true; model.searchText = "ZERO"
        XCTAssertTrue(identifiers.isEmpty, "an unheld blacklisted token cannot be found by search")
        model.isActiveSearch = false; model.searchText = ""
        model.mode = .edit; model.mode = .view
        let saved = try XCTUnwrap(manager.saved.last)
        XCTAssertEqual(Set(saved.map(\.identifier)), Set(manager.assets.map(\.identifier)), "every asset is kept")
        XCTAssertEqual(saved.first { $0.identifier == val }?.visible, true, "the saved choice is not changed")
    }
    private func poolModel() -> (PoolListViewModel, ProductPools) {
        let network = WalletNetworkOperationFactoryProtocolMock(); let pools = ProductPools()
        let model = PoolListViewModel(poolsService: pools, assetManager: manager, fiatService: fiat,
            poolViewModelFactory: PoolViewModelFactory(walletAssets: manager.assets, assetManager: manager, fiatService: fiat),
            providerFactory: BalanceProviderFactory(accountId: "", cacheFacade: CoreDataCacheFacade.shared, networkOperationFactory: network, identifierFactory: SingleProviderIdentifierFactory()),
            operationFactory: network, assetsProvider: provider, marketCapService: ProductMarket(), farmingService: ProductFarms(),
            feeProvider: FeeProvider(account: nil), updateHandler: nil)
        model.setupItems = { [weak self] in self?.shown = $0 }; return (model, pools)
    }
    private func poolRow(_ id: String, _ title: String) -> PoolListItem {
        PoolListItem(poolInfo: PoolInfo(baseAssetId: WalletAssetId.xor.rawValue, targetAssetId: WalletAssetId.val.rawValue, poolId: id, accountId: ""),
            poolViewModel: PoolViewModel(identifier: id, title: title, subtitle: "1 XOR - 2 VAL", fiatText: "$3"))
    }
    private var poolIds: [String] { shown.compactMap { ($0 as? PoolListItem)?.poolViewModel.identifier } }
    func testPoolSearchStartsWithCurrentRows() {
        let (model, _) = poolModel(); model.poolItems = [poolRow("one", "XOR-VAL"), poolRow("two", "XOR-PSWAP")]; model.isActiveSearch = true
        XCTAssertEqual(poolIds, ["one", "two"])
    }
    func testPoolSearchMatchesCaseAndPastedWhitespace() {
        let (model, _) = poolModel(); model.poolItems = [poolRow("one", "XOR-VAL"), poolRow("two", "XOR-PSWAP")]; model.isActiveSearch = true; model.searchText = "  vAl\n"
        XCTAssertEqual(poolIds, ["one"])
    }
    func testPoolRefreshKeepsTheActiveQuery() {
        let (model, _) = poolModel(); model.poolItems = [poolRow("one", "XOR-VAL"), poolRow("two", "XOR-PSWAP")]; model.isActiveSearch = true; model.searchText = "VAL"
        model.poolItems = [poolRow("new", "XOR-VAL"), poolRow("two", "XOR-PSWAP")]
        XCTAssertEqual(poolIds, ["new"])
    }
    func testPoolClearedQuerySurvivesEditModeAndSearchReentry() {
        let (model, _) = poolModel(); model.poolItems = [poolRow("one", "XOR-VAL"), poolRow("two", "XOR-PSWAP")]; model.isActiveSearch = true; model.searchText = "VAL"; model.searchText = ""
        model.mode = .edit; XCTAssertEqual(poolIds, ["one", "two"])
        model.isActiveSearch = false; model.isActiveSearch = true; XCTAssertEqual(poolIds, ["one", "two"])
    }
    func testPoolEditingSavesTheCurrentOrderAndRowModes() {
        let (model, pools) = poolModel(); model.poolItems = [poolRow("two", "XOR-PSWAP"), poolRow("one", "XOR-VAL")]; model.mode = .edit
        XCTAssertTrue(model.poolItems.allSatisfy { $0.poolViewModel.mode == .edit })
        model.mode = .view; XCTAssertEqual(pools.saved.last?.map(\.poolId), ["two", "one"])
    }
    func testPoolDismissalRequiresAnActuallyEmptyCatalog() {
        let (model, _) = poolModel(); var dismissals = 0; model.dismiss = { force in XCTAssertFalse(force); dismissals += 1 }
        model.poolItems = [poolRow("one", "XOR-VAL")]; model.dismissIfNeeded(); XCTAssertEqual(dismissals, 0)
        model.poolItems = []; model.dismissIfNeeded(); XCTAssertEqual(dismissals, 1)
    }
    func testPoolCellRebindsCurrentPairAndAmounts() throws {
        let cell = PoolListCell(style: .default, reuseIdentifier: nil)
        cell.set(item: poolRow("one", "XOR-VAL"), context: nil); cell.set(item: poolRow("two", "XOR-PSWAP"), context: nil)
        let view = try XCTUnwrap(descendants(PoolView.self, in: cell).first)
        XCTAssertEqual(view.titleLabel.text, "XOR-PSWAP"); XCTAssertEqual(view.amountUpLabel.text, "1 XOR\n2 VAL")
        XCTAssertEqual(view.amountDownLabel.attributedText?.string, "$3")
        XCTAssertTrue(view.subtitleLabel.isHidden, "the amounts are not repeated under the pair")
    }
    /// The pooled amounts are the row's number: on top, in the larger type; the dollar value is under them, smaller.
    func testPoolRowDrawsThePooledAmountsOverTheirDollarValue() throws {
        let cell = PoolListCell(style: .default, reuseIdentifier: nil)
        cell.set(item: poolRow("one", "XOR-VAL"), context: nil)
        cell.frame = CGRect(x: 0, y: 0, width: 390, height: 64); cell.layoutIfNeeded()
        let view = try XCTUnwrap(descendants(PoolView.self, in: cell).first)
        try assertLabel(view.amountUpLabel, isOver: view.amountDownLabel, in: view)
    }
    func testAssetRowDrawsTheTokenAmountOverItsDollarValueAndChange() throws {
        let asset = manager.assets[1]
        let row = AssetListItem(assetInfo: asset,
            assetViewModel: AssetViewModel(identifier: asset.identifier, title: asset.name, subtitle: asset.symbol,
                                           amountText: "12 VAL", fiatText: "$2", isFavorite: asset.visible,
                                           deltaPriceText: Decimal(string: "1.5")?.priceDeltaAttributedText()), balance: 12)
        let cell = AssetListCell(style: .default, reuseIdentifier: nil)
        cell.set(item: row, context: nil)
        cell.frame = CGRect(x: 0, y: 0, width: 390, height: 64); cell.layoutIfNeeded()
        let view = try XCTUnwrap(descendants(AssetView.self, in: cell).first)
        XCTAssertEqual(view.titleLabel.text, "Validator")
        XCTAssertEqual(view.subtitleLabel.text, "VAL")
        XCTAssertEqual(view.amountUpLabel.text, "12 VAL")
        XCTAssertEqual(view.amountDownLabel.attributedText?.string, "$2 +1.5%")
        try assertLabel(view.amountUpLabel, isOver: view.amountDownLabel, in: view)
    }
    func testAssetRowNumbersPutTheAmountFirstAndKeepAPriceRowAsItWas() {
        func model(amount: String, fiat: String, delta: Decimal?) -> AssetViewModel {
            AssetViewModel(identifier: "id", title: "Validator", subtitle: "VAL", amountText: amount, fiatText: fiat,
                           deltaPriceText: delta?.priceDeltaAttributedText())
        }
        let priced = AssetListCell.numbers(of: model(amount: "12 VAL", fiat: "$2", delta: nil), isRightToLeft: false)
        XCTAssertEqual(priced.top, "12 VAL"); XCTAssertEqual(priced.bottom?.attributedString.string, "$2")
        let unpriced = AssetListCell.numbers(of: model(amount: "12 VAL", fiat: "", delta: nil), isRightToLeft: false)
        XCTAssertEqual(unpriced.top, "12 VAL"); XCTAssertNil(unpriced.bottom, "the amount stands alone")
        let zero = AssetListCell.numbers(of: model(amount: "12 VAL", fiat: "$0", delta: nil), isRightToLeft: false)
        XCTAssertEqual(zero.bottom?.attributedString.string, "$0", "a priced holding worth nothing still says so")
        let price = AssetListCell.numbers(of: model(amount: "", fiat: "$0.02", delta: -2), isRightToLeft: false)
        XCTAssertEqual(price.top, "$0.02"); XCTAssertEqual(price.bottom?.attributedString.string, "-2%")
    }
    private func assetRow(amount: String, subtitle: String = "VAL", fiat: String = "$2", mode: WalletViewMode) -> AssetListItem {
        let asset = manager.assets[1]
        return AssetListItem(assetInfo: asset,
            assetViewModel: AssetViewModel(identifier: asset.identifier, title: asset.name, subtitle: subtitle,
                                           amountText: amount, fiatText: fiat, mode: mode, isFavorite: asset.visible),
            balance: 12)
    }
    /// Editing hides the right-hand column: the amount moves under the name, and back when editing ends.
    func testAssetRowKeepsItsAmountInSightWhileEditing() throws {
        let cell = AssetListCell(style: .default, reuseIdentifier: nil)
        cell.set(item: assetRow(amount: "12 VAL", mode: .edit), context: nil)
        let view = try XCTUnwrap(descendants(AssetView.self, in: cell).first)
        XCTAssertTrue(view.amountStackView.isHidden)
        XCTAssertEqual(view.subtitleLabel.text, "12 VAL")
        XCTAssertFalse(view.subtitleLabel.isHidden)
        cell.set(item: assetRow(amount: "12 VAL", mode: .view), context: nil)
        XCTAssertFalse(view.amountStackView.isHidden)
        XCTAssertEqual(view.subtitleLabel.text, "VAL")
        XCTAssertEqual(view.amountUpLabel.text, "12 VAL")
    }
    func testEditingSubtitleKeepsTheRowsNote() {
        let note = "VAL · " + AssetBlacklist.hiddenNote
        func model(_ subtitle: String, _ mode: WalletViewMode, amount: String = "12 VAL") -> AssetViewModel {
            AssetViewModel(identifier: "id", title: "Validator", subtitle: subtitle, amountText: amount, fiatText: "", mode: mode)
        }
        XCTAssertEqual(AssetListCell.subtitle(of: model(note, .edit), symbol: "VAL"), "12 VAL · " + AssetBlacklist.hiddenNote)
        XCTAssertEqual(AssetListCell.subtitle(of: model(note, .view), symbol: "VAL"), note)
        XCTAssertEqual(AssetListCell.subtitle(of: model(WalletUX.balanceUnavailableText, .edit, amount: ""), symbol: "VAL"),
                       WalletUX.balanceUnavailableText, "no amount, nothing moves")
    }
    func testPoolRowKeepsItsAmountsInSightWhileEditing() throws {
        func row(_ mode: WalletViewMode) -> PoolListItem {
            PoolListItem(poolInfo: PoolInfo(baseAssetId: WalletAssetId.xor.rawValue, targetAssetId: WalletAssetId.val.rawValue, poolId: "one", accountId: ""),
                poolViewModel: PoolViewModel(identifier: "one", title: "XOR-VAL", subtitle: "1 XOR - 2 VAL", fiatText: "$3", mode: mode))
        }
        let cell = PoolListCell(style: .default, reuseIdentifier: nil)
        cell.set(item: row(.edit), context: nil)
        let view = try XCTUnwrap(descendants(PoolView.self, in: cell).first)
        XCTAssertEqual(view.amountUpLabel.superview?.isHidden, true)
        XCTAssertEqual(view.subtitleLabel.text, "1 XOR\n2 VAL", "One pooled amount per line, as out of editing")
        XCTAssertEqual(view.subtitleLabel.accessibilityLabel, "1 XOR - 2 VAL")
        XCTAssertFalse(view.subtitleLabel.isHidden)
        cell.set(item: row(.view), context: nil)
        XCTAssertEqual(view.amountUpLabel.superview?.isHidden, false)
        XCTAssertTrue(view.subtitleLabel.isHidden)
        XCTAssertEqual(view.amountUpLabel.text, "1 XOR\n2 VAL", "One pooled amount per line")
    }
    /// The whole text of `label` fits its bounds at its smallest allowed scale: it is never cut with "…".
    private func assertNotTruncated(_ label: UILabel, file: StaticString = #filePath, line: UInt = #line) {
        assertLabelShowsAllItsText(label, file: file, line: line)
    }
    func testALongAssetAmountIsNeverCutAndTheNameKeepsItsSymbol() throws {
        let cell = AssetListCell(style: .default, reuseIdentifier: nil)
        cell.set(item: assetRow(amount: "123,456,789.123456 PSWAP", subtitle: "VAL", mode: .view), context: nil)
        cell.frame = CGRect(x: 0, y: 0, width: 375, height: 64); cell.layoutIfNeeded()
        let view = try XCTUnwrap(descendants(AssetView.self, in: cell).first)
        assertNotTruncated(view.amountUpLabel)
        XCTAssertGreaterThanOrEqual(view.infoStackView.bounds.width + 0.5, RowNameWidth.of("VAL"))
    }
    func testLongPooledAmountsAreNeverCutAndThePairStaysWhole() throws {
        let cell = PoolListCell(style: .default, reuseIdentifier: nil)
        cell.set(item: PoolListItem(poolInfo: PoolInfo(baseAssetId: WalletAssetId.xor.rawValue, targetAssetId: WalletAssetId.val.rawValue, poolId: "one", accountId: ""),
            poolViewModel: PoolViewModel(identifier: "one", title: "XOR-PSWAP", subtitle: "123,456,789.123456 PSWAP", fiatText: "$3")), context: nil)
        // The amount does not fit beside the pair at 375 points: it stands under it and the row grows.
        layOut(cell, width: 375, category: .large)
        let view = try XCTUnwrap(descendants(PoolView.self, in: cell).first)
        assertNotTruncated(view.amountUpLabel)
        assertLabelDrawsItsLinesAtItsOwnSize(view.amountUpLabel)
        XCTAssertGreaterThanOrEqual(view.titleLabel.bounds.width + 0.5, RowNameWidth.of("XOR-PSWAP"), "the pair is whole on one line")
        assertNotTruncated(view.titleLabel)
    }
    /// The cell as a table lays it out: at `width`, as tall as it asks to be, at `category`.
    private func layOut(_ cell: UITableViewCell, width: CGFloat, category: UIContentSizeCategory) {
        if #available(iOS 17.0, *) { cell.traitOverrides.preferredContentSizeCategory = category }
        cell.frame = CGRect(x: 0, y: 0, width: width, height: 200)
        cell.layoutIfNeeded()
        let height = cell.contentView.systemLayoutSizeFitting(
            CGSize(width: width, height: 0), withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel).height
        cell.frame = CGRect(x: 0, y: 0, width: width, height: max(44, ceil(height)))
        cell.layoutIfNeeded()
    }
    /// The cell as a table sizes one it has never laid out: measured for `width` first, laid out after.
    private func measureThenLayOut(_ cell: UITableViewCell, width: CGFloat) {
        let height = cell.systemLayoutSizeFitting(
            CGSize(width: width, height: 0), withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel).height
        cell.frame = CGRect(x: 0, y: 0, width: width, height: ceil(height))
        cell.layoutIfNeeded()
    }
    private let sizes: [(CGFloat, UIContentSizeCategory)] = [
        (320, .large), (375, .large), (320, .accessibilityExtraLarge), (375, .accessibilityExtraLarge),
        (320, .accessibilityExtraExtraExtraLarge)
    ]
    private func longPool(_ mode: WalletViewMode = .view, title: String = "XOR-PSWAP",
                          amounts: String = "123,456.123456 XOR - 9,876,543.21 PSWAP",
                          fiat: String = "$1,234,567.89") -> PoolListItem {
        PoolListItem(poolInfo: PoolInfo(baseAssetId: WalletAssetId.xor.rawValue, targetAssetId: WalletAssetId.pswap.rawValue, poolId: "one", accountId: ""),
                     poolViewModel: PoolViewModel(identifier: "one", title: title, subtitle: amounts, fiatText: fiat, mode: mode))
    }
    /// `labels` stand one under the other, in order, all inside `view`.
    private func assertStacked(_ labels: [UILabel], in view: UIView, _ context: String,
                               file: StaticString = #filePath, line: UInt = #line) {
        let frames = labels.map { $0.convert($0.bounds, to: view) }
        for (upper, lower) in zip(frames, frames.dropFirst()) {
            XCTAssertLessThanOrEqual(upper.maxY, lower.minY + 0.5, context, file: file, line: line)
        }
        for frame in frames {
            XCTAssertTrue(view.bounds.insetBy(dx: -0.5, dy: -0.5).contains(frame), "\(frame) in \(view.bounds) \(context)", file: file, line: line)
        }
    }
    /// Two long amounts on a narrow phone stand under the pair, each on its line at the size the row
    /// chose, the pair whole on one line above them and their value under them. The table's
    /// measurement of a row it has not laid out yet already holds all of it.
    func testLongPooledAmountsStandUnderThePairOnANarrowPhone() throws {
        // At 320 points two six-figure amounts; at 375 one of nine figures: neither fits beside the pair.
        let rows: [(CGFloat, String, String)] = [
            (320, "123,456.123456 XOR - 9,876,543.21 PSWAP", "123,456.123456 XOR\n9,876,543.21 PSWAP"),
            (375, "123,456.123456 XOR - 123,456,789.123 PSWAP", "123,456.123456 XOR\n123,456,789.123 PSWAP")
        ]
        for (width, pooled, lines) in rows {
            let cell = PoolListCell(style: .default, reuseIdentifier: nil)
            cell.set(item: longPool(amounts: pooled), context: nil)
            measureThenLayOut(cell, width: width)
            let view = try XCTUnwrap(descendants(PoolView.self, in: cell).first)
            let context = "\(Int(width)) pt"
            XCTAssertEqual(view.amountFit.placement, .under, context)
            XCTAssertEqual(view.amountFit.scale, 1, "under the pair the amounts have the room for their full size, \(context)")
            XCTAssertEqual(view.amountUpLabel.text, lines, context)
            assertLabelDrawsItsLinesAtItsOwnSize(view.amountUpLabel, context)
            assertLabelDrawsItsLinesAtItsOwnSize(view.titleLabel, context)
            XCTAssertLessThan(view.titleLabel.bounds.height, 2 * view.titleLabel.font.lineHeight, "the pair is on one line, \(context)")
            assertLabelDrawsItsLinesAtItsOwnSize(view.amountDownLabel, context)
            assertStacked([view.titleLabel, view.amountUpLabel, view.amountDownLabel], in: view, context)
            let title = view.titleLabel.convert(view.titleLabel.bounds, to: view)
            let amounts = view.amountUpLabel.convert(view.amountUpLabel.bounds, to: view)
            XCTAssertEqual(amounts.minX, title.minX, accuracy: 0.5, "the amounts start where the pair does, \(context)")
            XCTAssertEqual(drawnAlignment(of: view.amountUpLabel), drawnAlignment(of: view.titleLabel), context)
            XCTAssertFalse(view.hasAmbiguousLayout, context)
            XCTAssertEqual(view.bounds.height, cell.contentView.bounds.height, accuracy: 0.5, "the row is as tall as it was measured, \(context)")
        }
    }
    /// Short amounts stay at the trailing edge beside the pair, at full size, also at 320 points.
    func testShortPooledAmountsStayBesideThePair() throws {
        for width in [CGFloat(320), 375, 430] {
            let cell = PoolListCell(style: .default, reuseIdentifier: nil)
            cell.set(item: longPool(title: "XOR-VAL", amounts: "1.5 XOR - 2.25 VAL", fiat: "$30"), context: nil)
            measureThenLayOut(cell, width: width)
            let view = try XCTUnwrap(descendants(PoolView.self, in: cell).first)
            let context = "\(Int(width)) pt"
            XCTAssertEqual(view.amountFit, RowAmountFit(placement: .beside, scale: 1, text: "1.5 XOR\n2.25 VAL"), context)
            assertLabelDrawsItsLinesAtItsOwnSize(view.amountUpLabel, context)
            assertLabelDrawsItsLinesAtItsOwnSize(view.titleLabel, context)
            let title = view.titleLabel.convert(view.titleLabel.bounds, to: view)
            let amounts = view.amountUpLabel.convert(view.amountUpLabel.bounds, to: view)
            XCTAssertGreaterThanOrEqual(amounts.minX, title.maxX + 7.5, context)
            XCTAssertEqual(amounts.maxX, view.bounds.maxX, accuracy: 0.5, "at the trailing edge, \(context)")
            XCTAssertEqual(drawnAlignment(of: view.amountUpLabel), .right, context)
            assertStacked([view.amountUpLabel, view.amountDownLabel], in: view, context)
            // Two lines of amounts do not squeeze their value line out of the row.
            assertLabelDrawsItsLinesAtItsOwnSize(view.amountDownLabel, context)
            XCTAssertGreaterThanOrEqual(view.bounds.height + 0.5, view.amountUpLabel.bounds.height + 4 + view.amountDownLabel.bounds.height + 16, context)
        }
    }
    /// Beside the pair long amounts get smaller first, never below 13 points (still larger than the
    /// value line under them); the pair is not wrapped or cut to make room.
    func testPooledAmountsGetSmallerBesideThePairBeforeTheyMoveUnderIt() throws {
        let cell = PoolListCell(style: .default, reuseIdentifier: nil)
        cell.set(item: longPool(amounts: "12,345.678 XOR - 9,876,543.21 PSWAP", fiat: "$1,234.56"), context: nil)
        measureThenLayOut(cell, width: 375)
        let view = try XCTUnwrap(descendants(PoolView.self, in: cell).first)
        XCTAssertEqual(view.amountFit.placement, .beside)
        XCTAssertLessThan(view.amountFit.scale, 1)
        XCTAssertGreaterThanOrEqual(view.amountFit.scale, RowAmountFit.besideScale)
        assertLabelDrawsItsLinesAtItsOwnSize(view.amountUpLabel)
        assertLabelDrawsItsLinesAtItsOwnSize(view.titleLabel)
        assertLabelDrawsItsLinesAtItsOwnSize(view.amountDownLabel)
        assertStacked([view.amountUpLabel, view.amountDownLabel], in: view, "375 pt")
        XCTAssertLessThan(view.titleLabel.bounds.height, 2 * view.titleLabel.font.lineHeight)
        let drawn: UIFont = try XCTUnwrap(view.amountUpLabel.attributedText?.attribute(.font, at: 0, effectiveRange: nil) as? UIFont)
        let value: UIFont = try XCTUnwrap(view.amountDownLabel.attributedText?.attribute(.font, at: 0, effectiveRange: nil) as? UIFont)
        XCTAssertGreaterThan(drawn.pointSize, value.pointSize, "the amounts stay the larger line")
    }
    /// A row that is bound again to shorter amounts, or to another width, moves its amounts back.
    func testAPoolRowFitsItsAmountsAgainWhenTheyOrTheWidthChange() throws {
        let cell = PoolListCell(style: .default, reuseIdentifier: nil)
        cell.set(item: longPool(), context: nil)
        measureThenLayOut(cell, width: 320)
        let view = try XCTUnwrap(descendants(PoolView.self, in: cell).first)
        XCTAssertEqual(view.amountFit.placement, .under)
        cell.set(item: longPool(amounts: "1 XOR - 2 PSWAP", fiat: "$3"), context: nil)
        measureThenLayOut(cell, width: 320)
        XCTAssertEqual(view.amountFit, RowAmountFit(placement: .beside, scale: 1, text: "1 XOR\n2 PSWAP"))
        XCTAssertEqual(view.amountUpLabel.text, "1 XOR\n2 PSWAP")
        cell.set(item: longPool(), context: nil)
        measureThenLayOut(cell, width: 320)
        XCTAssertEqual(view.amountFit.placement, .under)
        measureThenLayOut(cell, width: 834)
        XCTAssertEqual(view.amountFit, RowAmountFit(placement: .beside, scale: 1, text: "123,456.123456 XOR\n9,876,543.21 PSWAP"))
        assertLabelDrawsItsLinesAtItsOwnSize(view.amountUpLabel)
        cell.set(item: longPool(.edit), context: nil)
        measureThenLayOut(cell, width: 320)
        XCTAssertEqual(view.amountFit.placement, .beside, "editing has no amount column to place")
        XCTAssertEqual(view.amountUpLabel.superview?.isHidden, true)
        XCTAssertEqual(view.subtitleLabel.text, "123,456.123456 XOR\n9,876,543.21 PSWAP")
        assertLabelDrawsItsLinesAtItsOwnSize(view.subtitleLabel)
    }
    /// The fit itself: beside at full size, beside smaller, under, and a line of its own for the
    /// symbol when even the row's whole width is too narrow for an amount.
    func testRowAmountFitChoosesWhereAndHowLargeTheAmountsAreDrawn() {
        let font = FontType.amountM
        let amounts = "123,456.123 XOR\n9,876,543.21 PSWAP"
        let natural = RowAmountFit.width(of: amounts, font: font)
        XCTAssertEqual(natural, RowAmountFit.width(of: "9,876,543.21 PSWAP", font: font), "the widest line counts")
        func fit(row: CGFloat, name: CGFloat = 96, value: CGFloat = 40) -> RowAmountFit {
            RowAmountFit.fit(amounts: amounts, font: font, value: value, name: name, row: row, spacing: 8)
        }
        XCTAssertEqual(fit(row: 96 + 8 + natural), RowAmountFit(placement: .beside, scale: 1, text: amounts))
        let smaller = fit(row: 96 + 8 + natural - 10)
        XCTAssertEqual(smaller.placement, .beside)
        XCTAssertLessThan(smaller.scale, 1)
        XCTAssertGreaterThanOrEqual(smaller.scale, RowAmountFit.besideScale)
        XCTAssertLessThanOrEqual(RowAmountFit.width(of: amounts, font: font, scale: smaller.scale), natural - 10 + 0.5)
        let floor = RowAmountFit.width(of: amounts, font: font, scale: RowAmountFit.besideScale)
        XCTAssertEqual(fit(row: 96 + 8 + floor).placement, .beside, "down to 13 points")
        XCTAssertEqual(FontType.amountM.scaled(by: RowAmountFit.smallestScale).font.pointSize, 13, "never below 13 points")
        XCTAssertEqual(fit(row: 96 + 8 + floor - 2), RowAmountFit(placement: .under, scale: 1, text: amounts),
                       "past it the amounts go under the pair, at full size when the row holds them")
        XCTAssertEqual(fit(row: 96 + 8 + natural, value: natural + 20).placement, .under, "a value line too wide beside the pair")
        let narrow = fit(row: natural - 20)
        XCTAssertEqual(narrow.placement, .under)
        XCTAssertLessThan(narrow.scale, 1)
        XCTAssertLessThanOrEqual(RowAmountFit.width(of: amounts, font: font, scale: narrow.scale), natural - 20 + 0.5)
        let tiny = fit(row: RowAmountFit.width(of: amounts, font: font, scale: RowAmountFit.smallestScale) - 4)
        XCTAssertEqual(tiny.placement, .under)
        XCTAssertEqual(tiny.text, "123,456.123\nXOR\n9,876,543.21\nPSWAP", "each symbol on its own line as the last resort")
        XCTAssertEqual(RowAmountFit.symbolsOnTheirOwnLines("XOR \u{2066}<0.001\u{2069}\n5 VAL"), "XOR\n\u{2066}<0.001\u{2069}\n5\nVAL")
        // The symbol is split off at its own end: a number grouped with spaces stays whole.
        XCTAssertEqual(RowAmountFit.symbolsOnTheirOwnLines("XOR 1 234 567,5"), "XOR\n1 234 567,5")
        XCTAssertEqual(RowAmountFit.symbolsOnTheirOwnLines("1 234 567,5 XOR"), "1 234 567,5\nXOR")
        // Under the pair the amounts get no smaller than beside it: the dollar line stays the smaller one.
        let squeezed = fit(row: RowAmountFit.width(of: amounts, font: font, scale: RowAmountFit.smallestScale) - 1)
        XCTAssertGreaterThanOrEqual(squeezed.scale, RowAmountFit.smallestScale)
        XCTAssertGreaterThan(FontType.amountM.scaled(by: squeezed.scale).font.pointSize, FontType.textBoldXS.font.pointSize)
        XCTAssertFalse(tiny.breaksInsideNumbers)
        XCTAssertEqual(RowAmountFit.fit(amounts: "", font: font, value: 40, name: 96, row: 200, spacing: 8),
                       RowAmountFit(placement: .beside, scale: 1, text: ""))
        // A number of dozens of digits is wider than a narrow row even alone at the smallest size: its
        // line runs on to the next instead of being cut.
        let huge = RowAmountFit.fit(amounts: "340,282,366,920,938,463,463,374,607,431,768,211,455 XOR", font: font,
                                    value: 0, name: 96, row: 150, spacing: 8)
        XCTAssertEqual(huge, RowAmountFit(placement: .under, scale: RowAmountFit.smallestScale,
                                          text: "340,282,366,920,938,463,463,374,607,431,768,211,455\nXOR", breaksInsideNumbers: true))
    }
    /// Such a number in a row: the label breaks inside it and grows; every digit is drawn.
    func testANumberWiderThanTheRowRunsOnToTheNextLine() throws {
        let cell = PoolListCell(style: .default, reuseIdentifier: nil)
        cell.set(item: longPool(amounts: "340,282,366,920,938,463,463,374,607,431,768,211,455 XOR - 2 PSWAP", fiat: ""), context: nil)
        measureThenLayOut(cell, width: 320)
        let view = try XCTUnwrap(descendants(PoolView.self, in: cell).first)
        XCTAssertTrue(view.amountFit.breaksInsideNumbers)
        let label = view.amountUpLabel
        let text = try XCTUnwrap(label.attributedText)
        XCTAssertEqual((text.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)?.lineBreakMode, .byCharWrapping)
        XCTAssertEqual(label.numberOfLines, 0)
        let needed = ceil(text.boundingRect(with: CGSize(width: label.bounds.width, height: .greatestFiniteMagnitude),
                                            options: [.usesLineFragmentOrigin], context: nil).height)
        XCTAssertGreaterThanOrEqual(label.bounds.height + 1, needed, "the label is as tall as its wrapped digits")
        XCTAssertGreaterThan(label.bounds.height, 4.5 * label.font.lineHeight, "five lines or more: the number, XOR, 2, PSWAP")
        XCTAssertTrue(view.bounds.insetBy(dx: -0.5, dy: -0.5).contains(label.convert(label.bounds, to: view)))
    }
    /// A change of palette redraws a row; the dollar value under its amounts stays.
    func testAPaletteChangeKeepsTheValueLineUnderTheAmounts() throws {
        let poolCell = PoolListCell(style: .default, reuseIdentifier: nil)
        poolCell.set(item: poolRow("one", "XOR-VAL"), context: nil)
        let pool = try XCTUnwrap(descendants(PoolView.self, in: poolCell).first)
        pool.sora.styleDidChange(options: [.palette])
        XCTAssertFalse(pool.amountDownLabel.isHidden)
        XCTAssertEqual(pool.amountDownLabel.attributedText?.string, "$3")
        XCTAssertEqual(pool.amountUpLabel.text, "1 XOR\n2 VAL")
        let assetCell = AssetListCell(style: .default, reuseIdentifier: nil)
        assetCell.set(item: assetRow(amount: "12 VAL", mode: .view), context: nil)
        let asset = try XCTUnwrap(descendants(AssetView.self, in: assetCell).first)
        asset.sora.styleDidChange(options: [.palette])
        XCTAssertFalse(asset.amountDownLabel.isHidden)
        XCTAssertEqual(asset.amountDownLabel.attributedText?.string, "$2")
        XCTAssertEqual(asset.amountUpLabel.text, "12 VAL")
    }
    /// A row with no price yet keeps its value line through a change of palette: the price that arrives
    /// after it is shown, not left hidden.
    func testAPaletteChangeBeforeThePriceArrivesKeepsTheValueLineShowing() throws {
        let cell = PoolListCell(style: .default, reuseIdentifier: nil)
        cell.set(item: longPool(title: "XOR-VAL", amounts: "1 XOR - 2 VAL", fiat: ""), context: nil)
        let pool = try XCTUnwrap(descendants(PoolView.self, in: cell).first)
        pool.sora.styleDidChange(options: [.palette])
        cell.set(item: longPool(title: "XOR-VAL", amounts: "1 XOR - 2 VAL", fiat: "$3"), context: nil)
        XCTAssertFalse(pool.amountDownLabel.isHidden)
        XCTAssertEqual(pool.amountDownLabel.attributedText?.string, "$3")
        let assetCell = AssetListCell(style: .default, reuseIdentifier: nil)
        assetCell.set(item: assetRow(amount: "12 VAL", fiat: "", mode: .view), context: nil)
        let asset = try XCTUnwrap(descendants(AssetView.self, in: assetCell).first)
        asset.sora.styleDidChange(options: [.palette])
        assetCell.set(item: assetRow(amount: "12 VAL", mode: .view), context: nil)
        XCTAssertFalse(asset.amountDownLabel.isHidden)
        XCTAssertEqual(asset.amountDownLabel.attributedText?.string, "$2")
    }
    /// Showing the favourite button takes 56 points of the row: the amounts are fitted again.
    func testAPoolRowFitsItsAmountsAgainWhenTheFavouriteButtonTakesItsShare() throws {
        let cell = PoolListCell(style: .default, reuseIdentifier: nil)
        // Beside the pair with 6 points to spare at 375: not with the button shown.
        cell.set(item: longPool(amounts: "12,345.678 XOR - 9,876,543.21 PSWAP", fiat: "$1,234.56"), context: nil)
        measureThenLayOut(cell, width: 375)
        let view = try XCTUnwrap(descendants(PoolView.self, in: cell).first)
        XCTAssertEqual(view.amountFit.placement, .beside)
        view.sora.mode = .selection
        XCTAssertFalse(view.favoriteButton.isHidden)
        measureThenLayOut(cell, width: 375)
        XCTAssertEqual(view.amountFit.placement, .under)
        assertLabelDrawsItsLinesAtItsOwnSize(view.amountUpLabel)
        assertLabelDrawsItsLinesAtItsOwnSize(view.titleLabel)
        view.sora.mode = .view
        measureThenLayOut(cell, width: 375)
        XCTAssertEqual(view.amountFit.placement, .beside)
    }
    /// A real two-amount pool at 320 and 375 points and at a large accessibility size, browsing and
    /// editing: nothing is cut and the layout is never ambiguous.
    func testATwoAmountPoolRowFitsAtEveryWidthAndTextSize() throws {
        for (width, category) in sizes {
            for mode in [WalletViewMode.view, .edit] {
                let cell = PoolListCell(style: .default, reuseIdentifier: nil)
                cell.set(item: PoolListItem(poolInfo: PoolInfo(baseAssetId: WalletAssetId.xor.rawValue, targetAssetId: WalletAssetId.pswap.rawValue, poolId: "one", accountId: ""),
                    poolViewModel: PoolViewModel(identifier: "one", title: "XOR-PSWAP", subtitle: "123,456.123456 XOR - 9,876,543.21 PSWAP",
                                                 fiatText: "$1,234,567.89", mode: mode)), context: nil)
                layOut(cell, width: width, category: category)
                let view = try XCTUnwrap(descendants(PoolView.self, in: cell).first)
                let context = "\(Int(width)) pt, \(category.rawValue), \(mode)"
                XCTAssertFalse(view.hasAmbiguousLayout, context)
                assertLabelShowsAllItsText(view.titleLabel, context)
                if mode == .edit {
                    XCTAssertEqual(view.subtitleLabel.text, "123,456.123456 XOR\n9,876,543.21 PSWAP", context)
                    assertLabelShowsAllItsText(view.subtitleLabel, context)
                    assertLabelDrawsItsLinesAtItsOwnSize(view.subtitleLabel, context)
                    assertStacked([view.titleLabel, view.subtitleLabel], in: view, context)
                } else {
                    XCTAssertEqual(view.amountUpLabel.text, "123,456.123456 XOR\n9,876,543.21 PSWAP", context)
                    assertLabelShowsAllItsText(view.amountUpLabel, context)
                    assertLabelDrawsItsLinesAtItsOwnSize(view.amountUpLabel, context)
                    assertLabelShowsAllItsText(view.amountDownLabel, context)
                    assertStacked([view.amountUpLabel, view.amountDownLabel], in: view, context)
                }
                assertLabelDrawsItsLinesAtItsOwnSize(view.titleLabel, context)
            }
        }
    }
    func testALongAssetRowFitsAtEveryWidthAndTextSize() throws {
        for (width, category) in sizes {
            for mode in [WalletViewMode.view, .edit] {
                let cell = AssetListCell(style: .default, reuseIdentifier: nil)
                cell.set(item: assetRow(amount: "123,456,789.123456 PSWAP", subtitle: "VAL", mode: mode), context: nil)
                layOut(cell, width: width, category: category)
                let view = try XCTUnwrap(descendants(AssetView.self, in: cell).first)
                let context = "\(Int(width)) pt, \(category.rawValue), \(mode)"
                XCTAssertFalse(view.hasAmbiguousLayout, context)
                if mode == .edit {
                    assertLabelShowsAllItsText(view.subtitleLabel, context)
                } else {
                    assertLabelShowsAllItsText(view.amountUpLabel, context)
                }
            }
        }
    }
    /// `top` is above `bottom` and drawn larger.
    private func assertLabel(_ top: SoramitsuLabel, isOver bottom: SoramitsuLabel, in view: UIView,
                             file: StaticString = #filePath, line: UInt = #line) throws {
        let topFrame = top.convert(top.bounds, to: view), bottomFrame = bottom.convert(bottom.bounds, to: view)
        XCTAssertLessThanOrEqual(topFrame.midY, bottomFrame.minY + 0.5, file: file, line: line)
        func size(_ label: UILabel) -> CGFloat {
            let attributed = label.attributedText.flatMap { $0.length > 0 ? $0.attribute(.font, at: 0, effectiveRange: nil) as? UIFont : nil }
            let font: UIFont = attributed ?? label.font
            return font.pointSize
        }
        XCTAssertGreaterThan(size(top), size(bottom), file: file, line: line)
    }
    private func descendants<T: UIView>(_ type: T.Type, in view: UIView) -> [T] {
        ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { descendants(type, in: $0) }
    }
    private func screen() -> (ProductListViewController, ProductScreenModel) {
        let model = ProductScreenModel(); let screen = ProductListViewController(viewModel: model); screen.loadViewIfNeeded()
        screen.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844); screen.view.layoutIfNeeded(); return (screen, model)
    }
    func testProductScreenBuildsSearchAndForwardsInitialLoad() throws {
        let (screen, model) = screen(); XCTAssertEqual(model.loads, 1)
        XCTAssertEqual(screen.navigationItem.title, "Choose asset")
        XCTAssertEqual(screen.navigationItem.searchController?.searchBar.placeholder, "Search assets")
        XCTAssertNotNil(screen.navigationItem.leftBarButtonItem); XCTAssertNotNil(screen.navigationItem.rightBarButtonItem)
    }
    func testProductScreenEditAndDoneUpdateModelAndDragCapability() throws {
        let (screen, model) = screen(); let table = try XCTUnwrap(descendants(SoramitsuTableView.self, in: screen.view).first)
        screen.editTapped(); XCTAssertEqual(model.mode, .edit); XCTAssertTrue(table.dragInteractionEnabled); XCTAssertNil(screen.navigationItem.rightBarButtonItem)
        screen.doneTapped(); XCTAssertEqual(model.mode, .view); XCTAssertFalse(table.dragInteractionEnabled); XCTAssertNotNil(screen.navigationItem.rightBarButtonItem)
    }
    func testProductScreenSelectionModeOmitsEditingAction() {
        let (screen, model) = screen(); model.mode = .selection
        XCTAssertNil(screen.navigationItem.leftBarButtonItem); XCTAssertNotNil(screen.navigationItem.rightBarButtonItem)
    }
    func testProductScreenForwardsSearchPresentationAndText() throws {
        let (screen, model) = screen(); let search = try XCTUnwrap(screen.navigationItem.searchController)
        screen.willPresentSearchController(search); XCTAssertTrue(model.isActiveSearch)
        search.searchBar.text = "VAL"; screen.updateSearchResults(for: search); XCTAssertEqual(model.searchText, "VAL")
        screen.willDismissSearchController(search); XCTAssertFalse(model.isActiveSearch)
        screen.crossButtonTapped(); XCTAssertEqual(model.dismissals, 1)
    }
    func testProductScreenShowsEmptyStateOnlyDuringAnEmptySearch() async throws {
        let (screen, model) = screen(); model.isActiveSearch = true; model.setupItems?([])
        try await Task.sleep(nanoseconds: 20_000_000)
        let label = try XCTUnwrap(descendants(SoramitsuLabel.self, in: screen.view).first { !($0.text ?? "").isEmpty })
        XCTAssertFalse(label.isHidden)
        model.isActiveSearch = false; model.setupItems?([]); try await Task.sleep(nanoseconds: 20_000_000)
        XCTAssertTrue(label.isHidden)
    }
    func testEmptyTokenSearchCanRestoreTheCatalogWithoutClosing() async throws {
        let screen = previewTokenPicker()
        screen.loadViewIfNeeded()
        let search = try XCTUnwrap(screen.navigationItem.searchController)
        let model = try XCTUnwrap(screen.viewModel as? SelectAssetViewModel)
        await settleRows(model)
        screen.willPresentSearchController(search)
        search.searchBar.text = "no-such-token"
        screen.updateSearchResults(for: search)
        let clear = try XCTUnwrap(descendants(UIButton.self, in: screen.view).first { $0.currentTitle == "Clear search" })
        await until { !clear.isHidden }
        XCTAssertFalse(clear.isHidden)
        XCTAssertTrue(model.filteredAssetItems.isEmpty)
        clear.sendActions(for: .touchUpInside)
        await until { clear.isHidden }
        XCTAssertTrue(clear.isHidden)
        XCTAssertEqual(model.searchText, "")
        XCTAssertEqual(model.filteredAssetItems.count, model.assetItems.count)
        XCTAssertFalse(model.filteredAssetItems.isEmpty)
        XCTAssertEqual(screen.navigationItem.rightBarButtonItem?.accessibilityLabel, "Close")
    }
    func testAssetListCellRebindsItsTitleAndFavoritePermission() throws {
        let cell = AssetListCell(style: .default, reuseIdentifier: nil)
        cell.set(item: item(manager.assets[1]), context: nil)
        let view = try XCTUnwrap(descendants(AssetView.self, in: cell).first)
        XCTAssertEqual(view.titleLabel.text, "Validator"); XCTAssertTrue(view.favoriteButton.isEnabled)
        cell.set(item: item(manager.assets[0]), context: nil)
        XCTAssertEqual(view.titleLabel.text, "XOR"); XCTAssertFalse(view.favoriteButton.isEnabled)
    }
    func testZeroBalanceCellUsesOnlyTheLatestToggleHandler() throws {
        let cell = ZeroBalanceCell(style: .default, reuseIdentifier: nil); let first = ZeroBalanceItem(isShown: false); let second = ZeroBalanceItem(isShown: true)
        var old = 0; var current = 0; first.buttonHandler = { old += 1 }; second.buttonHandler = { current += 1 }
        cell.set(item: first, context: nil); cell.set(item: second, context: nil)
        try XCTUnwrap(descendants(SoramitsuButton.self, in: cell).first).sendActions(for: .touchUpInside)
        XCTAssertEqual(old, 0); XCTAssertEqual(current, 1)
    }
}
/// Exercise the same factory, balance states and search as the transaction pickers.
@MainActor
func previewTokenPicker(many: Bool = false) -> ProductListViewController {
    let manager = ProductAssets()
    let fiat = ProductFiat()
    let provider = ProductBalances()
    let native = [WalletAssetId.xor, .val, .pswap, .tbcd, .xstusd].map(\.rawValue)
    let amounts: [Decimal] = [12345.678, 320.5, 0.00000001, 0, 750]
    let tokens = Array(ScreenFitTests.moreTokens.prefix(many ? 20 : 7)) + [("DAI", "Dai Stablecoin", "", "")]
    manager.assets = tokens.enumerated().map { index, entry in
        let id = index < native.count ? native[index] : "0x03" + String(format: "%062lx", index + 1)
        if entry.0 == "KEN" {
            provider.unavailable.insert(id)
        } else {
            let amount = index < amounts.count ? amounts[index] : 0
            provider.balances.append(BalanceData(identifier: id, balance: AmountDecimal(value: amount)))
        }
        return AssetInfo(id: id, symbol: entry.0, chainId: "", precision: 18, icon: nil,
                         displayName: entry.1, visible: index < 3)
    }
    let model = SelectAssetViewModel(
        assetViewModelFactory: AssetViewModelFactory(walletAssets: manager.assets, assetManager: manager, fiatService: fiat,
                                                     selectedAssetId: WalletAssetId.xor.rawValue),
        fiatService: fiat, assetManager: manager, assetsProvider: provider, assetIds: manager.assets.map(\.identifier),
        marketCapService: ProductMarket(), priceInfoService: provider)
    model.assetBlacklist = FixedAssetBlacklist(AssetBlacklist(assetIds: [], source: .remote))
    return ProductListViewController(viewModel: model)
}

private final class ProductAssets: AssetManagerProtocol {
    static var networkAssets: [AssetInfo] = []
    var assets = [AssetInfo(id: WalletAssetId.xor.rawValue, symbol: "XOR", chainId: "", precision: 18, icon: nil, displayName: "SORA", visible: true),
        AssetInfo(id: WalletAssetId.val.rawValue, symbol: "VAL", chainId: "", precision: 18, icon: nil, displayName: "Validator", visible: true),
        AssetInfo(id: "custom-zero", symbol: "ZERO", chainId: "", precision: 18, icon: nil, displayName: "Zero asset", visible: false),
        AssetInfo(id: "custom-unknown", symbol: "UNKNOWN", chainId: "", precision: 18, icon: nil, displayName: "Unread asset", visible: false)]
    var saved: [[AssetInfo]] = []
    func assetInfo(for identifier: String) -> AssetInfo? { assets.first { $0.identifier == identifier } }
    func getAssetList() -> [AssetInfo]? { assets }
    func updateAssetList(_ list: [AssetInfo]) {}
    func saveAssetList(_ list: [AssetInfo]) { saved.append(list) }
    func sortedAssets(_ list: [WalletAsset], onlyVisible: Bool) -> [WalletAsset] { list }
    func visibleCount() -> UInt { 2 }
    func setup(for accountSettings: SelectedWalletSettings) {}
}
private actor ProductFiat: FiatServiceProtocol { func getFiat() async -> [PIExactFiatData] { [] } }
private final class ProductMarket: MarketCapServiceProtocol { func getMarketCap(for assets: [String]) async -> Set<MarketCapInfo> { [] } }
private final class ProductPrices: PriceInfoServiceProtocol {
    private let lock = NSLock(); private var count = 0
    var reply: ((Int) async -> PriceInfo)?
    var calls: Int { lock.lock(); defer { lock.unlock() }; return count }
    func getPriceInfo(for assets: [String]) async -> PriceInfo {
        let call = lock.withLock { count += 1; return count }
        return await reply?(call) ?? PriceInfo(fiatData: [], marketCapInfo: [])
    }
}
private final class ProductBalances: AssetProviderProtocol, PriceInfoServiceProtocol {
    var isAwaitingFirstRead = false
    func getPriceInfo(for assetIds: [String]) async -> PriceInfo {
        let prices = assetIds.prefix(3).map { PIExactFiatData(id: $0, priceUsd: try? PIQuantity("0.1")) }
        return PriceInfo(fiatData: prices, marketCapInfo: [])
    }
    var balances: [BalanceData] = []; var unavailable: Set<String> = []; var additions = 0; var removals = 0
    func getBalances(with assetIds: [String]) -> [BalanceData] { balances.filter { assetIds.contains($0.identifier) } }
    func unavailableBalanceAssetIds(among assetIds: [String]) -> Set<String> { unavailable.intersection(assetIds) }
    func add(observer: AssetProviderObserverProtocol) { additions += 1 }
    func remove(observer: AssetProviderObserverProtocol) { removals += 1 }
}
private final class ProductScreenModel: Produtable {
    var searchBarPlaceholder: String { "Search assets" }; var navigationTitle: String { "Choose asset" }
    var searchText = ""; var isActiveSearch = false
    var mode: WalletViewMode = .view { didSet { setupNavigationBar?(mode) } }
    var setupNavigationBar: ((WalletViewMode) -> Void)?
    var setupItems: (([SoramitsuTableViewItemProtocol]) -> Void)?
    var reloadItems: (([SoramitsuTableViewItemProtocol]) -> Void)?
    var dismiss: ((Bool) -> Void)?
    var loads = 0; var dismissals = 0
    func viewDidLoad() { loads += 1; setupNavigationBar?(mode) }
    func viewdismissed() { dismissals += 1 }
}

private final class ProductQR: WalletQREncoderProtocol {
    func encode(receiverInfo _: ReceiveInfo) throws -> Data {
        Data("substrate:test".utf8)
    }
}
private struct ProductShare: AccountShareFactoryProtocol {
    func createSources(for _: ReceiveInfo, qrImage _: UIImage) -> [Any] { [] }
}
private final class ProductPools: PoolsServiceInputProtocol {
    let state = PoolNetworkState(isPresented: false, isEnabled: false)
    let pool: PoolInfo? = nil

    func loadAccountPools() {}
    func getAccountPools() -> [PoolInfo] { pool.map { [$0] } ?? [] }
    var saved: [[PoolInfo]] = []
    func updatePools(_ pools: [PoolInfo]) { saved.append(pools) }
    func getPool(by _: String) -> PoolInfo? { pool }
    func getPool(by _: String, targetAssetId _: String) async -> PoolInfo? { pool }
    func loadPool(by _: String, targetAssetId _: String) async -> PoolInfo? { pool }
    func loadPairState(baseAssetId _: String, targetAssetId _: String) async throws -> PoolNetworkState { state }
    func loadPools(currentAsset _: AssetInfo) -> [PoolInfo] { [] }
    func loadTargetPools(for _: String) -> [PoolInfo] { [] }
    func appendDelegate(delegate _: PoolsServiceOutput) {}
}
private final class ProductFarms: DemeterFarmingServiceProtocol {
    func getUserFarmInfos(baseAssetId _: String?, targetAssetId _: String?) async -> [UserFarm] { [] }
    func loadUserFarmInfos(baseAssetId _: String?, targetAssetId _: String?, accountId _: Data) async throws -> [UserFarm] { [] }
    func getAllFarms() async throws -> [Farm] { [] }
    func getFarm(with _: String) -> Farm? { nil }
    func getFarmDetails(baseAssetId _: String, poolAssetId _: String, rewardAssetId _: String) async throws -> [Farm] { [] }
    func getSingleSidedXorFarmedPools(completion: @escaping ([UserFarmInfo]) -> Void) { completion([]) }
}
private final class ProductRoute: AssetListWireframeProtocol {
    var opened: [String] = []
    func showAssetDetails(on viewController: UIViewController?,
                          assetInfo: AssetInfo,
                          assetManager: AssetManagerProtocol,
                          fiatService: FiatServiceProtocol,
                          assetViewModelFactory: AssetViewModelFactory,
                          poolsService: PoolsServiceInputProtocol,
                          poolViewModelsFactory: PoolViewModelFactory,
                          providerFactory: BalanceProviderFactory,
                          networkFacade: WalletNetworkOperationFactoryProtocol?,
                          accountId: String,
                          address: String,
                          polkaswapNetworkFacade: PolkaswapNetworkOperationFactoryProtocol,
                          qrEncoder: WalletQREncoderProtocol,
                          sharingFactory: AccountShareFactoryProtocol,
                          referralFactory: ReferralsOperationFactoryProtocol,
                          assetsProvider: AssetProviderProtocol?,
                          marketCapService: MarketCapServiceProtocol,
                          farmingService: DemeterFarmingServiceProtocol) {
        opened.append(assetInfo.identifier)
    }
}
private final class ProductReferrals: ReferralsOperationFactoryProtocol {
    func createReferrerBalancesOperation() -> JSONRPCListOperation<JSONScaleDecodable<SoraPassport.Balance>>? { nil }
    func createExtrinsicSetReferrerOperation(with _: String) -> BaseOperation<String> {
        ClosureOperation { "" }
    }
    func createExtrinsicReserveReferralBalanceOperation(with _: BigUInt) -> BaseOperation<String> {
        ClosureOperation { "" }
    }
    func createExtrinsicUnreserveReferralBalanceOperation(with _: BigUInt) -> BaseOperation<String> {
        ClosureOperation { "" }
    }
    func createReferrerOperation() -> JSONRPCListOperation<String?>? { nil }
}
private final class ProductEngine: JSONRPCEngine {
    var url: URL?; var pendingEngineRequests: [JSONRPCRequest] { [] }
    func callMethod<P: Codable, T: Decodable>(_ method: String, params: P?, options: JSONRPCOptions, completion closure: ((Result<T, Error>) -> Void)?) throws -> UInt16 { XCTFail("Unexpected network request"); throw CancellationError() }
    func subscribe<P: Codable, T: Decodable>(_ method: String, params: P?, updateClosure: @escaping (T) -> Void, failureClosure: @escaping (Error, Bool) -> Void) throws -> UInt16 { XCTFail("Unexpected subscription"); throw CancellationError() }
    func cancelForIdentifier(_ identifier: UInt16) {}
    func generateRequestId() -> UInt16 { 1 }
    func addSubscription(_ subscription: JSONRPCSubscribing) {}
    func connectIfNeeded() {}
    func disconnectIfNeeded() {}
    func unsubsribe(_ identifier: UInt16) throws {}
}

@MainActor
final class PoolListLoadingCoverageTests: XCTestCase {
    private var language = "en"
    override func setUp() { super.setUp(); language = LocalizationManager.shared.selectedLocalization; LocalizationManager.shared.selectedLocalization = "en" }
    override func tearDown() { LocalizationManager.shared.selectedLocalization = language; super.tearDown() }
    private func pool(_ id: String = "pool", favorite: Bool = true, target: String = WalletAssetId.val.rawValue) -> PoolInfo {
        PoolInfo(baseAssetId: WalletAssetId.xor.rawValue, targetAssetId: target, poolId: id, isFavorite: favorite, accountId: "public pool fixture", baseAssetPooledByAccount: 2, targetAssetPooledByAccount: 3)
    }
    private func make(_ rows: [PoolInfo] = []) -> PoolLoadingFixture { PoolLoadingFixture(rows: rows) }
    private func wait(_ predicate: () -> Bool) async {
        for _ in 0..<200 { if predicate() { return }; try? await Task.sleep(nanoseconds: 10_000_000) }; XCTAssertTrue(predicate())
    }
    func testPoolListUsesOnePriceSnapshotAndPublishesOnMain() async throws {
        let rows = (0..<100).map { pool("pool-\($0)") }
        let f = make(rows)
        let reads = Counter()
        f.model.fiatService = FiatService(assets: {
            reads.increment()
            return try [WalletAssetId.xor, .val].map {
                PIAsset(id: $0.rawValue, priceUSD: try PIQuantity("2"), liquidity: nil, priceChangeDay: nil)
            }
        })
        f.model.setupItems = { _ in XCTAssertTrue(Thread.isMainThread) }
        f.model.viewDidLoad()
        await wait { f.model.poolItems.count == rows.count }
        XCTAssertEqual(reads.value, 1)
        XCTAssertEqual(f.model.poolItems.map(\.poolInfo.poolId), rows.map(\.poolId))
        XCTAssertTrue(f.model.poolItems.allSatisfy { $0.poolViewModel.fiatText == "$10" })
    }

    func testNewPoolListWinsWhenAnOlderQuoteFinishesLast() async throws {
        let f = make([pool("old")])
        let reads = Counter(), gate = TestGate()
        f.model.fiatService = FiatService(assets: {
            reads.increment()
            await gate.passed()
            return []
        })
        f.model.viewDidLoad()
        await wait { reads.value == 1 }
        f.model.fiatService = ProductFiat()
        f.model.loaded(pools: [pool("new")])
        await wait { f.model.poolItems.first?.poolInfo.poolId == "new" }
        gate.open()
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(f.model.poolItems.map(\.poolInfo.poolId), ["new"])
    }

    func testSavingFavoriteRetainsPositionsWithoutMetadata() async throws {
        let f = make([pool("missing", target: "unknown"), pool("visible")])
        f.model.viewDidLoad()
        await wait { f.model.poolItems.count == 1 }
        f.model.mode = .edit
        let row = try XCTUnwrap(f.model.poolItems.first)
        row.favoriteHandle?(row)
        f.model.mode = .view
        XCTAssertEqual(f.pools.saved.last?.map(\.poolId), ["missing", "visible"])
        XCTAssertEqual(f.pools.saved.last?.map(\.isFavorite), [true, false])
    }

    func testSavingDuringARefreshKeepsNewPositionsAndDoesNotRestoreOldAmounts() async throws {
        let f = make([pool("existing"), pool("removed")])
        f.model.viewDidLoad()
        await wait { f.model.poolItems.count == 2 }
        let reads = Counter(), gate = TestGate()
        f.model.fiatService = FiatService(assets: {
            reads.increment()
            await gate.passed()
            return []
        })
        var existing = pool("existing")
        existing.baseAssetPooledByAccount = 42
        f.model.loaded(pools: [existing, pool("added")])
        await wait { reads.value == 1 }
        f.model.mode = .edit
        let row = try XCTUnwrap(f.model.poolItems.first)
        row.favoriteHandle?(row)
        f.model.mode = .view
        gate.open()
        XCTAssertEqual(f.pools.saved.last?.map(\.poolId), ["existing", "added"])
        XCTAssertEqual(f.pools.saved.last?.first?.baseAssetPooledByAccount, 42)
        await wait { f.model.poolItems.first?.poolInfo.poolId == "added" }
        XCTAssertEqual(f.model.poolItems.last?.poolInfo.isFavorite, false)
        XCTAssertEqual(f.model.poolItems.last?.poolInfo.baseAssetPooledByAccount, 42)
    }

    func testPriceRefreshWaitsForSearchToFinishAndThenUsesFreshPrices() async throws {
        let f = make([pool()])
        f.model.viewDidLoad()
        await wait { f.model.poolItems.count == 1 }
        let original = try XCTUnwrap(f.model.poolItems.first)
        let reads = Counter(), gate = TestGate()
        f.model.fiatService = FiatService(assets: {
            reads.increment()
            await gate.passed()
            return []
        })
        NotificationCenter.default.post(name: PICatalogs.pricesDidChange, object: nil)
        await wait { reads.value == 1 }
        f.model.isActiveSearch = true
        f.model.fiatService = FiatService(assets: {
            return try [WalletAssetId.xor, .val].map {
                PIAsset(id: $0.rawValue, priceUSD: try PIQuantity("3"), liquidity: nil, priceChangeDay: nil)
            }
        })
        gate.open()
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertTrue(f.model.poolItems.first === original)
        f.model.isActiveSearch = false
        await wait { f.model.poolItems.first?.poolViewModel.fiatText == "$15" }
    }

    func testLoadingCreatesRowsFromTheActualPoolAmounts() async throws {
        let f = make([pool()]); f.model.viewDidLoad(); await wait { f.model.poolItems.count == 1 }
        let item = try XCTUnwrap(f.model.poolItems.first)
        XCTAssertEqual(item.poolViewModel.title, "XOR-VAL"); XCTAssertEqual(item.poolViewModel.subtitle, "2 XOR - 3 VAL")
        XCTAssertEqual(item.poolViewModel.fiatText, ""); XCTAssertEqual(item.poolInfo.poolId, "pool")
    }
    func testLoadingSortsSavedFavoritesAheadOfOrdinaryPools() async {
        let f = make([pool("ordinary", favorite: false), pool("favorite", favorite: true)])
        f.model.viewDidLoad(); await wait { f.model.poolItems.count == 2 }
        XCTAssertEqual(f.model.poolItems.map(\.poolInfo.poolId), ["favorite", "ordinary"])
        XCTAssertEqual(f.model.poolItems.map(\.poolViewModel.isFavorite), [true, false])
    }
    func testUnavailableTargetAssetDoesNotProduceAnIncompletePoolRow() async {
        let f = make([pool("invalid", target: "unavailable"), pool("valid")]); f.model.viewDidLoad()
        await wait { f.model.poolItems.count == 1 }; XCTAssertEqual(f.model.poolItems.first?.poolInfo.poolId, "valid")
    }
    func testEmptyInitialPoolSnapshotDismissesWithoutInventingRows() async {
        let f = make(); f.model.viewDidLoad(); await wait { !f.dismissals.isEmpty }
        XCTAssertEqual(f.dismissals, [false]); XCTAssertTrue(f.model.poolItems.isEmpty)
    }
    func testLoadedFavoriteActionPersistsTheChangedSavedPreference() async throws {
        let f = make([pool(favorite: false)]); f.model.viewDidLoad(); await wait { f.model.poolItems.count == 1 }
        let row = try XCTUnwrap(f.model.poolItems.first); try XCTUnwrap(row.favoriteHandle)(row)
        XCTAssertTrue(row.poolInfo.isFavorite); f.model.mode = .edit; f.model.mode = .view
        XCTAssertEqual(f.pools.saved.last?.first?.isFavorite, true)
    }
    func testLoadedRowTapForwardsTheExactPoolAndItsBoundServices() async throws {
        let f = make([pool()]); f.model.viewDidLoad(); await wait { f.model.poolItems.count == 1 }
        try XCTUnwrap(f.model.poolItems.first?.tapHandler)()
        XCTAssertEqual(f.route.pools.map(\.poolId), ["pool"]); XCTAssertTrue(f.route.assets === f.assets)
        XCTAssertTrue(f.route.provider === f.model.providerFactory); XCTAssertTrue(f.route.host === f.host)
    }
    func testReturningFromDetailsDismissesOnlyAfterAllPoolsHaveGone() async throws {
        let f = make([pool()]); f.model.viewDidLoad(); await wait { f.model.poolItems.count == 1 }
        try XCTUnwrap(f.model.poolItems.first?.tapHandler)(); f.route.dismiss?(); XCTAssertTrue(f.dismissals.isEmpty)
        f.model.poolItems = []; f.route.dismiss?(); XCTAssertEqual(f.dismissals, [false])
    }
    func testMissingPoolServiceCannotOpenAnIncompleteDetailsRoute() {
        let f = make(); f.model.poolsService = nil; f.model.showPoolDetails(poolInfo: pool())
        XCTAssertTrue(f.route.pools.isEmpty)
    }
    func testDismissalPublishesThePoolsSectionChange() {
        let f = make(); f.model.viewdismissed(); XCTAssertEqual(f.changedSections, [.pools])
    }
    func testPriceNotificationRebuildsTheCurrentRowsOutsideEditing() async throws {
        let f = make([pool()]); f.model.viewDidLoad(); await wait { f.model.poolItems.count == 1 }
        let original = try XCTUnwrap(f.model.poolItems.first)
        NotificationCenter.default.post(name: PICatalogs.pricesDidChange, object: nil)
        await wait { f.model.poolItems.first !== original }
        XCTAssertEqual(f.model.poolItems.first?.poolInfo.poolId, "pool")
    }
    func testPriceNotificationPreservesInProgressFavoriteEdits() async throws {
        let f = make([pool()]); f.model.viewDidLoad(); await wait { f.model.poolItems.count == 1 }
        let original = try XCTUnwrap(f.model.poolItems.first); f.model.mode = .edit
        NotificationCenter.default.post(name: PICatalogs.pricesDidChange, object: nil); try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertTrue(f.model.poolItems.first === original); XCTAssertEqual(original.poolViewModel.mode, .edit)
    }
    func testPriceNotificationPreservesTheCurrentSearchSnapshot() async throws {
        let f = make([pool()]); f.model.viewDidLoad(); await wait { f.model.poolItems.count == 1 }
        let original = try XCTUnwrap(f.model.poolItems.first); f.model.isActiveSearch = true; f.model.searchText = "val"
        NotificationCenter.default.post(name: PICatalogs.pricesDidChange, object: nil); try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertTrue(f.model.poolItems.first === original); XCTAssertTrue(f.model.filteredPoolItems.first === original)
    }
    func testPriceNotificationDoesNotReopenAnEmptyPoolList() async {
        let f = make(); f.model.viewDidLoad(); await wait { f.dismissals.count == 1 }
        NotificationCenter.default.post(name: PICatalogs.pricesDidChange, object: nil); try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(f.dismissals, [false]); XCTAssertTrue(f.model.poolItems.isEmpty)
    }
}

@MainActor
private final class PoolLoadingFixture {
    let assets = PoolLoadingAssets(), pools = PoolLoadingPools(), route = PoolLoadingRoute(), host = UIViewController()
    var model: PoolListViewModel!
    var dismissals = [Bool](), changedSections = [UpdatedSection]()
    init(rows: [PoolInfo]) {
        pools.rows = rows
        let network = WalletNetworkOperationFactoryProtocolMock(), fiat = ProductFiat()
        model = PoolListViewModel(poolsService: pools, assetManager: assets, fiatService: fiat,
            poolViewModelFactory: PoolViewModelFactory(walletAssets: assets.assets, assetManager: assets, fiatService: fiat),
            providerFactory: BalanceProviderFactory(accountId: "", cacheFacade: CoreDataCacheFacade.shared, networkOperationFactory: network, identifierFactory: SingleProviderIdentifierFactory()),
            operationFactory: network, assetsProvider: ProductBalances(), marketCapService: ProductMarket(), farmingService: ProductFarms(), feeProvider: FeeProvider(account: nil), updateHandler: { [weak self] in self?.changedSections.append($0) })
        model.wireframe = route; model.view = host; model.dismiss = { [weak self] in self?.dismissals.append($0) }
    }
}
private final class PoolLoadingAssets: AssetManagerProtocol {
    static var networkAssets: [AssetInfo] = []
    let assets = [(WalletAssetId.xor.rawValue, "XOR"), (WalletAssetId.val.rawValue, "VAL"), (WalletAssetId.pswap.rawValue, "PSWAP")].map {
        AssetInfo(id: $0.0, symbol: $0.1, chainId: "", precision: 18, icon: nil, displayName: $0.1, visible: true)
    }
    func assetInfo(for identifier: String) -> AssetInfo? { assets.first { $0.identifier == identifier } }
    func getAssetList() -> [AssetInfo]? { assets }
    func updateAssetList(_ list: [AssetInfo]) {}
    func saveAssetList(_ list: [AssetInfo]) {}
    func sortedAssets(_ list: [WalletAsset], onlyVisible: Bool) -> [WalletAsset] { list }
    func visibleCount() -> UInt { UInt(assets.count) }
    func setup(for accountSettings: SelectedWalletSettings) {}
}
private final class PoolLoadingPools: PoolsServiceInputProtocol {
    var rows = [PoolInfo](), saved = [[PoolInfo]]()
    func loadAccountPools() {}
    func getAccountPools() -> [PoolInfo] { rows }
    func updatePools(_ pools: [PoolInfo]) { saved.append(pools) }
    func getPool(by id: String) -> PoolInfo? { rows.first { $0.poolId == id } }
    func getPool(by base: String, targetAssetId: String) async -> PoolInfo? { rows.first { $0.baseAssetId == base && $0.targetAssetId == targetAssetId } }
    func loadPool(by base: String, targetAssetId: String) async -> PoolInfo? { await getPool(by: base, targetAssetId: targetAssetId) }
    func loadPairState(baseAssetId: String, targetAssetId: String) async throws -> PoolNetworkState { PoolNetworkState(isPresented: false, isEnabled: false) }
    func loadPools(currentAsset: AssetInfo) -> [PoolInfo] { rows }
    func loadTargetPools(for id: String) -> [PoolInfo] { rows }
    func appendDelegate(delegate: PoolsServiceOutput) {}
}
private final class PoolLoadingRoute: PoolListWireframeProtocol {
    var pools = [PoolInfo](); weak var assets: AssetManagerProtocol?, provider: BalanceProviderFactory?, host: UIViewController?
    var dismiss: (() -> Void)?
    func showPoolDetails(on viewController: UIViewController?, poolInfo: PoolInfo, assetManager: AssetManagerProtocol, fiatService: FiatServiceProtocol, poolsService: PoolsServiceInputProtocol, providerFactory: BalanceProviderFactory, operationFactory: WalletNetworkOperationFactoryProtocol, assetsProvider: AssetProviderProtocol, marketCapService: MarketCapServiceProtocol, farmingService: DemeterFarmingServiceProtocol, feeProvider: FeeProviderProtocol, dismissHandler: (() -> Void)?) {
        pools.append(poolInfo); assets = assetManager; provider = providerFactory; host = viewController; dismiss = dismissHandler
    }
}

@MainActor
final class AssetFactoryFiatBoundaryTests: XCTestCase {
    private var previousLanguage = "en"
    private let assets = ProductAssets()
    private var factory: AssetViewModelFactory {
        AssetViewModelFactory(walletAssets: assets.assets, assetManager: assets, fiatService: nil)
    }
    override func setUp() {
        super.setUp()
        previousLanguage = LocalizationManager.shared.selectedLocalization
        LocalizationManager.shared.selectedLocalization = "en"
    }
    override func tearDown() {
        LocalizationManager.shared.selectedLocalization = previousLanguage
        super.tearDown()
    }
    private func balance(_ amount: String, id: String? = nil) -> BalanceData {
        BalanceData(identifier: id ?? assets.assets[0].identifier,
                    balance: AmountDecimal(value: Decimal(string: amount)!))
    }
    private func price(_ raw: String?, id: String? = nil) throws -> [PIExactFiatData] {
        [PIExactFiatData(id: id ?? assets.assets[0].identifier, priceUsd: try raw.map(PIQuantity.init))]
    }

    func testBalanceRowMultipliesTheExactPriceAndPreservesModeAndFavorite() throws {
        let row = try XCTUnwrap(factory.createAssetViewModel(with: balance("1.25"),
            fiatData: price("2"), mode: .edit, priceDelta: Decimal(string: "1.25")))
        XCTAssertEqual(row.identifier, assets.assets[0].identifier)
        XCTAssertEqual(row.title, "XOR")
        XCTAssertEqual(row.subtitle, "XOR", "the symbol under the name")
        XCTAssertEqual(row.amountText, "1.25 XOR", "the amount is the row's number")
        XCTAssertEqual(row.fiatText, "$2.5")
        XCTAssertEqual(row.mode, .edit)
        XCTAssertTrue(row.isFavorite)
        XCTAssertEqual(row.deltaPriceText?.attributedString.string, "+1.25%")
    }

    func testMissingPriceRemainsBlankWhileAConfirmedZeroPriceIsDisplayed() throws {
        for prices in [try price(nil), try price("7", id: assets.assets[1].identifier), []] {
            let row = try XCTUnwrap(factory.createAssetViewModel(with: balance("10"), fiatData: prices, mode: .view))
            XCTAssertEqual(row.fiatText, "")
            XCTAssertNil(row.deltaPriceText)
        }
        let zero = try XCTUnwrap(factory.createAssetViewModel(with: balance("10"), fiatData: price("0"), mode: .view))
        XCTAssertEqual(zero.fiatText, "$0")
    }

    func testBalanceRowCannotInventAnUnknownCatalogAsset() throws {
        XCTAssertNil(factory.createAssetViewModel(with: balance("1", id: "absent"), fiatData: [], mode: .selection))
        let absent = AssetInfo(id: "catalog-only", symbol: "X", chainId: "", precision: 18,
            icon: nil, displayName: "Missing metadata", visible: true)
        let catalogOnly = AssetViewModelFactory(walletAssets: [absent], assetManager: assets, fiatService: nil)
        XCTAssertNil(catalogOnly.createAssetViewModel(with: balance("1", id: absent.identifier), fiatData: [], mode: .view))
    }

    /// A positive balance below the list's smallest step (0.001) reads "<0.001 XOR", never "0 XOR".
    func testABalanceBelowTheSmallestStepIsNotWrittenAsZero() throws {
        func amount(_ raw: String) throws -> String {
            try XCTUnwrap(factory.createAssetViewModel(with: balance(raw), fiatData: [], mode: .view)).amountText
        }
        XCTAssertEqual(try amount("0"), "0 XOR", "Zero stays zero")
        XCTAssertEqual(try amount("0.0009999"), AmountThreshold.written(step: "0.001") + " XOR")
        XCTAssertEqual(try amount("0.000000000000000001"), AmountThreshold.written(step: "0.001") + " XOR")
        XCTAssertEqual(try amount("0.001"), "0.001 XOR", "Exactly the step is written as it is")
        XCTAssertEqual(NumberFormatter.holdingAmounts.smallestAmountStep, Decimal(string: "0.001"))
        XCTAssertEqual(NumberFormatter.cryptoAssets.holdingAmountString(Decimal(string: "0.000000001")!),
                       AmountThreshold.written(step: "0.00000001"))
        XCTAssertEqual(NumberFormatter.cryptoAssets.holdingAmountString(0), "0")
    }

    /// The dollar line follows the amount: a value below one cent reads "<$0.01", never "$0" under an amount
    /// that is held. Nothing held is still "$0".
    func testAValueBelowOneCentIsNotWrittenAsZeroDollars() throws {
        func value(_ raw: String) throws -> String {
            try XCTUnwrap(factory.createAssetViewModel(with: balance(raw), fiatData: price("1.1"), mode: .view)).fiatText
        }
        XCTAssertEqual(try value("0.0004"), "<$0.01")
        XCTAssertEqual(try value("0"), "$0")
        XCTAssertEqual(try value("2"), "$2.2")

        let poolAssets = PoolLoadingAssets()
        let pools = PoolViewModelFactory(walletAssets: poolAssets.assets, assetManager: poolAssets, fiatService: nil)
        let prices = try [WalletAssetId.xor.rawValue, WalletAssetId.val.rawValue].map {
            PIExactFiatData(id: $0, priceUsd: try PIQuantity("1.1"))
        }
        func pool(_ base: String, _ target: String) throws -> PoolViewModel {
            try XCTUnwrap(pools.createPoolViewModel(
                with: PoolInfo(baseAssetId: WalletAssetId.xor.rawValue, targetAssetId: WalletAssetId.val.rawValue,
                               poolId: "dust", accountId: "", baseAssetPooledByAccount: Decimal(string: base),
                               targetAssetPooledByAccount: Decimal(string: target)),
                fiatData: prices, mode: .view))
        }
        let dust = try pool("0.0004", "0.0002")
        XCTAssertEqual(dust.subtitle, AmountThreshold.written(step: "0.001") + " XOR - "
            + AmountThreshold.written(step: "0.001") + " VAL")
        XCTAssertEqual(dust.fiatText, "<$0.01")
        XCTAssertEqual(try pool("0", "0").fiatText, "$0")
        XCTAssertEqual(try pool("1", "1").fiatText, "$2.2")
    }

    func testPercentFollowsTheCurrentLanguageWithoutChangingAnEarlierSnapshot() throws {
        let value = try XCTUnwrap(Decimal(string: "1234.5678"))
        let english = NumberFormatter.percent
        XCTAssertEqual(english.stringFromDecimal(value), "1,234.56")
        LocalizationManager.shared.selectedLocalization = "de-DE"
        let german = NumberFormatter.percent
        XCTAssertEqual(german.stringFromDecimal(value), "1.234,56")
        XCTAssertEqual(english.stringFromDecimal(value), "1,234.56")
        LocalizationManager.shared.selectedLocalization = "en"
        XCTAssertEqual(NumberFormatter.percent.stringFromDecimal(value), "1,234.56")
        XCTAssertEqual(german.stringFromDecimal(value), "1.234,56")
    }

    func testDisplayPresetsKeepDistinctSeparatorsPrecisionAndThresholds() throws {
        let value = try XCTUnwrap(Decimal(string: "1234.567898769"))
        let dust = try XCTUnwrap(Decimal(string: "0.000000001"))
        LocalizationManager.shared.selectedLocalization = "de-DE"
        XCTAssertEqual(NumberFormatter.holdingAmounts.holdingAmountString(value), "1.234,567")
        XCTAssertEqual(NumberFormatter.cryptoAmounts.holdingAmountString(value), "1,234.567")
        XCTAssertEqual(NumberFormatter.polkaswapBalance.holdingAmountString(dust), AmountThreshold.written(step: "0,001"))
        XCTAssertEqual(NumberFormatter.cryptoAmounts.holdingAmountString(dust), AmountThreshold.written(step: "0.001"))
        XCTAssertEqual(NumberFormatter.apy.stringFromDecimal(value), "1.234,5678987")
        XCTAssertEqual(NumberFormatter.cryptoAssets.stringFromDecimal(value), "1.234,56789876")
        XCTAssertEqual(NumberFormatter.cryptoAssets.holdingAmountString(dust), AmountThreshold.written(step: "0,00000001"))
        XCTAssertEqual(NumberFormatter.fiat.stringFromDecimal(-value), "-1.234,57")
        let history = NumberFormatter.historyAmount.stringFromDecimal(value)
        LocalizationManager.shared.selectedLocalization = "en"
        XCTAssertEqual(NumberFormatter.historyAmount.stringFromDecimal(value), history)
        XCTAssertEqual(NumberFormatter.holdingAmounts.holdingAmountString(dust), AmountThreshold.written(step: "0.001"))
    }

    func testConcurrentDisplayReadsKeepThePrecisionAndLocaleOfTheirSnapshot() throws {
        let value = try XCTUnwrap(Decimal(string: "9007199254740993.123456789"))
        let english = NumberFormatter.holdingAmounts
        LocalizationManager.shared.selectedLocalization = "de-DE"
        let german = NumberFormatter.holdingAmounts
        DispatchQueue.concurrentPerform(iterations: 64) { index in
            if index.isMultiple(of: 2) {
                XCTAssertEqual(english.holdingAmountString(value), "9,007,199,254,740,993.123")
            } else {
                XCTAssertEqual(german.holdingAmountString(value), "9.007.199.254.740.993,123")
            }
        }
    }

    func testFiatRowsFollowLanguageChangesAndKeepLargeBalanceDigitsWhenRoundingDown() throws {
        let large = try XCTUnwrap(Decimal(string: "9007199254740993.129999"))
        XCTAssertEqual(large.priceText(), "$9,007,199,254,740,993.12")
        XCTAssertEqual(Decimal.nan.priceText(), "")
        for language in ["de-DE", "fa", "ar", "ja", "en"] {
            LocalizationManager.shared.selectedLocalization = language
            let reference = NumberFormatter.fiat
            for raw in ["0.01", "0.01999", "2.50", "12345.6789", "-1.236"] {
                let value = try XCTUnwrap(Decimal(string: raw))
                let text = try XCTUnwrap(reference.string(from: value as NSNumber))
                XCTAssertEqual(value.priceText(), "$" + text, language + " " + raw)
            }
        }
    }

    /// Below one cent by value, in every language's digits: Persian writes zero as "۰", still a value below a cent.
    func testAValueBelowOneCentReadsSoInPersianDigitsToo() {
        LocalizationManager.shared.selectedLocalization = "fa"
        XCTAssertEqual(Decimal(string: "0.00044")!.priceText(), "<$0.01")
        XCTAssertEqual(Decimal(0).priceText(), "$0")
        XCTAssertNotEqual(Decimal(string: "2.5")!.priceText(), "<$0.01")
    }

    /// The balance beside an amount field (swap, send, request, pools) follows the same rule, with its value.
    func testABalanceBesideAnAmountFieldIsNeverZeroWhileSomethingIsHeld() {
        let tiny = Decimal(string: "0.0004")!
        XCTAssertEqual(WalletUX.heldBalanceText(0, price: 2), "0 ($0)", "Zero stays zero")
        XCTAssertEqual(WalletUX.heldBalanceText(0, price: nil), "0")
        XCTAssertEqual(WalletUX.heldBalanceText(tiny, price: Decimal(string: "1.1")),
                       AmountThreshold.written(step: "0.001") + " (<$0.01)")
        XCTAssertEqual(WalletUX.heldBalanceText(tiny, price: nil), AmountThreshold.written(step: "0.001"))
        XCTAssertEqual(WalletUX.heldBalanceText(Decimal(string: "0.468")!, price: Decimal(string: "1.1")), "0.468 ($0.51)")
        XCTAssertEqual(WalletUX.heldBalanceText(Decimal(string: "12.3456")!, price: nil), "12.345", "cut, not rounded up")
    }

    /// German writes the amount and the threshold with its own separators, the same way on one row.
    func testAHoldingAmountUsesTheLanguagesSeparators() throws {
        LocalizationManager.shared.selectedLocalization = "de-DE"
        func amount(_ raw: String) throws -> String {
            try XCTUnwrap(factory.createAssetViewModel(with: balance(raw), fiatData: [], mode: .view)).amountText
        }
        XCTAssertEqual(try amount("1234.5"), "1.234,5 XOR")
        XCTAssertEqual(try amount("0.0005"), AmountThreshold.written(step: "0,001") + " XOR")
    }

    /// Arabic puts the symbol first; the threshold stays one left-to-right isolate after it.
    func testARightToLeftThresholdKeepsItsOrder() throws {
        LocalizationManager.shared.selectedLocalization = "ar"
        let row = try XCTUnwrap(factory.createAssetViewModel(with: balance("0.0005"), fiatData: [], mode: .view))
        let step = try XCTUnwrap(NumberFormatter.holdingAmounts.stringFromDecimal(Decimal(string: "0.001")!))
        XCTAssertEqual(row.amountText, "XOR " + AmountThreshold.written(step: step))
    }

    /// As drawn: in an Arabic row the sign stands directly in front of its number, the open side of
    /// "<" towards the number, whichever way the line itself runs. Without the isolate a right-to-left
    /// line would turn the sign round.
    func testARightToLeftThresholdIsDrawnWithItsSignInFrontOfItsNumber() throws {
        let font: UIFont = FontType.amountM.font
        /// The characters of `text` from left to right as Core Text draws them, and the glyph drawn for "<".
        func drawn(_ text: String, _ direction: NSWritingDirection) -> (visual: String, sign: CGGlyph?) {
            let paragraph = NSMutableParagraphStyle()
            paragraph.baseWritingDirection = direction
            let attributed = NSAttributedString(string: text, attributes: [.font: font, .paragraphStyle: paragraph])
            let line = CTLineCreateWithAttributedString(attributed)
            let characters = Array(text.utf16)
            var placed: [(x: CGFloat, character: UInt16, glyph: CGGlyph)] = []
            for run in (CTLineGetGlyphRuns(line) as? [CTRun]) ?? [] {
                let count = CTRunGetGlyphCount(run)
                var glyphs = [CGGlyph](repeating: 0, count: count)
                var positions = [CGPoint](repeating: .zero, count: count)
                var indices = [CFIndex](repeating: 0, count: count)
                CTRunGetGlyphs(run, CFRange(location: 0, length: 0), &glyphs)
                CTRunGetPositions(run, CFRange(location: 0, length: 0), &positions)
                CTRunGetStringIndices(run, CFRange(location: 0, length: 0), &indices)
                for index in 0..<count where indices[index] < characters.count {
                    placed.append((positions[index].x, characters[indices[index]], glyphs[index]))
                }
            }
            placed.sort { $0.x < $1.x }
            let visible = placed.filter { !(0x2066...0x2069).contains($0.character) }
            return (String(utf16CodeUnits: visible.map(\.character), count: visible.count),
                    visible.first { $0.character == 0x3C }?.glyph)
        }
        let plain = try XCTUnwrap(drawn("<0.001", .leftToRight).sign, "the sign as an ordinary left-to-right line draws it")
        LocalizationManager.shared.selectedLocalization = "ar"
        let row = try XCTUnwrap(factory.createAssetViewModel(with: balance("0.0005"), fiatData: [], mode: .view))
        let step = try XCTUnwrap(NumberFormatter.holdingAmounts.stringFromDecimal(Decimal(string: "0.001")!))
        for direction in [NSWritingDirection.natural, .rightToLeft, .leftToRight] {
            let line = drawn(row.amountText, direction)
            XCTAssertTrue(line.visual.contains("<" + step), "\(line.visual), direction \(direction.rawValue)")
            XCTAssertEqual(line.sign, plain, "the sign is not turned round, direction \(direction.rawValue)")
            XCTAssertTrue(line.visual.contains("XOR"), line.visual)
        }
        // Two pooled amounts in a right-to-left row, each with its own isolate.
        let pooled = "VAL \(AmountThreshold.written(step: step)) - XOR \(AmountThreshold.written(step: step))"
        for direction in [NSWritingDirection.natural, .rightToLeft] {
            let line = drawn(pooled, direction)
            XCTAssertEqual(line.visual.components(separatedBy: "<" + step).count, 3, "\(line.visual), direction \(direction.rawValue)")
            XCTAssertEqual(line.sign, plain)
        }
        // What the isolate prevents: after an Arabic word the bare sign belongs to the right-to-left
        // run, so it is turned round or leaves the front of its number.
        let bare = drawn("رصيد <" + step, .rightToLeft)
        XCTAssertFalse(bare.visual.contains("<" + step) && bare.sign == plain, bare.visual)
        let isolated = drawn("رصيد " + AmountThreshold.written(step: step), .rightToLeft)
        XCTAssertTrue(isolated.visual.contains("<" + step), isolated.visual)
        XCTAssertEqual(isolated.sign, plain)
    }

    /// VoiceOver hears "less than" on an asset row and a pool row, never the sign.
    func testRowsSpeakTheThresholdInWords() throws {
        let asset = assets.assets[0]
        let tiny = AmountThreshold.written(step: "0.001") + " XOR"
        let item = AssetListItem(assetInfo: asset,
            assetViewModel: AssetViewModel(identifier: asset.identifier, title: asset.name, subtitle: asset.symbol,
                                           amountText: tiny, fiatText: ""), balance: 0)
        let cell = AssetListCell(style: .default, reuseIdentifier: nil)
        cell.set(item: item, context: nil)
        let view = try XCTUnwrap(cell.contentView.subviews.compactMap { $0 as? AssetView }.first)
        XCTAssertEqual(view.amountUpLabel.accessibilityLabel, "less than 0.001 XOR")
        let pool = PoolListCell(style: .default, reuseIdentifier: nil)
        pool.set(item: PoolListItem(poolInfo: PoolInfo(baseAssetId: "a", targetAssetId: "b", poolId: "p", accountId: ""),
            poolViewModel: PoolViewModel(identifier: "p", title: "XOR-VAL", subtitle: tiny + " - 2 VAL", fiatText: "")), context: nil)
        let poolView = try XCTUnwrap(pool.contentView.subviews.compactMap { $0 as? PoolView }.first)
        XCTAssertEqual(poolView.amountUpLabel.accessibilityLabel, "less than 0.001 XOR - 2 VAL")
        // A pool of two tiny amounts: both are said in words, neither as the sign.
        let both = AmountThreshold.written(step: "0.001") + " XOR - " + AmountThreshold.written(step: "0.01") + " VAL"
        XCTAssertEqual(AmountThreshold.spoken(both), "less than 0.001 XOR - less than 0.01 VAL")
        XCTAssertEqual(AmountThreshold.spoken("2 XOR"), "2 XOR")
        XCTAssertEqual(AmountThreshold.spoken("VAL " + AmountThreshold.written(step: "0,001")), "VAL less than 0,001")
    }

    func testBalanceDisplayRoundsDownWithoutChangingItsFiatValue() throws {
        let row = try XCTUnwrap(factory.createAssetViewModel(with: balance("1.2349"),
            fiatData: price("100"), mode: .view))
        XCTAssertEqual(row.amountText, "1.234 XOR")
        XCTAssertEqual(row.fiatText, "$123.49")
    }

    func testSmallAssetPriceRetainsSubCentPrecision() throws {
        let row = try XCTUnwrap(factory.createAssetViewModel(with: assets.assets[0],
            fiatData: price("0.00123456789"), mode: .selection, priceDelta: -2))
        XCTAssertEqual(row.subtitle, "XOR")
        XCTAssertEqual(row.fiatText, "$0.00123456")
        XCTAssertEqual(row.deltaPriceText?.attributedString.string, "-2%")
        XCTAssertEqual(row.mode, .selection)
    }

    func testAssetPriceAboveOneCentUsesFiatRounding() throws {
        let row = try XCTUnwrap(factory.createAssetViewModel(with: assets.assets[0],
            fiatData: price("3.14159"), mode: .view))
        XCTAssertEqual(row.fiatText, "$3.14")
        XCTAssertEqual(row.identifier, assets.assets[0].identifier)
        XCTAssertTrue(row.isFavorite)
    }

    func testCatalogRowsPreserveNonfavoriteStateAndUnknownPrice() throws {
        let row = try XCTUnwrap(factory.createAssetViewModel(with: assets.assets[2], fiatData: [], mode: .view))
        XCTAssertEqual(row.title, "Zero asset")
        XCTAssertEqual(row.subtitle, "ZERO")
        XCTAssertEqual(row.fiatText, "")
        XCTAssertFalse(row.isFavorite)
        XCTAssertNil(row.deltaPriceText)
    }

    func testRightToLeftBalanceStartsWithTheAssetSymbol() throws {
        LocalizationManager.shared.selectedLocalization = "ar"
        XCTAssertTrue(LocalizationManager.shared.isRightToLeft)
        let row = try XCTUnwrap(factory.createAssetViewModel(with: balance("2"), fiatData: [], mode: .view))
        XCTAssertTrue(row.amountText.hasPrefix("XOR "))
        XCTAssertFalse(row.amountText.hasSuffix(" XOR"))
        XCTAssertEqual(row.subtitle, "XOR", "the symbol under the name")
    }
}

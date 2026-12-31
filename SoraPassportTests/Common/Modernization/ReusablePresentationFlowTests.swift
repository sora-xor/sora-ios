// SPDX-License-Identifier: Apache-2.0
import SoraFoundation
import SoraUIKit
import UIKit
import XCTest

@testable import SoraPassport

@MainActor
@available(iOS 17.0, *)
final class ReusablePresentationFlowTests: XCTestCase {
  private func all<T: UIView>(_ type: T.Type, in view: UIView) -> [T] {
    ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { all(type, in: $0) }
  }
  private func pool(_ id: String) -> PoolViewModel {
    .init(identifier: id, title: "Pool \(id)", subtitle: "Shares \(id)", fiatText: "$\(id)")
  }
  private func pooled(_ ids: [String], _ action: ((String) -> Void)? = nil) -> PooledItem {
    let item = PooledItem(assetSymbol: "XOR", poolViewModels: ids.map(pool))
    item.openPoolDetailsHandler = action
    return item
  }
  func testPooledCellDisplaysEveryPoolWithAssociatedAmounts() {
    let cell = PooledCell(style: .default, reuseIdentifier: nil)
    cell.set(item: pooled(["1", "2"]), context: nil)
    let rows = all(PoolView.self, in: cell)
    XCTAssertEqual(rows.count, 2)
    XCTAssertEqual(rows.map { $0.titleLabel.sora.text }, ["Pool 1", "Pool 2"])
    XCTAssertEqual(rows.map { $0.amountUpLabel.sora.text }, ["Shares 1", "Shares 2"], "The pooled amounts are the row's number")
    XCTAssertEqual(rows.map { $0.amountDownLabel.attributedText?.string }, ["$1", "$2"], "Their dollar value is under them")
    XCTAssertTrue(rows.allSatisfy { $0.subtitleLabel.isHidden })
  }
  /// The asset page's pools card on a 320-point phone: two long amounts stand under their pair, whole,
  /// and the card the table measured before laying it out is tall enough for them.
  func testPooledCardFitsLongAmountsOnANarrowPhone() throws {
    let long = PoolViewModel(identifier: "long", title: "XOR-PSWAP", subtitle: "123,456.123456 XOR - 9,876,543.21 PSWAP",
                             fiatText: "$1,234,567.89")
    let short = PoolViewModel(identifier: "short", title: "XOR-VAL", subtitle: "1 XOR - 2 VAL", fiatText: "$3")
    for width in [CGFloat(320), 375] {
      let cell = PooledCell(style: .default, reuseIdentifier: nil)
      cell.set(item: PooledItem(assetSymbol: "XOR", poolViewModels: [long, short]), context: nil)
      let height = cell.systemLayoutSizeFitting(
        CGSize(width: width, height: 0), withHorizontalFittingPriority: .required,
        verticalFittingPriority: .fittingSizeLevel).height
      cell.frame = CGRect(x: 0, y: 0, width: width, height: ceil(height))
      cell.layoutIfNeeded()
      let rows = all(PoolView.self, in: cell)
      XCTAssertEqual(rows.map(\.amountFit.placement), [.under, .beside], "\(Int(width)) pt")
      XCTAssertEqual(rows.map(\.amountUpLabel.text), ["123,456.123456 XOR\n9,876,543.21 PSWAP", "1 XOR\n2 VAL"])
      for row in rows {
        let context = "\(row.titleLabel.text ?? "") at \(Int(width)) pt"
        assertLabelDrawsItsLinesAtItsOwnSize(row.amountUpLabel, context)
        assertLabelDrawsItsLinesAtItsOwnSize(row.titleLabel, context)
        assertLabelDrawsItsLinesAtItsOwnSize(row.amountDownLabel, context)
        for label in [row.titleLabel, row.amountUpLabel, row.amountDownLabel] {
          let frame = label.convert(label.bounds, to: row)
          XCTAssertTrue(row.bounds.insetBy(dx: -0.5, dy: -0.5).contains(frame), "\(frame) in \(row.bounds), \(context)")
        }
      }
      let frames = rows.map { $0.convert($0.bounds, to: cell) }
      XCTAssertLessThanOrEqual(frames[0].maxY, frames[1].minY + 0.5, "the rows do not overlap")
      XCTAssertLessThanOrEqual(frames[1].maxY, cell.bounds.maxY - 23.5, "the card keeps its bottom inset")
    }
  }
  func testPooledReuseReplacesRowsWithoutAccumulatingOldControls() {
    let cell = PooledCell(style: .default, reuseIdentifier: nil)
    cell.set(item: pooled(["1", "2"]), context: nil)
    cell.set(item: pooled(["3"]), context: nil)
    XCTAssertEqual(all(PoolView.self, in: cell).map { $0.titleLabel.sora.text }, ["Pool 3"])
  }
  func testPooledReuseWithNoPositionsClearsAllOldRows() {
    let cell = PooledCell(style: .default, reuseIdentifier: nil)
    cell.set(item: pooled(["1"]), context: nil)
    cell.set(item: pooled([]), context: nil)
    XCTAssertTrue(all(PoolView.self, in: cell).isEmpty)
  }
  func testPooledTapDeliversOnlySelectedPoolIdentifier() throws {
    var ids = [String]()
    let cell = PooledCell(style: .default, reuseIdentifier: nil)
    cell.set(item: pooled(["1", "2"]) { ids.append($0) }, context: nil)
    try XCTUnwrap(all(PoolView.self, in: cell).last).sendActions(for: .touchUpInside)
    XCTAssertEqual(ids, ["2"])
  }
  func testPooledReuseUpdatesTheActionOwner() throws {
    var old = [String]()
    var fresh = [String]()
    let cell = PooledCell(style: .default, reuseIdentifier: nil)
    cell.set(item: pooled(["1"]) { old.append($0) }, context: nil)
    cell.set(item: pooled(["2"]) { fresh.append($0) }, context: nil)
    try XCTUnwrap(all(PoolView.self, in: cell).first).sendActions(for: .touchUpInside)
    XCTAssertTrue(old.isEmpty)
    XCTAssertEqual(fresh, ["2"])
  }
  func testPoolRowsAreImmediatelyReadableWithoutLoadingPlaceholders() throws {
    let cell = PooledCell(style: .default, reuseIdentifier: nil)
    cell.set(item: pooled(["1"]), context: nil)
    let row = try XCTUnwrap(all(PoolView.self, in: cell).first)
    XCTAssertEqual(row.titleLabel.sora.loadingPlaceholder.type, .none)
    XCTAssertEqual(row.amountUpLabel.sora.loadingPlaceholder.type, .none)
  }
  func testNodeButtonReuseChangesTitleAndEnabledState() throws {
    let cell = ButtonCell(style: .default, reuseIdentifier: nil)
    let recorder = CellButtonRecorder()
    cell.bind(viewModel: ButtonViewModel(title: "Save", delegate: recorder))
    let button = try XCTUnwrap(all(SoramitsuButton.self, in: cell).first)
    XCTAssertEqual(button.sora.title, "Save")
    XCTAssertTrue(button.sora.isEnabled)
    cell.bind(viewModel: ButtonViewModel(title: "Retry", isEnabled: false, delegate: recorder))
    XCTAssertEqual(button.sora.title, "Retry")
    XCTAssertFalse(button.sora.isEnabled)
  }
  func testNodeButtonUsesOnlyTheCurrentDelegate() throws {
    let cell = ButtonCell(style: .default, reuseIdentifier: nil)
    let first = CellButtonRecorder()
    let second = CellButtonRecorder()
    cell.bind(viewModel: ButtonViewModel(title: "First", delegate: first))
    cell.bind(viewModel: ButtonViewModel(title: "Second", delegate: second))
    try XCTUnwrap(all(SoramitsuButton.self, in: cell).first).sendActions(for: .touchUpInside)
    XCTAssertEqual(first.count, 0)
    XCTAssertEqual(second.count, 1)
  }
  func testNodeButtonHonorsViewModelColorsOnReuse() throws {
    let cell = ButtonCell(style: .default, reuseIdentifier: nil)
    let recorder = CellButtonRecorder()
    let color = SoramitsuColor.custom(uiColor: .red)
    cell.bind(
      viewModel: ButtonViewModel(
        title: "Delete", titleColor: color, backgroundColor: .custom(uiColor: .green),
        delegate: recorder))
    let button = try XCTUnwrap(all(SoramitsuButton.self, in: cell).first)
    XCTAssertEqual(button.backgroundColor, .green)
    XCTAssertEqual(
      all(UILabel.self, in: button).first?.attributedText?.attribute(
        .foregroundColor, at: 0, effectiveRange: nil) as? UIColor, .red)
  }
  func testNodeHeaderReuseShowsOnlyTheCurrentSectionTitle() {
    let cell = NodesHeaderCell(style: .default, reuseIdentifier: nil)
    cell.bind(viewModel: NodesHeaderViewModel(title: "Recommended"))
    cell.bind(viewModel: NodesHeaderViewModel(title: "Custom"))
    XCTAssertEqual(all(UILabel.self, in: cell).compactMap(\.text), ["Custom"])
  }
  private static let reviewAddress = "cnVkoGs3rEMqLqY27c2nfVXJRGdzNJk2ns78DcqtppaSRe8qm"
  private func review(_ symbol: String, _ amount: String, fiat: String = "$3", to: String = reviewAddress,
    name: String? = nil, image: WalletImageViewModelProtocol? = nil) -> SendReviewItem
  { .init(imageViewModel: image, symbol: symbol, amount: amount, fiat: fiat, recipient: to, recipientName: name) }
  private func reviewCell() -> SendReviewCell { SendReviewCell(style: .default, reuseIdentifier: nil) }
  func testReviewShowsTheAmountItsValueAndTheWholeAddress() {
    let cell = reviewCell()
    cell.set(item: review("XOR", "1.25"), context: nil)
    XCTAssertEqual(cell.reviewView.amountLabel.text, "1.25 XOR")
    XCTAssertEqual(cell.reviewView.fiatLabel.text, "$3")
    let shown = cell.reviewView.addressLabel.attributedText?.string ?? ""
    XCTAssertEqual(shown.replacingOccurrences(of: " ", with: ""), Self.reviewAddress)
    XCTAssertEqual(cell.reviewView.addressLabel.accessibilityLabel, Self.reviewAddress)
    XCTAssertTrue(cell.reviewView.nameLabel.isHidden)
  }
  func testReviewMarksBothEndsOfTheAddress() throws {
    let cell = reviewCell()
    cell.set(item: review("XOR", "1"), context: nil)
    let text = try XCTUnwrap(cell.reviewView.addressLabel.attributedText)
    func color(_ index: Int) -> UIColor? { text.attribute(.foregroundColor, at: index, effectiveRange: nil) as? UIColor }
    XCTAssertEqual(color(0), color(text.length - 1))
    XCTAssertNotEqual(color(0), color(6))
  }
  func testReviewNamesTheUsersOwnAccount() {
    let cell = reviewCell()
    cell.set(item: review("XOR", "1", name: "Savings"), context: nil)
    XCTAssertEqual(cell.reviewView.nameLabel.text, "Savings")
    XCTAssertFalse(cell.reviewView.nameLabel.isHidden)
  }
  func testAddressAsNameDoesNotRepeatTheRecipient() {
    let cell = reviewCell()
    cell.set(item: review("XOR", "1", name: " " + Self.reviewAddress + " "), context: nil)
    XCTAssertTrue(cell.reviewView.nameLabel.isHidden)
    XCTAssertEqual(cell.reviewView.addressLabel.accessibilityLabel, Self.reviewAddress)
  }
  func testPreciseReviewMovesSymbolAndWrapsWithoutDroppingAnyDigits() throws {
    let cell = reviewCell()
    let amount = "123,456,789,123,456,789.123456789123456789"
    cell.set(item: review("XSTUSD", amount), context: nil)
    cell.willMeasure(forWidth: 320)
    let view = cell.reviewView
    XCTAssertEqual(view.amountLabel.text, amount)
    XCTAssertEqual(view.amountLabel.accessibilityLabel, amount + " XSTUSD")
    XCTAssertEqual(view.amountLabel.numberOfLines, 0)
    XCTAssertFalse(view.amountLabel.adjustsFontSizeToFitWidth)
    let token = try XCTUnwrap(all(UILabel.self, in: view).first { $0.text == "XSTUSD" })
    XCTAssertFalse(token.isHidden)
    XCTAssertFalse(token.isAccessibilityElement)
    cell.set(item: review("VAL", "12"), context: nil)
    cell.willMeasure(forWidth: 320)
    XCTAssertTrue(token.isHidden)
    XCTAssertEqual(view.amountLabel.text, "12 VAL")
    XCTAssertEqual(view.amountLabel.numberOfLines, 1)
  }
  func testNarrowSendButtonKeepsTheFullSpokenAmountAndNeverTruncatesTheValue() async {
    let taps = ReviewTaps()
    taps.amount = "123,456,789,123,456,789.123456789123456789"
    let screen = ConfirmViewController(viewModel: taps)
    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 568))
    window.rootViewController = screen
    window.isHidden = false
    defer { window.isHidden = true }
    try? await Task.sleep(nanoseconds: 50_000_000)
    window.layoutIfNeeded()
    XCTAssertEqual(screen.confirmButton.sora.attributedText?.attributedString.string, WalletUX.format("Send %@", "XOR"))
    XCTAssertEqual(screen.confirmButton.accessibilityLabel, WalletUX.format("Send %@", taps.amount + " XOR"))
    screen.confirmButton.sendActions(for: .touchUpInside)
    XCTAssertEqual(taps.count, 1)
    taps.amount = "1"
    taps.publish()
    try? await Task.sleep(nanoseconds: 50_000_000)
    window.layoutIfNeeded()
    XCTAssertEqual(screen.confirmButton.sora.attributedText?.attributedString.string, WalletUX.format("Send %@", "1 XOR"))
  }
  func testReviewReuseClearsThePriorTransfer() {
    let cell = reviewCell()
    cell.set(item: review("XOR", "1.25", name: "Savings"), context: nil)
    cell.set(item: review("VAL", "0", fiat: "", to: "invalid"), context: nil)
    XCTAssertEqual(cell.reviewView.amountLabel.text, "0 VAL")
    XCTAssertTrue(cell.reviewView.fiatLabel.isHidden)
    XCTAssertTrue(cell.reviewView.nameLabel.isHidden)
    XCTAssertEqual(cell.reviewView.addressLabel.attributedText?.string, "inva lid")
    XCTAssertNil(cell.reviewView.avatarView.image)
  }
  func testReviewKeepsEveryDigitOfALongAmount() {
    let cell = reviewCell()
    cell.set(item: review("PSWAP", "123456789.123456789123456789"), context: nil)
    XCTAssertEqual(cell.reviewView.amountLabel.text, "123456789.123456789123456789 PSWAP")
    XCTAssertTrue(cell.reviewView.amountLabel.adjustsFontSizeToFitWidth)
  }
  func testReviewsButtonStaysOutOfTheTableAndInReach() async throws {
    let taps = ReviewTaps()
    let screen = ConfirmViewController(viewModel: taps)
    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 375, height: 560))
    window.rootViewController = screen
    window.isHidden = false
    defer { window.isHidden = true }
    try? await Task.sleep(nanoseconds: 40_000_000)
    window.layoutIfNeeded()
    XCTAssertFalse(screen.confirmButton.isHidden)
    XCTAssertEqual(all(SoramitsuTableView.self, in: screen.view).first?.numberOfRows(inSection: 0), 1)
    XCTAssertLessThanOrEqual(screen.confirmButton.convert(screen.confirmButton.bounds, to: window).maxY, 560)
    screen.confirmButton.sendActions(for: .touchUpInside)
    XCTAssertEqual(taps.count, 1)
    taps.enabled = false
    taps.publish()
    try? await Task.sleep(nanoseconds: 40_000_000)
    XCTAssertFalse(screen.confirmButton.isEnabled)
  }
  func testNarrowReviewGrowsToFitTheCompleteAddress() {
    let cell = reviewCell()
    func height(_ value: String) -> CGFloat {
      cell.set(item: review("XOR", "1", to: value), context: nil)
      return cell.reviewView.systemLayoutSizeFitting(CGSize(width: 220, height: 0),
        withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height
    }
    XCTAssertGreaterThan(height(String(repeating: "123456789A", count: 12)), height("abc") + 20)
  }
  func testAddressGroupsKeepEveryCharacter() {
    XCTAssertEqual(SendAddress.groups("abcdefghijk"), ["abcd", "efgh", "ijk"])
    XCTAssertEqual(SendAddress.groups("abcdefghij"), ["abcd", "efghij"], "A letter or two alone are no end to compare")
    XCTAssertEqual(SendAddress.groups("ab"), ["ab"])
    XCTAssertEqual(SendAddress.groups(""), [])
    let kana = "testQﾌVｱVGvfﾐﾓﾕ"
    XCTAssertEqual(SendAddress.groups(kana).joined(), kana)
    XCTAssertEqual(SendAddress.short("short"), "short")
    XCTAssertEqual(SendAddress.short(Self.reviewAddress), "cnVkoGs3…paSRe8qm")
  }
  func testSettingsReuseRemovesArrowWhenSwitchIsShown() {
    let cell = AppSettingsCell(style: .default, reuseIdentifier: nil)
    cell.set(item: AppSettingsItem(title: "Arrow", rightItem: .arrow), context: nil)
    cell.set(item: AppSettingsItem(title: "Toggle", rightItem: .switcher(state: .on)), context: nil)
    XCTAssertFalse(cell.menuItem.horizontalStack.arrangedSubviews.contains(cell.menuItem.arrow))
    XCTAssertTrue(cell.menuItem.horizontalStack.arrangedSubviews.contains(cell.menuItem.switcher))
  }
  func testSettingsReuseRemovesSwitchWhenArrowIsShown() {
    let cell = AppSettingsCell(style: .default, reuseIdentifier: nil)
    cell.set(item: AppSettingsItem(title: "Toggle", rightItem: .switcher(state: .on)), context: nil)
    cell.set(item: AppSettingsItem(title: "Arrow", rightItem: .arrow), context: nil)
    XCTAssertFalse(cell.menuItem.horizontalStack.arrangedSubviews.contains(cell.menuItem.switcher))
    XCTAssertTrue(cell.menuItem.horizontalStack.arrangedSubviews.contains(cell.menuItem.arrow))
  }
  func testSettingsSwitchReuseRestoresEnabledState() {
    let cell = AppSettingsCell(style: .default, reuseIdentifier: nil)
    cell.set(
      item: AppSettingsItem(title: "Locked", rightItem: .switcher(state: .disabled)), context: nil)
    XCTAssertFalse(cell.menuItem.switcher.isEnabled)
    cell.set(
      item: AppSettingsItem(title: "Enabled", rightItem: .switcher(state: .off)), context: nil)
    XCTAssertTrue(cell.menuItem.switcher.isEnabled)
    XCTAssertFalse(cell.menuItem.switcher.isOn)
  }
  func testSettingsTapOnlyCallsCurrentOwner() {
    var first = 0
    var second = 0
    let cell = AppSettingsCell(style: .default, reuseIdentifier: nil)
    cell.set(
      item: AppSettingsItem(title: "A", rightItem: .arrow, onTap: { first += 1 }), context: nil)
    cell.set(
      item: AppSettingsItem(title: "B", rightItem: .arrow, onTap: { second += 1 }), context: nil)
    cell.menuItem.didTap()
    XCTAssertEqual(first, 0)
    XCTAssertEqual(second, 1)
  }
  func testSettingsRepeatedRebindDoesNotDuplicateSwitchCallbacks() {
    var values = [Bool]()
    let cell = AppSettingsCell(style: .default, reuseIdentifier: nil)
    for _ in 0..<4 {
      cell.set(
        item: AppSettingsItem(
          title: "Switch", rightItem: .switcher(state: .off), onSwitch: { values.append($0) }),
        context: nil)
    }
    cell.menuItem.switcher.isOn = true
    cell.menuItem.switcher.sendActions(for: .valueChanged)
    XCTAssertEqual(values, [true])
  }
  func testAppearanceRebindReplacesChoiceLabelsAndSelection() {
    let cell = AppAppearanceCell(style: .default, reuseIdentifier: nil)
    cell.set(
      item: AppAppearanceItem(
        title: "First", choices: ["A", "B", "C"], selectedIndex: 2, onSelect: { _ in }),
      context: nil)
    cell.set(
      item: AppAppearanceItem(
        title: "Current", choices: ["X", "Y"], selectedIndex: 0, onSelect: { _ in }), context: nil)
    XCTAssertEqual(cell.selector.numberOfSegments, 2)
    XCTAssertEqual(cell.selector.titleForSegment(at: 1), "Y")
    XCTAssertEqual(cell.selector.selectedSegmentIndex, 0)
    XCTAssertEqual(cell.selector.accessibilityLabel, "Current")
  }
  func testAppearanceSelectionUsesCurrentCallback() {
    var old = [Int]()
    var fresh = [Int]()
    let cell = AppAppearanceCell(style: .default, reuseIdentifier: nil)
    cell.set(
      item: AppAppearanceItem(
        title: "Old", choices: ["A", "B"], selectedIndex: 0, onSelect: { old.append($0) }),
      context: nil)
    cell.set(
      item: AppAppearanceItem(
        title: "New", choices: ["X", "Y"], selectedIndex: 0, onSelect: { fresh.append($0) }),
      context: nil)
    cell.selector.selectedSegmentIndex = 1
    cell.selector.sendActions(for: .valueChanged)
    XCTAssertTrue(old.isEmpty)
    XCTAssertEqual(fresh, [1])
  }
  func testAppearanceAccessibilityLayoutShowsOnlyOneControlSet() async throws {
    let host = UIViewController()
    let parent = UIViewController()
    let scene = try XCTUnwrap(
      UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let oldWindow = scene.windows.first { $0.isKeyWindow }
    let window = UIWindow(windowScene: scene)
    window.rootViewController = parent
    window.frame = scene.coordinateSpace.bounds
    window.makeKeyAndVisible()
    defer {
      window.isHidden = true
      window.rootViewController = nil
      oldWindow?.makeKeyAndVisible()
    }
    parent.addChild(host)
    parent.view.addSubview(host.view)
    host.didMove(toParent: parent)
    let cell = AppAppearanceCell(style: .default, reuseIdentifier: nil)
    cell.set(
      item: AppAppearanceItem(
        title: "Theme", choices: ["Light", "Dark"], selectedIndex: 1, onSelect: { _ in }),
      context: nil)
    host.view.addSubview(cell)
    parent.setOverrideTraitCollection(
      UITraitCollection(preferredContentSizeCategory: .accessibilityExtraExtraExtraLarge),
      forChild: host)
    window.layoutIfNeeded()
    try await Task.sleep(nanoseconds: 35_000_000)
    cell.traitCollectionDidChange(nil)
    XCTAssertTrue(cell.traitCollection.preferredContentSizeCategory.isAccessibilityCategory)
    XCTAssertNil(cell.selector.superview)
    let buttons = all(UIButton.self, in: cell).filter {
      $0.title(for: .normal) == "Light" || $0.title(for: .normal) == "Dark"
    }
    XCTAssertEqual(buttons.count, 2)
    XCTAssertEqual(
      buttons.filter { $0.accessibilityTraits.contains(.selected) }.map { $0.title(for: .normal) },
      ["Dark"])
  }
  func testAppearanceReturnsToSegmentsAfterAccessibilitySizeShrinks() async throws {
    let host = UIViewController()
    let parent = UIViewController()
    let scene = try XCTUnwrap(
      UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let oldWindow = scene.windows.first { $0.isKeyWindow }
    let window = UIWindow(windowScene: scene)
    window.rootViewController = parent
    window.frame = scene.coordinateSpace.bounds
    window.makeKeyAndVisible()
    defer {
      window.isHidden = true
      window.rootViewController = nil
      oldWindow?.makeKeyAndVisible()
    }
    parent.addChild(host)
    parent.view.addSubview(host.view)
    host.didMove(toParent: parent)
    let cell = AppAppearanceCell(style: .default, reuseIdentifier: nil)
    cell.set(
      item: AppAppearanceItem(
        title: "Theme", choices: ["Light", "Dark"], selectedIndex: 1, onSelect: { _ in }),
      context: nil)
    host.view.addSubview(cell)
    parent.setOverrideTraitCollection(
      UITraitCollection(preferredContentSizeCategory: .accessibilityExtraExtraExtraLarge),
      forChild: host)
    window.layoutIfNeeded()
    try await Task.sleep(nanoseconds: 35_000_000)
    cell.traitCollectionDidChange(nil)
    parent.setOverrideTraitCollection(
      UITraitCollection(preferredContentSizeCategory: .large), forChild: host)
    window.layoutIfNeeded()
    try await Task.sleep(nanoseconds: 35_000_000)
    cell.traitCollectionDidChange(nil)
    XCTAssertNotNil(cell.selector.superview)
    XCTAssertEqual(cell.selector.selectedSegmentIndex, 1)
  }
  private func sampleIcon() -> UIImage {
    let size = CGSize(width: 24, height: 24)
    return UIGraphicsImageRenderer(size: size).image { context in
      UIColor.red.setFill()
      context.fill(CGRect(origin: .zero, size: size))
    }
  }
  func testRepeatedRowsDecodeOnceForEachDistinctSourceAndSize() {
    var calls = 0
    let icon = sampleIcon()
    let cache = TokenIconCache { _, _ in calls += 1; return icon }
    for _ in 0..<100 {
      _ = cache.image(for: "first")
      _ = cache.image(for: "other")
      _ = cache.image(for: "first", diameter: 32)
      _ = cache.image(for: "first", diameter: 44)
    }
    XCTAssertEqual(calls, 4)
    XCTAssertTrue(cache.cachedImage(for: "first") === icon)
  }
  func testIconRenderingLimitsPreserveAspectAndSeparatePortfolioSizes() throws {
    let source = #"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 512"><rect width="1024" height="512" fill="red"/></svg>"#
    let first = try XCTUnwrap(RemoteSerializer.shared.image(with: source))
    XCTAssertEqual(first.size, CGSize(width: 256, height: 128))
    XCTAssertTrue(RemoteSerializer.shared.image(with: source) === first)
    let coin = try XCTUnwrap(PortfolioIconCache.image(for: source, size: 24))
    XCTAssertEqual(coin.size, CGSize(width: 24, height: 24))
    XCTAssertTrue(PortfolioIconCache.image(for: source, size: 24) === coin)
    XCTAssertEqual(PortfolioIconCache.image(for: source, size: 36)?.size, CGSize(width: 36, height: 36))
    for invalid: CGFloat in [.nan, .infinity, 0, -1, TokenIconDecoder.maximumSide + 1] {
      XCTAssertNil(PortfolioIconCache.image(for: source, size: invalid))
    }
  }
  func testLargeBitmapUsesABoundedThumbnail() throws {
    let size = CGSize(width: 2048, height: 1024)
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    let png = UIGraphicsImageRenderer(size: size, format: format).pngData { context in
      UIColor.blue.setFill()
      context.fill(CGRect(origin: .zero, size: size))
    }
    let source = "data:image/png;base64," + png.base64EncodedString()
    let rendered = try XCTUnwrap(RemoteSerializer.shared.image(with: source)?.cgImage)
    XCTAssertEqual(rendered.width, 768)
    XCTAssertEqual(rendered.height, 384)
  }
  func testOversizedIconIsRejectedBeforeDecodingAndFailuresAreNotCached() {
    var calls = 0
    let icon = sampleIcon()
    let cache = TokenIconCache { _, _ in calls += 1; return calls > 1 ? icon : nil }
    XCTAssertNil(cache.image(for: String(repeating: "a", count: TokenIconDecoder.maximumBytes + 1)))
    XCTAssertEqual(calls, 0)
    XCTAssertNil(cache.image(for: "icon"))
    XCTAssertTrue(cache.image(for: "icon") === icon)
    XCTAssertEqual(calls, 2)
  }
  func testCancellingQueuedIconWorkSkipsDecodingAndAllowsRetry() async {
    let queue = DispatchQueue(label: "test.token.cancel")
    let icon = sampleIcon()
    let reads = expectation(description: "decode once on retry")
    let cache = TokenIconCache { _, _ in reads.fulfill(); return icon }
    let model = WalletSvgImageViewModel(svgString: "source", cache: cache, queue: queue)
    queue.suspend()
    model.loadImage { _, _ in XCTFail("Cancelled completion") }
    model.cancel()
    let delivered = expectation(description: "retry reaches the main thread")
    model.loadImage { value, _ in
      XCTAssertTrue(Thread.isMainThread)
      XCTAssertTrue(value === icon)
      delivered.fulfill()
    }
    queue.resume()
    await fulfillment(of: [reads, delivered], timeout: 5)
    XCTAssertTrue(model.image === icon)
  }
  func testCancellingDuringDecodeDoesNotDeliverTheOldImage() async {
    let queue = DispatchQueue(label: "test.token.pending")
    let started = expectation(description: "decoding")
    let release = DispatchSemaphore(value: 0)
    let icon = sampleIcon()
    let cache = TokenIconCache { _, _ in
      started.fulfill()
      _ = release.wait(timeout: .now() + 5)
      return icon
    }
    let model = WalletSvgImageViewModel(svgString: "source", cache: cache, queue: queue)
    model.loadImage { _, _ in XCTFail("Old image delivered after cancellation") }
    await fulfillment(of: [started], timeout: 5)
    model.cancel()
    release.signal()
    await drainIconQueue(queue)
  }
  private func drainIconQueue(_ queue: DispatchQueue) async {
    let drained = expectation(description: "all earlier deliveries have run")
    queue.async { DispatchQueue.main.async { drained.fulfill() } }
    await fulfillment(of: [drained], timeout: 5)
  }
  func testReusingOneCellLeavesOtherRequestsForTheSameModelActive() async {
    let queue = DispatchQueue(label: "test.token.shared")
    let icon = sampleIcon()
    let read = expectation(description: "shared decode")
    let cache = TokenIconCache { _, _ in read.fulfill(); return icon }
    let model = WalletSvgImageViewModel(svgString: "source", cache: cache, queue: queue)
    let first = reviewCell(), second = reviewCell()
    let item = review("VAL", "1", image: model)
    queue.suspend()
    first.set(item: item, context: nil)
    second.set(item: item, context: nil)
    first.prepareForReuse()
    queue.resume()
    await fulfillment(of: [read], timeout: 5)
    await drainIconQueue(queue)
    XCTAssertNil(first.reviewView.assetImageView.image)
    XCTAssertTrue(second.reviewView.assetImageView.image === icon)
  }
  func testFailedReviewIconKeepsItsFallbackOutOfTheSharedCache() async {
    let queue = DispatchQueue(label: "test.token.fallback")
    let cache = TokenIconCache { _, _ in nil }
    let first = sampleIcon(), second = sampleIcon()
    let a = WalletSvgImageViewModel(svgString: "invalid", fallback: first, cache: cache, queue: queue)
    let b = WalletSvgImageViewModel(svgString: "invalid", fallback: second, cache: cache, queue: queue)
    let delivered = expectation(description: "each review retains its own fallback")
    delivered.expectedFulfillmentCount = 2
    a.loadImage { image, _ in XCTAssertTrue(image === first); delivered.fulfill() }
    b.loadImage { image, _ in XCTAssertTrue(image === second); delivered.fulfill() }
    await fulfillment(of: [delivered], timeout: 5)
    XCTAssertNil(cache.cachedImage(for: "invalid"))
  }
  func testReusedSwapCellCancelsBothOldIconsAndIgnoresLateImages() {
    let first = ReuseImageLoader(), second = ReuseImageLoader()
    let item = ConfirmAssetsItem(
      firstAssetImageModel: .init(imageViewModel: first, amountText: "1", symbol: "XOR"),
      secondAssetImageModel: .init(imageViewModel: second, amountText: "2", symbol: "VAL"),
      operationImageName: "Wallet/swapArrow")
    let cell = ConfirmAssetsCell(style: .default, reuseIdentifier: nil)
    cell.set(item: item, context: nil)
    cell.prepareForReuse()
    first.complete(sampleIcon())
    second.complete(sampleIcon())
    XCTAssertEqual(first.cancellations, 1)
    XCTAssertEqual(second.cancellations, 1)
    let views = all(ConfirmAssetView.self, in: cell)
    XCTAssertEqual(views.count, 2)
    XCTAssertTrue(views.allSatisfy { $0.imageView.image == nil })
  }
  func testLateImageFromPreviousBindingCannotReplaceCurrentAsset() {
    let cell = reviewCell()
    let old = ReuseImageLoader()
    let fresh = ReuseImageLoader()
    cell.set(item: review("OLD", "1", image: old), context: nil)
    cell.set(item: review("NEW", "4", image: fresh), context: nil)
    let expected = UIImage(systemName: "circle")!
    fresh.complete(expected)
    old.complete(UIImage(systemName: "star"))
    XCTAssertTrue(cell.reviewView.assetImageView.image === expected)
  }
  func testLateImageCannotPopulateAnAssetWithNoImage() {
    let cell = reviewCell()
    let loader = ReuseImageLoader()
    cell.set(item: review("OLD", "1", image: loader), context: nil)
    cell.set(item: review("NEW", "1"), context: nil)
    loader.complete(UIImage(systemName: "star"))
    XCTAssertNil(cell.reviewView.assetImageView.image)
  }
  func testPreparingAReusedCellInvalidatesItsPendingImage() {
    let cell = reviewCell()
    let loader = ReuseImageLoader()
    cell.set(item: review("OLD", "1", image: loader), context: nil)
    cell.prepareForReuse()
    loader.complete(UIImage(systemName: "star"))
    XCTAssertNil(cell.reviewView.assetImageView.image)
  }
  func testCurrentImageFailureLeavesTheAssetBlank() {
    let cell = reviewCell()
    let loader = ReuseImageLoader()
    cell.set(item: review("NEW", "1", image: loader), context: nil)
    loader.complete(nil)
    XCTAssertNil(cell.reviewView.assetImageView.image)
  }

}
private final class CellButtonRecorder: ButtonCellDelegate {
  var count = 0
  func buttonTapped() { count += 1 }
}

private final class ReuseImageLoader: WalletImageViewModelProtocol {
  var image: UIImage?
  private var callback: ((UIImage?, Error?) -> Void)?
  func loadImage(with completionBlock: @escaping (UIImage?, Error?) -> Void) {
    callback = completionBlock
  }
  private(set) var cancellations = 0
  func complete(_ image: UIImage?) { callback?(image, nil) }
  func cancel() { cancellations += 1 }
}

@MainActor final class NodeContextMenuLifecycleTests: XCTestCase {
    private func node(_ name: String = "Local fixture") -> ChainNodeModel {
        ChainNodeModel(url: URL(string: "wss://example.invalid/\(name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)!)")!, name: name, apikey: nil)
    }
    private func actions(_ view: NodeView) throws -> [UIAction] {
        let configuration = try XCTUnwrap(view.contextMenuInteraction(UIContextMenuInteraction(delegate: view), configurationForMenuAtLocation: .zero))
        let block = try XCTUnwrap(configuration.value(forKey: "actionProvider"))
        let provider = unsafeBitCast(block as AnyObject, to: (@convention(block) ([UIMenuElement]) -> UIMenu?).self)
        let menu = try XCTUnwrap(provider([]))
        return menu.children.compactMap { $0 as? UIAction }
    }
    private func perform(_ action: UIAction) {
        let control = UIButton(type: .system)
        control.addAction(action, for: .touchUpInside)
        control.sendActions(for: .touchUpInside)
    }
    func testMoreButtonTargetsItsOwningRowRatherThanTheViewType() throws {
        let view = NodeView()
        let button = try XCTUnwrap(view.subviews.compactMap { $0 as? UIButton }.first)
        XCTAssertTrue(button.allTargets.contains { ($0.base as AnyObject) === view })
        XCTAssertEqual(button.actions(forTarget: view, forControlEvent: .touchUpInside), ["onMoreTap"])
    }
    func testMenuSeparatesCopyEditAndDestructiveRemoval() throws {
        let view = NodeView(); view.updateView(model: NodeViewModel(node: node(), isSelected: false, isCustom: true))
        let menu = try actions(view)
        XCTAssertEqual(menu.map(\.title), [R.string.localizable.commonCopyAddress(preferredLanguages: .currentLocale),
            R.string.localizable.selectNodeCustomNodeEditNode(preferredLanguages: .currentLocale),
            R.string.localizable.commonRemove(preferredLanguages: .currentLocale)])
        XCTAssertFalse(menu[0].attributes.contains(.destructive)); XCTAssertFalse(menu[1].attributes.contains(.destructive))
        XCTAssertTrue(menu[2].attributes.contains(.destructive))
    }
    func testCopyActionDeliversTheExactNodeWithoutEditingOrRemoving() throws {
        let view = NodeView(); let expected = node(); var copied = [ChainNodeModel](), edits = 0, removals = 0
        view.updateView(model: NodeViewModel(node: expected, isSelected: true, isCustom: true))
        view.onCopy = { copied.append($0) }; view.onEdit = { _ in edits += 1 }; view.onRemove = { _ in removals += 1 }
        perform(try actions(view)[0])
        XCTAssertEqual(copied, [expected]); XCTAssertEqual(edits, 0); XCTAssertEqual(removals, 0)
    }
    func testEditActionDeliversTheExactNodeWithoutRemoving() throws {
        let view = NodeView(); let expected = node(); var edited = [ChainNodeModel](), removals = 0
        view.updateView(model: NodeViewModel(node: expected, isSelected: false, isCustom: true))
        view.onEdit = { edited.append($0) }; view.onRemove = { _ in removals += 1 }
        perform(try actions(view)[1]); XCTAssertEqual(edited, [expected]); XCTAssertEqual(removals, 0)
    }
    func testRemoveActionDeliversOnlyTheChosenNode() throws {
        let view = NodeView(); let expected = node(); var removed = [ChainNodeModel]()
        view.updateView(model: NodeViewModel(node: expected, isSelected: false, isCustom: true))
        view.onRemove = { removed.append($0) }
        perform(try actions(view)[2]); XCTAssertEqual(removed, [expected])
    }
    func testUnboundMenuActionsCannotInventANode() throws {
        let view = NodeView(); var calls = 0
        view.onCopy = { _ in calls += 1 }; view.onEdit = { _ in calls += 1 }; view.onRemove = { _ in calls += 1 }
        try actions(view).forEach(perform); XCTAssertEqual(calls, 0)
    }
    func testRetainedMenuActionsAreHarmlessAfterTheirRowIsReleased() throws {
        var view: NodeView? = NodeView(); weak var retained = view; var calls = 0
        view?.updateView(model: NodeViewModel(node: node(), isSelected: false, isCustom: true))
        view?.onCopy = { _ in calls += 1 }; view?.onEdit = { _ in calls += 1 }; view?.onRemove = { _ in calls += 1 }
        let menu = try actions(XCTUnwrap(view)); view = nil
        XCTAssertNil(retained); menu.forEach(perform); XCTAssertEqual(calls, 0)
    }
    func testReboundRowMenuUsesTheCurrentModelAndCallback() throws {
        let view = NodeView(); var oldCalls = 0, current = [ChainNodeModel]()
        view.updateView(model: NodeViewModel(node: node("Old"), isSelected: false, isCustom: true)); view.onCopy = { _ in oldCalls += 1 }
        let expected = node("Current")
        view.updateView(model: NodeViewModel(node: expected, isSelected: true, isCustom: true)); view.onCopy = { current.append($0) }
        perform(try actions(view)[0]); XCTAssertEqual(current, [expected]); XCTAssertEqual(oldCalls, 0)
    }
}

@MainActor final class AlertDispatchBoundaryTests: XCTestCase {
    private func invoke(_ action: UIAlertAction) throws {
        let block = try XCTUnwrap(action.value(forKey: "handler"))
        unsafeBitCast(block as AnyObject, to: (@convention(block) (UIAlertAction) -> Void).self)(action)
    }
    private func alert(_ host: AlertDispatchHost) throws -> UIAlertController { try XCTUnwrap(host.presented.last as? UIAlertController) }
    func testCloseCompletionWaitsForTheExplicitCloseAction() throws {
        let host = AlertDispatchHost(), route = AlertDispatchRoute(); var closed = 0
        route.present(message: "Message", title: "Title", closeAction: "Close", from: host) { closed += 1 }
        let shown = try alert(host)
        XCTAssertEqual(shown.title, "Title"); XCTAssertEqual(shown.message, "Message")
        XCTAssertEqual(shown.actions.map(\.style), [.cancel]); XCTAssertEqual(closed, 0)
        try invoke(XCTUnwrap(shown.actions.first)); XCTAssertEqual(closed, 1)
    }
    func testBackgroundSimpleAlertPresentsOnMain() async throws {
        let host = AlertDispatchHost(), route = AlertDispatchRoute(), shown = expectation(description: "main simple alert")
        host.didPresent = { shown.fulfill() }
        DispatchQueue.global().async { route.present(message: "Offline", title: "Read failed", closeAction: "OK", from: host) }
        await fulfillment(of: [shown], timeout: 2)
        XCTAssertEqual(host.onMain, [true]); XCTAssertEqual(try alert(host).message, "Offline")
    }
    func testBackgroundAlertWithCompletionKeepsItsCloseHandler() async throws {
        let host = AlertDispatchHost(), route = AlertDispatchRoute(), shown = expectation(description: "main completion alert")
        var closed = false; host.didPresent = { shown.fulfill() }
        DispatchQueue.global().async { route.present(message: "Retry", title: "Notice", closeAction: "Done", from: host) { closed = true } }
        await fulfillment(of: [shown], timeout: 2)
        XCTAssertEqual(host.onMain, [true]); XCTAssertFalse(closed)
        try invoke(XCTUnwrap(try alert(host).actions.first)); XCTAssertTrue(closed)
    }
    func testBackgroundStaticPresenterAlsoReturnsToMain() async throws {
        let host = AlertDispatchHost(), shown = expectation(description: "main static alert"); host.didPresent = { shown.fulfill() }
        DispatchQueue.global().async { UIAlertController.present(message: "Message", title: "Title", closeAction: "Close", with: host) }
        await fulfillment(of: [shown], timeout: 2)
        XCTAssertEqual(host.onMain, [true]); XCTAssertEqual(try alert(host).actions.map(\.title), ["Close"])
    }
    func testBackgroundActionSheetPreservesAllActionStyles() async throws {
        let host = AlertDispatchHost(), route = AlertDispatchRoute(), shown = expectation(description: "main action sheet")
        host.didPresent = { shown.fulfill() }
        let model = AlertPresentableViewModel(title: "Actions", message: "Choose", actions: [
            AlertPresentableAction(title: "Inspect"), AlertPresentableAction(title: "Remove", style: .destructive),
            AlertPresentableAction(title: "Cancel", style: .cancel)], closeAction: nil)
        DispatchQueue.global().async { route.present(viewModel: model, style: .actionSheet, from: host) }
        await fulfillment(of: [shown], timeout: 2)
        let presented = try alert(host)
        XCTAssertEqual(host.onMain, [true]); XCTAssertEqual(presented.preferredStyle, .actionSheet)
        XCTAssertEqual(presented.actions.map(\.style), [.default, .destructive, .cancel])
    }
    func testModelActionInvokesOnlyTheSelectedHandler() throws {
        let host = AlertDispatchHost(), route = AlertDispatchRoute(); var events = [String]()
        route.present(viewModel: AlertPresentableViewModel(title: nil, message: nil, actions: [
            AlertPresentableAction(title: "One") { events.append("one") },
            AlertPresentableAction(title: "Two", style: .destructive) { events.append("two") }], closeAction: "Close"), style: .alert, from: host)
        let presented = try alert(host); XCTAssertEqual(presented.actions.count, 3); XCTAssertTrue(events.isEmpty)
        try invoke(presented.actions[1]); XCTAssertEqual(events, ["two"])
        XCTAssertNil(presented.actions[2].value(forKey: "handler"))
    }
    func testActionWithoutAHandlerIsSafeToChoose() throws {
        let host = AlertDispatchHost(), route = AlertDispatchRoute()
        route.present(viewModel: AlertPresentableViewModel(title: "Information", message: nil,
            actions: [AlertPresentableAction(title: "Understood")], closeAction: nil), style: .alert, from: host)
        let presented = try alert(host); try invoke(XCTUnwrap(presented.actions.first))
        XCTAssertEqual(host.presented.count, 1); XCTAssertEqual(presented.actions.count, 1)
    }
}
private final class AlertDispatchRoute: AlertPresentable {}
private final class AlertDispatchHost: UIViewController, ControllerBackedProtocol {
    var presented = [UIViewController](), onMain = [Bool](), didPresent: (() -> Void)?
    override func present(_ controller: UIViewController, animated: Bool, completion: (() -> Void)? = nil) {
        presented.append(controller); onMain.append(Thread.isMainThread); completion?(); didPresent?()
    }
}
private final class ReviewTaps: ConfirmViewModelProtocol {
  let title: String? = nil, imageName: String? = nil
  var setupItems: (([SoramitsuTableViewItemProtocol]) -> Void)?
  var reloadItems: (([SoramitsuTableViewItemProtocol]) -> Void)?
  var keepsConfirmInReach: Bool { true }
  var enabled = true, count = 0
  var amount = "1"
  func viewDidLoad() { publish() }
  func publish() {
    let title = SoramitsuTextItem(text: WalletUX.format("Send %@", amount + " XOR"), fontData: FontType.buttonM, textColor: .bgSurface, alignment: .center)
    setupItems?([SendReviewItem(imageViewModel: nil, symbol: "XOR", amount: amount, fiat: "", recipient: "recipient"),
                 SoramitsuButtonItem(title: title, isEnable: enabled) { [weak self] in self?.count += 1 }])
  }
}

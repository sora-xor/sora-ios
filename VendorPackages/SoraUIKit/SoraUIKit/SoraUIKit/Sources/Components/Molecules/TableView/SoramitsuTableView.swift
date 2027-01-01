import UIKit

public final class SoramitsuTableView: UITableView, Molecule {

	public enum DeleteMode {
		case `default`
		case onlyModels
	}

	public let sora: SoramitsuTableViewConfiguration<SoramitsuTableView, SoramitsuTableViewSection>

	private var loadingIndicatorShown = false {
		didSet {
			reloadEmptyView()
		}
	}

	public var emptyView: UIView? = nil {
		didSet {
			oldValue?.removeFromSuperview()
			if let view = emptyView {
				insertSubview(view, at: 0)
			}
			reloadEmptyView()
		}
	}

	public weak var scrollViewDelegate: UIScrollViewDelegate?

	/// The width rows are drawn at: the table's, or the readable width in a table wider than that
	/// (see `SoramitsuTableViewCell.readableFrame(for:)`). Row heights are worked out for this width.
	public var readableRowWidth: CGFloat {
		bounds.width - LayoutCanvas.readableInset(forWidth: bounds.width) * 2
	}

	/// The rows are cards that lie back a little as they come in from below (`LitDepth`).
	public var cardsLieBack = false { didSet { if cardsLieBack != oldValue { setNeedsLayout() } } }

	fileprivate var shouldHandlePagination = true

	public weak var tableViewObserver: SoramitsuTableViewObserver?

	init(style: SoramitsuStyle, tableViewType: SoramitsuTableViewType) {
		sora = SoramitsuTableViewConfiguration(style: style)
		super.init(frame: .zero, style: tableViewType.uiType())
        sora.owner = self
		alwaysBounceVertical = false
		tableViewType.makeDescriptor().configure(self)
		dataSource = self
		delegate = self
	}

	public func reloadItems(items: [SoramitsuTableViewItemProtocol],
							with animation: UITableView.RowAnimation = .automatic) {
		let indexes = sora.sections.indexPaths(of: items)
		if !indexes.isEmpty {
			reloadRows(at: indexes, with: animation)
		}
	}
    
	public func deleteItems(items: [SoramitsuTableViewItemProtocol],
							mode: DeleteMode = .default) {
		let sections = sora.sections
		let indexes = sections.indexPaths(of: items)
		// All paths refer to the original rows. Publish one change per affected section.
		for (index, paths) in Dictionary(grouping: indexes, by: \.section) {
			let rows = sections[index].rows
			let removed = Set(paths.map(\.row))
			sections[index].rows = rows.indices.compactMap { removed.contains($0) ? nil : rows[$0] }
		}
	}

	public func deleteEmptySections() {
		sora.sections.removeAll(where: { $0.rows.isEmpty })
	}

	public func scrollToItem(item: SoramitsuTableViewItemProtocol, position: UITableView.ScrollPosition, animated: Bool = false) {
		guard let indexPath = sora.sections.indexPath(of: item) else { return }
		scrollToRow(at: indexPath, at: position, animated: animated)
	}

	public func cellForItem(item: SoramitsuTableViewItemProtocol) -> UITableViewCell? {
		guard let indexPath = sora.sections.indexPath(of: item) else { return nil }
		return self.cellForRow(at: indexPath)
	}

	public override func touchesShouldCancel(in view: UIView) -> Bool {
		if sora.cancelsTouchesOnDragging && view is UIControl {
			return true
		}
		return super.touchesShouldCancel(in: view)
	}

	@available(*, unavailable)
	required public override init(frame: CGRect, style: UITableView.Style) {
		fatalError("init(frame:style:) has not been implemented")
	}

	@available(*, unavailable)
	required init?(coder aDecoder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	public override func reloadData() {
		super.reloadData()
		reloadEmptyView()
	}

	private var measuredWidth: CGFloat = 0

	/// Rows measure themselves for the table's width. When a table that is already showing rows gets
	/// another width (its window was resized: a phone folded or unfolded), they are measured again.
	/// A table on a classic phone gets its width once and keeps it.
	public override func layoutSubviews() {
		super.layoutSubviews()
		if cardsLieBack { LitDepth.place(visibleCells, in: self) }
		let width = bounds.width
		guard width != measuredWidth else { return }
		let resized = measuredWidth > 0
		measuredWidth = width
		guard resized else { return }
		DispatchQueue.main.async { [weak self] in
			guard let self, self.window != nil, self.sora.doesHaveAnyRows() else { return }
			UIView.performWithoutAnimation {
				self.beginUpdates()
				self.endUpdates()
			}
		}
	}

	@objc public func resetPagination() {
		sora.updatePagination()
	}

	func addLoadingIndicator(position: PagePosition) {
		sora.paginationIndicator.start()
		switch position {
		case .bottom:
			sora.tableViewFooter = sora.paginationIndicator
		case .top:
			sora.tableViewHeader = sora.paginationIndicator
		}
		loadingIndicatorShown = true
	}

	func removeLoadingIndicator(position: PagePosition) {
		sora.paginationIndicator.stop()
		switch position {
		case .bottom:
			sora.tableViewFooter = nil
		case .top:
			sora.tableViewHeader = nil
		}

		if let type = sora.paginationHandler?.paginationType {
			switch type {
			case .both:
				loadingIndicatorShown = sora.tableViewFooter != nil || sora.tableViewHeader != nil
			case .bottom:
				loadingIndicatorShown = false
			}
		}
	}

	func reloadEmptyView() {
		UIView.animate(withDuration: CATransaction.animationDuration()) {
			self.emptyView?.alpha = !self.sora.doesHaveAnyRows() && !self.loadingIndicatorShown ? 1 : 0
		}
	}

	/// Pulling a card's list down closes the card; a list that refreshed instead could only be closed by its bar.
	/// What stands on a card is read afresh each time it opens.
	public override func didMoveToWindow() {
		super.didMoveToWindow()
		if window != nil, isOnACard { refreshControl = nil }
	}

	private var isOnACard: Bool { isOnGlassSheet }

	func updateRefreshControl() {
		if let handler = sora.paginationHandler, handler.possibleToMakePullToRefresh(), !isOnACard {
			refreshControl = UIRefreshControl()
			refreshControl?.addTarget(self, action: #selector(resetPagination), for: .valueChanged)
		} else {
			refreshControl = nil
		}
		alwaysBounceVertical = (sora.paginationHandler?.possibleToMakePullToRefresh() ?? false) || alwaysBounceVertical
	}

	private func handlePaginationIfNeeded(for indexPath: IndexPath) {
		guard shouldHandlePagination else { return }

		if isFirst(indexPath: indexPath) {
			sora.handlePagination(position: .top)
			return
		}

		if isLast(indexPath: indexPath) {
			sora.handlePagination(position: .bottom)
			return
		}
	}

	private func isFirst(indexPath: IndexPath) -> Bool {
		IndexPath(row: .zero, section: .zero) == indexPath
	}

	private func isLast(indexPath: IndexPath) -> Bool {
		let lastSection = numberOfSections
		let lastRow = numberOfRows(inSection: lastSection - 1)
		let last = IndexPath(row: lastRow - 1, section: lastSection - 1)
		return last == indexPath
	}
}

extension SoramitsuTableView: UITableViewDataSource {
	public func numberOfSections(in tableView: UITableView) -> Int {
		return sora.sections.count
	}

	public func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
		sora.sections[safe: section]?.rows.count ?? 0
	}

	public func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
		sora.sections.section(containing: indexPath)?.cellForRow(at: indexPath, in: self) ?? UITableViewCell()
	}

	public func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
		sora.sections[safe: section]?.viewForHeader(in: self)
	}

    public func tableView(_ tableView: UITableView, canMoveRowAt indexPath: IndexPath) -> Bool {
        sora.sections.section(containing: indexPath)?.canMoveRow(at: indexPath) ?? false
    }

    public func tableView(_ tableView: UITableView, moveRowAt sourceIndexPath: IndexPath, to destinationIndexPath: IndexPath) {
        tableViewObserver?.didMoveRow(at: sourceIndexPath, to: destinationIndexPath)
    }
}

extension SoramitsuTableView: UITableViewDelegate {

	public func tableView(_ tableView: UITableView, heightForHeaderInSection section: Int) -> CGFloat {
		sora.sections[safe: section]?.heightForHeader(in: section, in: self) ?? 0
	}

	public func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
		sora.sections.section(containing: indexPath)?.heightForRow(at: indexPath, boundingWidth: readableRowWidth) ?? 0
	}

	public func tableView(_ tableView: UITableView, estimatedHeightForRowAt indexPath: IndexPath) -> CGFloat {
		guard let section = sora.sections.section(containing: indexPath) else { return 0 }
		return section.estimatedHeightForRow(at: indexPath, boundingWidth: readableRowWidth) ?? estimatedRowHeight
	}

	public func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
		guard let item = sora.sections.item(for: indexPath) else { return }
		tableViewObserver?.didSelectRow(at: indexPath)
		// A selection observer can synchronously replace or remove the tapped row.
		guard let section = sora.sections.section(containing: indexPath), section.rows[indexPath.row] === item else { return }
		section.didSelectRow(at: indexPath)
		tableView.deselectRow(at: indexPath, animated: true)
	}

	public func tableView(_ tableView: UITableView,
						  leadingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
		guard let actions = sora.sections.section(containing: indexPath)?.leadingActions(at: indexPath) else { return nil }
		let config = UISwipeActionsConfiguration(actions: actions)
		return config
	}

	public func tableView(_ tableView: UITableView,
						  trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
		guard let actions = sora.sections.section(containing: indexPath)?.trailingActions(at: indexPath) else { return nil }
		let config = UISwipeActionsConfiguration(actions: actions)
		return config
	}

	public func tableView(_ tableView: UITableView, canEditRowAt indexPath: IndexPath) -> Bool {
		guard let section = sora.sections.section(containing: indexPath) else { return false }
		return section.trailingActions(at: indexPath)?.isEmpty == false || section.leadingActions(at: indexPath)?.isEmpty == false
	}

	public func tableView(_ tableView: UITableView, willDisplay cell: UITableViewCell, forRowAt indexPath: IndexPath) {
		handlePaginationIfNeeded(for: indexPath)
	}

	public func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
		scrollViewDelegate?.scrollViewDidEndScrollingAnimation?(scrollView)
	}

	public func scrollViewDidScroll(_ scrollView: UIScrollView) {
		scrollViewDelegate?.scrollViewDidScroll?(scrollView)
	}

	public func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
		scrollViewDelegate?.scrollViewWillBeginDragging?(scrollView)
	}

	public func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
		scrollViewDelegate?.scrollViewDidEndDecelerating?(scrollView)
	}

	public func scrollViewDidScrollToTop(_ scrollView: UIScrollView) {
		scrollViewDelegate?.scrollViewDidScrollToTop?(scrollView)
	}

	public func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
		scrollViewDelegate?.scrollViewDidEndDragging?(scrollView, willDecelerate: decelerate)
	}

	public func scrollViewWillEndDragging(_ scrollView: UIScrollView,
										  withVelocity velocity: CGPoint,
										  targetContentOffset: UnsafeMutablePointer<CGPoint>) {
		scrollViewDelegate?.scrollViewWillEndDragging?(scrollView,
													   withVelocity: velocity,
													   targetContentOffset: targetContentOffset)
	}

	public func tableView(_ tableView: UITableView, shouldShowMenuForRowAt indexPath: IndexPath) -> Bool {
		guard let actions = sora.sections.item(for: indexPath)?.menuActions, !actions.isEmpty else { return false }
		UIMenuController.shared.menuItems = actions.map { $0.makeMenuItem() }
		UIMenuController.shared.arrowDirection = .down
		return true
	}

	public func tableView(_ tableView: UITableView, canPerformAction action: Selector, forRowAt indexPath: IndexPath,
						  withSender sender: Any?) -> Bool {
		let actions = sora.sections.item(for: indexPath)?.menuActions
		return actions?.contains { $0.selector == action } ?? false
	}

	public func tableView(_ tableView: UITableView, performAction action: Selector, forRowAt indexPath: IndexPath, withSender sender: Any?) {
		// Нужен для работы UIMenuController
	}
}

// MARK: - Публичные конструкторы
public extension SoramitsuTableView {

	convenience init(type: SoramitsuTableViewType = .plain,
					 configurator: ((SoramitsuTableViewConfiguration<SoramitsuTableView, SoramitsuTableViewSection>) -> Void)? = nil) {
		self.init(style: SoramitsuUI.shared.style, tableViewType: type)
		configurator?(sora)
	}

	convenience init() {
		self.init(style: SoramitsuUI.shared.style, tableViewType: .plain)
	}
}

extension SoramitsuTableView {
    
	func performWithoutScrolling(changingRows: Bool, action: () -> Void) {
		layoutIfNeeded()
		let oldOffsetY: CGFloat = contentOffset.y
		if let firstRow = sora.sections.first?.rows.first {
			let oldRect = rectForRow(at: IndexPath(row: .zero, section: .zero))
			shouldHandlePagination = false
			action()
			layoutIfNeeded()
			if let rowNewNumber = self.sora.sections.indexPath(of: firstRow) {
				let newRect = self.rectForRow(at: rowNewNumber)
				let diff = newRect.minY - oldRect.minY
				self.contentOffset.y = oldOffsetY + diff
				layoutIfNeeded()
			}
			shouldHandlePagination = true
			if changingRows {
				reloadData()
			}
		} else {
			action()
		}
	}
}

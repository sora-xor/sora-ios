extension Array where Element == SoramitsuTableViewSectionProtocol {

	func indexPath(of item: SoramitsuTableViewItemProtocol) -> IndexPath? {
		for pair in enumerated() {
			guard let index = pair.element.rows.firstIndex(where: { row in row.isEqual(item) }) else {
				continue
			}
			return IndexPath(row: index, section: pair.offset)
		}
		return nil
	}

	/// Match each requested item once, at its first row, just like indexPath(of:).
	func indexPaths(of items: [SoramitsuTableViewItemProtocol]) -> [IndexPath] {
		guard !items.isEmpty else { return [] }
		if items.count == 1 { return indexPath(of: items[0]).map { [$0] } ?? [] }

		var wanted = Set<NSObject>(minimumCapacity: items.count)
		for item in items { wanted.insert(item) }
		var paths: [IndexPath] = []
		for (sectionIndex, section) in enumerated() {
			for (rowIndex, row) in section.rows.enumerated() where wanted.remove(row) != nil {
				paths.append(IndexPath(row: rowIndex, section: sectionIndex))
				if wanted.isEmpty { return paths }
			}
		}
		return paths
	}

	func section(containing indexPath: IndexPath) -> SoramitsuTableViewSectionProtocol? {
		guard indexPath.count == 2, indices.contains(indexPath.section),
			  self[indexPath.section].rows.indices.contains(indexPath.row) else {
			return nil
		}
		return self[indexPath.section]
	}

	func item(for indexPath: IndexPath) -> SoramitsuTableViewItemProtocol? {
		section(containing: indexPath)?.rows[indexPath.row]
	}
}

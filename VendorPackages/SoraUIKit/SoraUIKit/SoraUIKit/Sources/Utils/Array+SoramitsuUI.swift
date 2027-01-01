extension Array {

	mutating func append(_ newElement: Element, if conditionClosure: @autoclosure () -> Bool) {
		if conditionClosure() {
			append(newElement)
		}
	}

	mutating func insert(_ newElement: Element, at index: Int, if conditionClosure: @autoclosure () -> Bool) {
		if conditionClosure() {
			insert(newElement, at: index)
		}
	}

	subscript(index: Int, element: Element?) -> Element? {
		let arr = self
		guard index >= 0, index < arr.count else { return element }
		return arr[index]
	}

	subscript(safe index: Int) -> Element? {
		let arr = self
		guard index >= 0, index < arr.count else { return nil }
		return arr[index]
	}
}

public extension Array where Element: Hashable {

	struct DiffableResult<Value> {
		struct DiffableItem<Item> {
			let element: Item
			let offset: Int
		}

		let inserted: [DiffableItem<Value>]
		let removed: [DiffableItem<Value>]
		let hasDuplicates: Bool
	}

	func getDifference(form other: [Element]) -> DiffableResult<Element> {
		let thisSet = Set(self)
		let otherSet = Set(other)

		guard thisSet.count == count, otherSet.count == other.count else {
			return DiffableResult(inserted: [], removed: [], hasDuplicates: true)
		}

		return DiffableResult(
			inserted: other.enumerated().compactMap { offset, element in
				thisSet.contains(element) ? nil : .init(element: element, offset: offset)
			},
			removed: enumerated().compactMap { offset, element in
				otherSet.contains(element) ? nil : .init(element: element, offset: offset)
			},
			hasDuplicates: false
		)
	}
}

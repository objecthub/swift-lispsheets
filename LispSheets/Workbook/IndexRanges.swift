//
//  IndexRanges.swift
//  LispSheets
//

import LispKitCS

///
/// A set of indices of columns or rows, e.g. of the hidden ones. It consists of ranges, since
/// thousands of consecutive rows can be hidden.
///
nonisolated struct IndexRanges: Hashable, Sendable {

  /// The ranges in ascending order. There is at least one other index between two of them.
  private(set) var ranges: [ClosedRange<Int>] = []

  init() {}

  init(_ ranges: [ClosedRange<Int>]) {
    for range in ranges {
      self.insert(range)
    }
  }

  var isEmpty: Bool {
    return self.ranges.isEmpty
  }

  /// The number of indices
  var count: Int {
    return self.ranges.reduce(0) { $0 + $1.count }
  }

  /// Returns the indices that are not in `other`.
  func subtracting(_ other: IndexRanges) -> IndexRanges {
    var result = self
    for range in other.ranges {
      result.remove(range)
    }
    return result
  }

  /// Returns the indices that are in one of both sets.
  func union(_ other: IndexRanges) -> IndexRanges {
    guard !self.isEmpty else {
      return other
    }
    var result = self
    for range in other.ranges {
      result.insert(range)
    }
    return result
  }

  /// Returns the position of the first range that ends at `index` or behind it.
  private func position(endingFrom index: Int) -> Int {
    var (low, high) = (0, self.ranges.count)
    while low < high {
      let middle = (low + high) / 2
      if self.ranges[middle].upperBound < index {
        low = middle + 1
      } else {
        high = middle
      }
    }
    return low
  }

  /// Returns the range to which `index` belongs.
  func range(containing index: Int) -> ClosedRange<Int>? {
    let position = self.position(endingFrom: index)
    return position < self.ranges.count && self.ranges[position].contains(index) ?
      self.ranges[position] : nil
  }

  func contains(_ index: Int) -> Bool {
    return self.range(containing: index) != nil
  }

  /// Returns all ranges that have an index in common with `range`.
  func ranges(touching range: ClosedRange<Int>) -> [ClosedRange<Int>] {
    return Array(self.ranges[self.position(endingFrom: range.lowerBound)...]
                   .prefix { $0.lowerBound <= range.upperBound })
  }

  mutating func insert(_ range: ClosedRange<Int>) {
    // Neighbors become a single range
    let old = self.ranges(touching: (range.lowerBound - 1)...(range.upperBound + 1))
    let start = self.position(endingFrom: range.lowerBound - 1)
    let new = min(range.lowerBound, old.first?.lowerBound ?? range.lowerBound)...max(
      range.upperBound, old.last?.upperBound ?? range.upperBound)
    self.ranges.replaceSubrange(start..<(start + old.count), with: [new])
  }

  mutating func remove(_ range: ClosedRange<Int>) {
    let old = self.ranges(touching: range)
    let start = self.position(endingFrom: range.lowerBound)
    var rest: [ClosedRange<Int>] = []
    if let first = old.first, first.lowerBound < range.lowerBound {
      rest.append(first.lowerBound...(range.lowerBound - 1))
    }
    if let last = old.last, last.upperBound > range.upperBound {
      rest.append((range.upperBound + 1)...last.upperBound)
    }
    self.ranges.replaceSubrange(start..<(start + old.count), with: rest)
  }

  /// Returns the first index from `index` on that is not in the set.
  func firstOutside(from index: Int) -> Int {
    return self.range(containing: index).map { $0.upperBound + 1 } ?? index
  }

  /// Returns the last index up to `index` that is not in the set, or nil if there is none.
  func lastOutside(upTo index: Int) -> Int? {
    let last = self.range(containing: index).map { $0.lowerBound - 1 } ?? index
    return last < 0 ? nil : last
  }

  /// Returns the indices in `range` that are not in the set.
  func outside(in range: ClosedRange<Int>) -> [Int] {
    var indices: [Int] = []
    var next = range.lowerBound
    for hidden in self.ranges(touching: range) {
      if next < hidden.lowerBound {
        indices.append(contentsOf: next..<hidden.lowerBound)
      }
      next = hidden.upperBound + 1
    }
    if next <= range.upperBound {
      indices.append(contentsOf: next...range.upperBound)
    }
    return indices
  }

  /// Returns the indices after columns or rows were inserted or deleted. The inserted ones are not
  /// in the set, also if they are in the middle of a range.
  func moved(by change: CSSheetChange) -> IndexRanges {
    var moved = IndexRanges()
    for range in self.ranges {
      if change.isInsertion {
        if range.lowerBound < change.index {
          moved.insert(range.lowerBound...min(range.upperBound, change.index - 1))
        }
        if range.upperBound >= change.index {
          moved.insert((max(range.lowerBound, change.index) + change.count)...(
            range.upperBound + change.count))
        }
      } else {
        let first = change.adjusted(count: range.lowerBound)
        let end = change.adjusted(count: range.upperBound + 1)
        if first < end {
          moved.insert(first...(end - 1))
        }
      }
    }
    return moved
  }
}

// MARK: - Hidden columns and rows

nonisolated extension SheetLayout {

  /// Can columns be hidden? One has to remain visible.
  func canHide(columns: ClosedRange<Int>) -> Bool {
    return SheetLayout.neighbor(of: columns, self.hiddenColumns, count: self.columnCount) != nil
  }

  func canHide(rows: ClosedRange<Int>) -> Bool {
    return SheetLayout.neighbor(of: rows, self.hiddenRows, count: self.rowCount) != nil
  }

  /// Returns the visible column after `columns`, or the one before them if there is none.
  func visibleNeighbor(ofColumns columns: ClosedRange<Int>) -> Int? {
    return SheetLayout.neighbor(of: columns, self.hiddenColumns, count: self.columnCount)
  }

  func visibleNeighbor(ofRows rows: ClosedRange<Int>) -> Int? {
    return SheetLayout.neighbor(of: rows, self.hiddenRows, count: self.rowCount)
  }

  private static func neighbor(of range: ClosedRange<Int>,
                               _ hidden: IndexRanges,
                               count: Int) -> Int? {
    let next = hidden.firstOutside(from: range.upperBound + 1)
    return next < count ? next : hidden.lastOutside(upTo: range.lowerBound - 1)
  }

  /// Shows all columns or rows if none is visible, e.g. after the visible ones were deleted.
  mutating func showSomething() {
    if self.hiddenColumns.firstOutside(from: 0) >= self.columnCount {
      self.hiddenColumns = IndexRanges()
    }
    if self.hiddenRows.firstOutside(from: 0) >= self.rowCount {
      self.hiddenRows = IndexRanges()
    }
  }
}

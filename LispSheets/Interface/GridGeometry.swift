//
//  GridGeometry.swift
//  LispSheets
//

import CoreGraphics

///
/// Where the cells of a sheet are, in points from the top left corner of cell A1
///
nonisolated struct GridGeometry: Hashable, Sendable {

  /// The columns or the rows of a sheet
  nonisolated struct Axis: Hashable, Sendable {
    let count: Int
    let defaultSize: CGFloat
    /// The hidden columns or rows, which have the size 0. At least one is not hidden.
    let hidden: IndexRanges
    /// The sizes that differ from the default, ordered by index
    private let sizes: [Item]

    /// Consecutive columns or rows with the same size
    private nonisolated struct Item: Hashable, Sendable {
      let indices: ClosedRange<Int>
      let size: CGFloat
      /// The offset of the end of the last one
      let end: CGFloat
    }

    init(count: Int,
         defaultSize: CGFloat,
         sizes: [Int: Double],
         hidden: IndexRanges = IndexRanges()) {
      self.count = count
      self.defaultSize = defaultSize
      self.hidden = hidden
      var all = sizes.filter { 0..<count ~= $0.key && !hidden.contains($0.key) }.map {
        (indices: $0.key...$0.key, size: max(0, CGFloat($0.value)))
      }
      all.append(contentsOf: hidden.ranges.map { (indices: $0, size: 0) })
      all.sort { $0.indices.lowerBound < $1.indices.lowerBound }
      var items: [Item] = []
      for (indices, size) in all {
        let start = Axis.offset(of: indices.lowerBound, after: items.last, defaultSize)
        items.append(Item(indices: indices, size: size,
                          end: start + CGFloat(indices.count) * size))
      }
      self.sizes = items
    }

    /// Returns the offset of a column or row that belongs to `item` or is behind it.
    private static func offset(of index: Int, after item: Item?, _ size: CGFloat) -> CGFloat {
      guard let item else {
        return CGFloat(index) * size
      }
      let distance = CGFloat(index - item.indices.upperBound - 1)
      return item.end + distance * (distance < 0 ? item.size : size)
    }

    /// The number of the first items for which `predicate` holds, which must not hold for others
    private func countOfItems(where predicate: (Item) -> Bool) -> Int {
      var (low, high) = (0, self.sizes.count)
      while low < high {
        let middle = (low + high) / 2
        if predicate(self.sizes[middle]) {
          low = middle + 1
        } else {
          high = middle
        }
      }
      return low
    }

    func offset(of index: Int) -> CGFloat {
      let count = self.countOfItems { $0.indices.lowerBound < index }
      return Axis.offset(of: index, after: count == 0 ? nil : self.sizes[count - 1],
                         self.defaultSize)
    }

    func size(of index: Int) -> CGFloat {
      return self.offset(of: index + 1) - self.offset(of: index)
    }

    /// Returns the first visible column or row from `index` on, or the last one if there is none.
    func firstVisible(from index: Int) -> Int {
      let next = self.hidden.firstOutside(from: index)
      return next < self.count ? next : self.lastVisible
    }

    var lastVisible: Int {
      return self.hidden.lastOutside(upTo: self.count - 1) ?? 0
    }

    var length: CGFloat {
      return self.offset(of: self.count)
    }

    /// Returns the visible column or row at `offset`. Offsets outside of the sheet belong to the
    /// first or last one.
    func index(at offset: CGFloat) -> Int {
      let count = self.countOfItems { $0.end <= offset }
      let item = count == 0 ? nil : self.sizes[count - 1]
      let first = (item?.indices.upperBound ?? -1) + 1
      let next = Int(max(0, (offset - (item?.end ?? 0)) / self.defaultSize))
      // The next item is larger than the default if the calculated index is behind it
      let limit = count < self.sizes.count ? self.sizes[count].indices.lowerBound : self.count
      return self.firstVisible(from: min(first + next, limit, self.count - 1))
    }

    /// Returns the first visible column or row that starts at `offset` or after it.
    func firstIndex(startingAt offset: CGFloat) -> Int {
      let index = self.index(at: offset)
      return self.offset(of: index) < offset ? self.firstVisible(from: index + 1) : index
    }

    /// Returns the columns or rows that are visible between two offsets.
    func indices(from start: CGFloat, to end: CGFloat) -> ClosedRange<Int> {
      let first = self.index(at: start)
      return first...max(first, self.index(at: end))
    }

    /// Returns the number of columns or rows before the border that is closest to `offset`. Hidden
    /// ones at the border are behind it.
    func count(closestTo offset: CGFloat) -> Int {
      let index = self.index(at: offset)
      return offset - self.offset(of: index) < self.size(of: index) / 2 ?
        self.hidden.lastOutside(upTo: index - 1).map { $0 + 1 } ?? 0 : index + 1
    }

    /// Returns the column or row before which `indices` are inserted if they are dropped at `offset`.
    /// Hidden ones at the border are behind them. It is nil if the visible ones would stay in their
    /// order.
    func target(moving indices: ClosedRange<Int>, to offset: CGFloat) -> Int? {
      let target = self.count(closestTo: offset)
      let isSame = target <= indices.lowerBound ?
        self.hidden.firstOutside(from: target) >= indices.lowerBound :
        self.hidden.firstOutside(from: indices.upperBound + 1) >= target
      return isSame ? nil : target
    }

    /// Returns the column or row before which `indices` are inserted to move them by one visible
    /// neighbor, or nil if there is none.
    func target(moving indices: ClosedRange<Int>, forward: Bool) -> Int? {
      if forward {
        let next = self.hidden.firstOutside(from: indices.upperBound + 1)
        return next < self.count ? next + 1 : nil
      }
      return self.hidden.lastOutside(upTo: indices.lowerBound - 1)
    }

    /// Returns how many of the first `count` columns or rows can be frozen in a view with the given
    /// length. A third of it has to remain for the ones that scroll, of which one is visible.
    func frozenCount(_ count: Int, in length: CGFloat) -> Int {
      let limit = length * 2 / 3
      let count = max(0, min(count, self.lastVisible))
      return self.offset(of: count) <= limit ? count : min(count, self.index(at: limit))
    }
  }

  static let defaultColumnWidth: CGFloat = 96
  static let defaultRowHeight: CGFloat = 24

  let columns: Axis
  let rows: Axis

  /// `automaticHeights` are the heights of rows that follow their content (see `RowHeights`). A
  /// height in the document has precedence.
  init(_ sheet: WorkbookSheet, automaticHeights: [Int: Double] = [:]) {
    self.columns = Axis(count: sheet.layout.columnCount,
                        defaultSize: GridGeometry.defaultColumnWidth,
                        sizes: sheet.layout.columnWidths,
                        hidden: sheet.layout.hiddenColumns)
    self.rows = Axis(count: sheet.layout.rowCount,
                     defaultSize: GridGeometry.defaultRowHeight,
                     sizes: automaticHeights.merging(sheet.layout.rowHeights) { $1 },
                     hidden: sheet.layout.hiddenRows)
  }

  init(columns: Axis, rows: Axis) {
    self.columns = columns
    self.rows = rows
  }

  var size: CGSize {
    return CGSize(width: self.columns.length, height: self.rows.length)
  }

  func frame(of pos: CellPosition) -> CGRect {
    return CGRect(x: self.columns.offset(of: pos.column), y: self.rows.offset(of: pos.row),
                  width: self.columns.size(of: pos.column), height: self.rows.size(of: pos.row))
  }

  /// Returns the frame of a selection. Whole columns and rows end where the grid ends.
  func frame(of selection: GridSelection) -> CGRect {
    return self.frame(of: selection.styleArea)
  }

  func frame(of area: StyleArea) -> CGRect {
    let columns = area.columns ?? 0...(self.columns.count - 1)
    let rows = area.rows ?? 0...(self.rows.count - 1)
    return self.frame(of: CellPosition(column: columns.lowerBound, row: rows.lowerBound))
      .union(self.frame(of: CellPosition(column: columns.upperBound, row: rows.upperBound)))
  }

  /// Returns which cells are filled if the user drags the corner of `source` to a point: those in
  /// the direction in which the point is the farthest away, up to its row or column. Nil if there
  /// are none, e.g. since the sheet ends.
  func fillPlan(from source: CellArea, to point: CGPoint) -> FillPlan? {
    let frame = self.frame(of: StyleArea(source))
    let pos = self.position(at: point)
    let candidates: [(FillPlan.Direction, count: Int, distance: CGFloat)] = [
      (.down, pos.row - source.rows.upperBound, point.y - frame.maxY),
      (.up, source.rows.lowerBound - pos.row, frame.minY - point.y),
      (.right, pos.column - source.columns.upperBound, point.x - frame.maxX),
      (.left, source.columns.lowerBound - pos.column, frame.minX - point.x)
    ]
    var farthest = candidates[0]
    for candidate in candidates where candidate.distance > farthest.distance {
      farthest = candidate
    }
    return farthest.count > 0 && farthest.distance >= 0 ?
      FillPlan(source, farthest.0, farthest.count) : nil
  }

  func position(at point: CGPoint) -> CellPosition {
    return CellPosition(column: self.columns.index(at: point.x), row: self.rows.index(at: point.y))
  }
}

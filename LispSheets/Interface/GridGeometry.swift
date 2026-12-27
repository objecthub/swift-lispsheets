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
    /// The sizes that differ from the default, ordered by index
    private let sizes: [Item]

    private nonisolated struct Item: Hashable, Sendable {
      let index: Int
      let size: CGFloat
      /// The offset of the end of the column or row
      let end: CGFloat
    }

    init(count: Int, defaultSize: CGFloat, sizes: [Int: Double]) {
      self.count = count
      self.defaultSize = defaultSize
      var items: [Item] = []
      for (index, size) in sizes.sorted(by: { $0.key < $1.key }) where 0..<count ~= index {
        let start = Axis.offset(of: index, after: items.last, defaultSize)
        let size = max(0, CGFloat(size))
        items.append(Item(index: index, size: size, end: start + size))
      }
      self.sizes = items
    }

    private static func offset(of index: Int, after item: Item?, _ size: CGFloat) -> CGFloat {
      return (item?.end ?? 0) + CGFloat(index - (item?.index ?? -1) - 1) * size
    }

    /// The last item for which `predicate` holds, which must hold for the first items only
    private func last(where predicate: (Item) -> Bool) -> Item? {
      var (low, high) = (0, self.sizes.count)
      while low < high {
        let middle = (low + high) / 2
        if predicate(self.sizes[middle]) {
          low = middle + 1
        } else {
          high = middle
        }
      }
      return low == 0 ? nil : self.sizes[low - 1]
    }

    func offset(of index: Int) -> CGFloat {
      return Axis.offset(of: index, after: self.last { $0.index < index }, self.defaultSize)
    }

    func size(of index: Int) -> CGFloat {
      return self.offset(of: index + 1) - self.offset(of: index)
    }

    var length: CGFloat {
      return self.offset(of: self.count)
    }

    /// Returns the column or row at `offset`. Offsets outside of the sheet belong to the first
    /// or last one.
    func index(at offset: CGFloat) -> Int {
      let item = self.last { $0.end <= offset }
      let first = (item?.index ?? -1) + 1
      let next = Int(max(0, (offset - (item?.end ?? 0)) / self.defaultSize))
      // The next item is larger than the default if the calculated index is behind it
      let limit = self.sizes.first { $0.index >= first }?.index ?? self.count
      return min(first + next, limit, self.count - 1)
    }

    /// Returns the first column or row that starts at `offset` or after it.
    func firstIndex(startingAt offset: CGFloat) -> Int {
      let index = self.index(at: offset)
      return self.offset(of: index) < offset ? min(index + 1, self.count - 1) : index
    }

    /// Returns the columns or rows that are visible between two offsets.
    func indices(from start: CGFloat, to end: CGFloat) -> ClosedRange<Int> {
      let first = self.index(at: start)
      return first...max(first, self.index(at: end))
    }
  }

  static let defaultColumnWidth: CGFloat = 96
  static let defaultRowHeight: CGFloat = 24

  let columns: Axis
  let rows: Axis

  /// The grid has some empty columns and rows after the last used cell and after `selection`.
  init(_ sheet: WorkbookSheet, selection: CellPosition) {
    var last = selection
    for pos in sheet.cells.keys {
      last.column = max(last.column, pos.column)
      last.row = max(last.row, pos.row)
    }
    self.columns = Axis(count: min(max(26, last.column + 10), CellPosition.maxColumn + 1),
                        defaultSize: GridGeometry.defaultColumnWidth,
                        sizes: sheet.layout.columnWidths)
    self.rows = Axis(count: max(100, last.row + 50),
                     defaultSize: GridGeometry.defaultRowHeight,
                     sizes: sheet.layout.rowHeights)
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

  func position(at point: CGPoint) -> CellPosition {
    return CellPosition(column: self.columns.index(at: point.x), row: self.rows.index(at: point.y))
  }

  /// Returns where to scroll after a selection was changed, or nil if this is not needed. The end
  /// that the user has moved becomes visible.
  func scrollPoint(from old: GridSelection,
                   to new: GridSelection,
                   in visible: CGRect) -> CGPoint? {
    let pos = new.end != old.end ? new.end : new.active
    guard new.kind != .sheet, var point = self.scrollPoint(toShow: pos, in: visible) else {
      return nil
    }
    // All rows of a column are selected, so there is no need to go to one of them
    if new.kind == .columns {
      point.y = visible.minY
    } else if new.kind == .rows {
      point.x = visible.minX
    }
    return point == visible.origin ? nil : point
  }

  /// Returns where to scroll so that `pos` is visible, or nil if it is visible already.
  func scrollPoint(toShow pos: CellPosition, in visible: CGRect) -> CGPoint? {
    let frame = self.frame(of: pos)
    var point = visible.origin
    if frame.maxX > visible.maxX {
      point.x = frame.maxX - visible.width
    }
    if frame.maxY > visible.maxY {
      point.y = frame.maxY - visible.height
    }
    point.x = max(0, min(point.x, frame.minX))
    point.y = max(0, min(point.y, frame.minY))
    return visible.contains(frame) ? nil : point
  }
}

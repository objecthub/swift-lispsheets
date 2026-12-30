//
//  GridViewport.swift
//  LispSheets
//

import CoreGraphics

///
/// The visible part of a grid whose first columns and rows can be frozen: they stay where they are
/// while the other cells scroll. There are three kinds of coordinates: those of the sheet start at
/// cell A1 (see `GridGeometry`), those of the view at its top left corner, and those of the content
/// of the scroll view are the ones of the sheet for all cells that are not frozen.
///
nonisolated struct GridViewport: Hashable, Sendable {

  /// The parts into which the frozen columns and rows divide the grid
  nonisolated enum Part: Hashable, Sendable {
    /// The cells that scroll in both directions
    case cells
    /// The frozen rows without the frozen columns
    case rows
    /// The frozen columns without the frozen rows
    case columns
    /// The cells that never scroll
    case corner

    var hasFrozenColumns: Bool {
      return self == .columns || self == .corner
    }

    var hasFrozenRows: Bool {
      return self == .rows || self == .corner
    }
  }

  let geometry: GridGeometry

  /// What the scroll view shows, including what is below the frozen cells
  let visible: CGRect

  let frozenColumns: Int
  let frozenRows: Int

  /// The size of the frozen columns and rows
  let frozenSize: CGSize

  init(_ geometry: GridGeometry, visible: CGRect, frozenColumns: Int = 0, frozenRows: Int = 0) {
    self.geometry = geometry
    self.visible = visible
    self.frozenColumns = frozenColumns
    self.frozenRows = frozenRows
    self.frozenSize = CGSize(width: geometry.columns.offset(of: frozenColumns),
                             height: geometry.rows.offset(of: frozenRows))
  }

  // MARK: - Parts

  /// The parts of the frozen cells
  var frozenParts: [Part] {
    var parts: [Part] = []
    if self.frozenRows > 0 {
      parts.append(.rows)
    }
    if self.frozenColumns > 0 {
      parts.append(.columns)
    }
    if self.frozenRows > 0 && self.frozenColumns > 0 {
      parts.append(.corner)
    }
    return parts
  }

  /// All parts that have cells
  var parts: [Part] {
    return [.cells] + self.frozenParts
  }

  /// Returns the frame of a part in the view.
  func frame(of part: Part) -> CGRect {
    let (width, height) = (self.frozenSize.width, self.frozenSize.height)
    let x = part.hasFrozenColumns ? 0 : width
    let y = part.hasFrozenRows ? 0 : height
    return CGRect(x: x, y: y,
                  width: part.hasFrozenColumns ? width : max(0, self.visible.width - width),
                  height: part.hasFrozenRows ? height : max(0, self.visible.height - height))
  }

  /// Returns what a part shows, in coordinates of the sheet.
  func area(of part: Part) -> CGRect {
    return self.frame(of: part).offsetBy(dx: part.hasFrozenColumns ? 0 : self.visible.minX,
                                         dy: part.hasFrozenRows ? 0 : self.visible.minY)
  }

  /// Returns the visible part of a frame of the sheet, in coordinates of the scrolled content.
  func contentFrame(of frame: CGRect, in part: Part) -> CGRect {
    return frame.intersection(self.area(of: part))
      .offsetBy(dx: part.hasFrozenColumns ? self.visible.minX : 0,
                dy: part.hasFrozenRows ? self.visible.minY : 0)
  }

  /// The visible columns that scroll
  var scrollingColumns: ClosedRange<Int> {
    let area = self.area(of: .cells)
    return GridViewport.scrolling(self.geometry.columns, area.minX, area.maxX, self.frozenColumns)
  }

  /// The visible rows that scroll
  var scrollingRows: ClosedRange<Int> {
    let area = self.area(of: .cells)
    return GridViewport.scrolling(self.geometry.rows, area.minY, area.maxY, self.frozenRows)
  }

  /// If the user scrolls beyond the start, the frozen cells must not appear a second time.
  private static func scrolling(_ axis: GridGeometry.Axis,
                                _ start: CGFloat,
                                _ end: CGFloat,
                                _ frozen: Int) -> ClosedRange<Int> {
    let indices = axis.indices(from: start, to: end)
    let first = axis.firstVisible(from: max(indices.lowerBound, frozen))
    return first...max(first, indices.upperBound)
  }

  /// Returns the visible columns of a part. Some in between can be hidden, and of the frozen ones
  /// also the first and the last.
  func columns(of part: Part) -> ClosedRange<Int> {
    return part.hasFrozenColumns ? 0...(self.frozenColumns - 1) : self.scrollingColumns
  }

  /// Returns the visible rows of a part (see `columns(of:)`).
  func rows(of part: Part) -> ClosedRange<Int> {
    return part.hasFrozenRows ? 0...(self.frozenRows - 1) : self.scrollingRows
  }

  // MARK: - Positions

  /// The first column that is completely visible
  var firstColumn: Int {
    return self.frozenColumns > 0 ? self.geometry.columns.firstVisible(from: 0) :
      self.geometry.columns.firstIndex(startingAt: self.visible.minX)
  }

  /// The first row that is completely visible
  var firstRow: Int {
    return self.frozenRows > 0 ? self.geometry.rows.firstVisible(from: 0) :
      self.geometry.rows.firstIndex(startingAt: self.visible.minY)
  }

  /// Returns the point of the sheet that is visible at a point of the view.
  func point(at point: CGPoint) -> CGPoint {
    let x = point.x < self.frozenSize.width ? point.x :
      max(point.x + self.visible.minX, self.frozenSize.width)
    let y = point.y < self.frozenSize.height ? point.y :
      max(point.y + self.visible.minY, self.frozenSize.height)
    return CGPoint(x: x, y: y)
  }

  /// Returns the point of the sheet that is visible at a point of the scrolled content (see
  /// `position(atContent:)`).
  func point(atContent point: CGPoint) -> CGPoint {
    return self.point(at: CGPoint(x: point.x - self.visible.minX,
                                  y: point.y - self.visible.minY))
  }

  /// Returns the cell at a point of the view.
  func position(at point: CGPoint) -> CellPosition {
    return self.geometry.position(at: self.point(at: point))
  }

  /// Returns the cell that is visible at a point of the scrolled content. It can be a frozen one,
  /// which covers the content.
  func position(atContent point: CGPoint) -> CellPosition {
    return self.position(at: CGPoint(x: point.x - self.visible.minX,
                                     y: point.y - self.visible.minY))
  }

  // MARK: - Scrolling

  /// Returns the viewport after scrolling.
  func scrolled(to origin: CGPoint) -> GridViewport {
    return GridViewport(self.geometry, visible: CGRect(origin: origin, size: self.visible.size),
                        frozenColumns: self.frozenColumns, frozenRows: self.frozenRows)
  }

  /// Returns where to scroll after rows have got other heights, so that what is visible stays in
  /// place: the first row that was completely visible keeps its distance from the frozen rows.
  /// `old` are the rows before the change, of which `oldFrozen` were frozen. After inserting,
  /// deleting or hiding rows, the grid does not scroll.
  func origin(keepingRows old: GridGeometry.Axis, frozenRows oldFrozen: Int) -> CGPoint {
    let (rows, origin) = (self.geometry.rows, self.visible.origin)
    guard origin.y > 0, old != rows, old.count == rows.count, old.hidden == rows.hidden else {
      return origin
    }
    let start = origin.y + old.offset(of: oldFrozen)
    var row = old.firstIndex(startingAt: start)
    if old.offset(of: row) >= self.visible.maxY {
      // A single row fills the view
      row = old.index(at: start)
    }
    let distance = min(start - old.offset(of: row), rows.size(of: row))
    return CGPoint(x: origin.x,
                   y: max(0, rows.offset(of: row) + distance - self.frozenSize.height))
  }

  /// Returns where to scroll after a selection was changed, or nil if this is not needed. The end
  /// that the user has moved becomes visible.
  func scrollPoint(from old: GridSelection, to new: GridSelection) -> CGPoint? {
    let pos = new.end != old.end ? new.end : new.active
    let area = new.isSingleCell ? new.styleArea : StyleArea(pos)
    guard new.kind != .sheet, var point = self.scrollPoint(toShow: area) else {
      return nil
    }
    // All rows of a column are selected, so there is no need to go to one of them
    if new.kind == .columns {
      point.y = self.visible.minY
    } else if new.kind == .rows {
      point.x = self.visible.minX
    }
    return point == self.visible.origin ? nil : point
  }

  /// Returns where the visible part starts when `new` is selected instead of `old`. If nothing else
  /// was selected, the selection can stay outside of the view.
  func origin(selecting new: GridSelection, after old: GridSelection) -> CGPoint {
    return new == old ? self.visible.origin :
      self.scrollPoint(from: old, to: new) ?? self.visible.origin
  }

  /// Returns where to scroll so that `pos` is visible, or nil if it is visible already. Frozen
  /// columns and rows always are.
  func scrollPoint(toShow pos: CellPosition) -> CGPoint? {
    return self.scrollPoint(toShow: StyleArea(pos))
  }

  /// Returns where to scroll so that a cell, which can be a merged one, is visible. If it is larger
  /// than the view, its start becomes visible.
  private func scrollPoint(toShow area: StyleArea) -> CGPoint? {
    let frame = self.geometry.frame(of: area)
    var point = self.visible.origin
    if let columns = area.columns, columns.upperBound >= self.frozenColumns {
      point.x = GridViewport.scrollOffset(toShow: max(frame.minX, self.frozenSize.width),
                                          frame.maxX,
                                          in: self.visible.minX, self.visible.maxX,
                                          frozen: self.frozenSize.width)
    }
    if let rows = area.rows, rows.upperBound >= self.frozenRows {
      point.y = GridViewport.scrollOffset(toShow: max(frame.minY, self.frozenSize.height),
                                          frame.maxY,
                                          in: self.visible.minY, self.visible.maxY,
                                          frozen: self.frozenSize.height)
    }
    return point == self.visible.origin ? nil : point
  }

  /// Returns where to scroll after a jump to `selection`, or nil if all of it is visible already.
  /// It gets into the center, as far as the ends of the grid permit this.
  func scrollPoint(toCenter selection: GridSelection) -> CGPoint? {
    let frame = self.geometry.frame(of: selection)
    let size = self.geometry.size
    let x = selection.columns == nil ? nil :
      GridViewport.scrollOffset(toCenter: frame.minX, frame.maxX,
                                in: self.visible.minX, self.visible.maxX,
                                frozen: self.frozenSize.width)
    let y = selection.rows == nil ? nil :
      GridViewport.scrollOffset(toCenter: frame.minY, frame.maxY,
                                in: self.visible.minY, self.visible.maxY,
                                frozen: self.frozenSize.height)
    guard x?.isVisible == false || y?.isVisible == false else {
      return nil
    }
    // The grid can be smaller than before the jump, and then the old offset is behind its end
    let point = CGPoint(x: max(0, min(x?.offset ?? self.visible.minX,
                                      size.width - self.visible.width)),
                        y: max(0, min(y?.offset ?? self.visible.minY,
                                      size.height - self.visible.height)))
    return point == self.visible.origin ? nil : point
  }

  /// Returns the offset for which the cells between `start` and `end` are in the center of the ones
  /// that scroll, and whether they are visible without scrolling. If there is not enough room for
  /// all of them, the first ones are visible.
  private static func scrollOffset(toCenter start: CGFloat,
                                   _ end: CGFloat,
                                   in visibleStart: CGFloat,
                                   _ visibleEnd: CGFloat,
                                   frozen: CGFloat) -> (offset: CGFloat, isVisible: Bool) {
    guard end > frozen else {
      return (visibleStart, true)
    }
    let start = max(start, frozen)
    let room = visibleEnd - visibleStart - frozen
    let offset = start - frozen - max(0, (room - (end - start)) / 2)
    return (offset, start >= visibleStart + frozen && end <= visibleEnd)
  }

  private static func scrollOffset(toShow start: CGFloat,
                                   _ end: CGFloat,
                                   in visibleStart: CGFloat,
                                   _ visibleEnd: CGFloat,
                                   frozen: CGFloat) -> CGFloat {
    if start >= visibleStart + frozen && end <= visibleEnd {
      return visibleStart
    }
    let offset = end > visibleEnd ? end - (visibleEnd - visibleStart) : visibleStart
    return max(0, min(offset, start - frozen))
  }
}

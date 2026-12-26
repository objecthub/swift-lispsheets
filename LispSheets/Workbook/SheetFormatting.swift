//
//  SheetFormatting.swift
//  LispSheets
//

///
/// The cells whose style changes: a rectangle, whole columns, whole rows, or the whole sheet
///
nonisolated struct StyleArea: Hashable, Sendable {
  /// Nil for whole rows
  let columns: ClosedRange<Int>?
  /// Nil for whole columns
  let rows: ClosedRange<Int>?

  /// The number of cells; nil if whole columns or rows belong to the area
  var count: Int? {
    guard let columns = self.columns, let rows = self.rows else {
      return nil
    }
    return columns.count * rows.count
  }

  func contains(_ pos: CellPosition) -> Bool {
    return (self.columns?.contains(pos.column) ?? true) && (self.rows?.contains(pos.row) ?? true)
  }
}

///
/// Edges of the cells of an area
///
nonisolated struct BorderEdges: OptionSet, Hashable, Sendable {
  let rawValue: Int

  /// The edges around the area
  static let top = BorderEdges(rawValue: 1)
  static let left = BorderEdges(rawValue: 2)
  static let bottom = BorderEdges(rawValue: 4)
  static let right = BorderEdges(rawValue: 8)
  /// The edges between its rows
  static let horizontal = BorderEdges(rawValue: 16)
  /// The edges between its columns
  static let vertical = BorderEdges(rawValue: 32)

  static let outside: BorderEdges = [.top, .left, .bottom, .right]
  static let inside: BorderEdges = [.horizontal, .vertical]
  static let all: BorderEdges = [.outside, .inside]
}

nonisolated extension CellBorders {

  nonisolated enum Side: CaseIterable, Sendable {
    case top
    case left
    case bottom
    case right
  }

  subscript(side: Side) -> Edge? {
    get {
      switch side {
        case .top:
          return self.top
        case .left:
          return self.left
        case .bottom:
          return self.bottom
        case .right:
          return self.right
      }
    }
    set {
      switch side {
        case .top:
          self.top = newValue
        case .left:
          self.left = newValue
        case .bottom:
          self.bottom = newValue
        case .right:
          self.right = newValue
      }
    }
  }
}

nonisolated extension CellStyle {

  /// Returns the style with only those properties that `other` has, too. Borders are compared edge
  /// by edge.
  func restricted(to other: CellStyle) -> CellStyle {
    var style = self
    style.font = other.font == nil ? nil : self.font
    style.size = other.size == nil ? nil : self.size
    style.bold = other.bold == nil ? nil : self.bold
    style.italic = other.italic == nil ? nil : self.italic
    style.underline = other.underline == nil ? nil : self.underline
    style.strikethrough = other.strikethrough == nil ? nil : self.strikethrough
    style.color = other.color == nil ? nil : self.color
    style.background = other.background == nil ? nil : self.background
    style.align = other.align == nil ? nil : self.align
    style.valign = other.valign == nil ? nil : self.valign
    style.wrap = other.wrap == nil ? nil : self.wrap
    style.format = other.format == nil ? nil : self.format
    for side in CellBorders.Side.allCases where other.borders?[side] == nil {
      style.setBorder(nil, side)
    }
    return style
  }

  mutating func setBorder(_ edge: CellBorders.Edge?, _ side: CellBorders.Side) {
    var borders = self.borders ?? CellBorders()
    borders[side] = edge
    self.borders = borders == CellBorders() ? nil : borders
  }
}

// MARK: - Changing styles

///
/// The last change of a style wins, although the style of a row precedes that of a column, and the
/// style of a cell both. So changing a default also changes the more specific styles that would
/// hide the new one.
///
nonisolated extension WorkbookSheet {

  /// Changes the styles of the cells in `area`. For whole columns, whole rows and the whole sheet,
  /// this is their default style. `change` must do the same with every style.
  mutating func changeStyles(in area: StyleArea,
                             _ change: (inout CellStyle) throws -> Void) rethrows {
    switch (area.columns, area.rows) {
      case (.some(let columns), .some(let rows)):
        for row in rows {
          for column in columns {
            try self.changeStyle(at: CellPosition(column: column, row: row), change)
          }
        }
      case (.some(let columns), nil):
        try self.changeColumnStyles(columns) { style, _ in try change(&style) }
      case (nil, .some(let rows)):
        try self.changeRowStyles(rows) { style, _ in try change(&style) }
      case (nil, nil):
        try self.changeSheetStyle(change)
    }
  }

  private mutating func changeStyle(at pos: CellPosition,
                                    _ change: (inout CellStyle) throws -> Void) rethrows {
    var cell = self.cells[pos] ?? Cell()
    var style = cell.style ?? CellStyle()
    try change(&style)
    cell.style = style.isEmpty ? nil : style
    self.cells[pos] = cell.isEmpty ? nil : cell
  }

  /// `change` gets the index of the column, too.
  private mutating func changeColumnStyles(
    _ columns: ClosedRange<Int>,
    _ change: (inout CellStyle, Int) throws -> Void
  ) rethrows {
    for column in columns {
      var style = self.styles.columns[column] ?? CellStyle()
      try change(&style, column)
      self.styles.columns[column] = style.isEmpty ? nil : style
    }
    try self.changeOwnStyles(in: StyleArea(columns: columns, rows: nil)) { style, pos in
      try change(&style, pos.column)
    }
    // Where a row has the property as well, the cell needs a style of its own
    for column in columns where !self.styles.rows.isEmpty {
      var new = CellStyle()
      try change(&new, column)
      for (row, style) in self.styles.rows {
        let hidden = new.restricted(to: style)
        if !hidden.isEmpty {
          self.changeStyle(at: CellPosition(column: column, row: row)) { $0.merge(hidden) }
        }
      }
    }
  }

  /// `change` gets the index of the row, too.
  private mutating func changeRowStyles(
    _ rows: ClosedRange<Int>,
    _ change: (inout CellStyle, Int) throws -> Void
  ) rethrows {
    for row in rows {
      var style = self.styles.rows[row] ?? CellStyle()
      try change(&style, row)
      self.styles.rows[row] = style.isEmpty ? nil : style
    }
    try self.changeOwnStyles(in: StyleArea(columns: nil, rows: rows)) { style, pos in
      try change(&style, pos.row)
    }
  }

  private mutating func changeSheetStyle(_ change: (inout CellStyle) throws -> Void) rethrows {
    try change(&self.styles.sheet)
    for (column, style) in self.styles.columns {
      let new = try WorkbookSheet.changed(style, change)
      self.styles.columns[column] = new.isEmpty ? nil : new
    }
    for (row, style) in self.styles.rows {
      let new = try WorkbookSheet.changed(style, change)
      self.styles.rows[row] = new.isEmpty ? nil : new
    }
    try self.changeOwnStyles(in: StyleArea(columns: nil, rows: nil)) { style, _ in
      try change(&style)
    }
  }

  /// Changes only those properties that cells have themselves. They get the others from the changed
  /// default.
  private mutating func changeOwnStyles(
    in area: StyleArea,
    _ change: (inout CellStyle, CellPosition) throws -> Void
  ) rethrows {
    for (pos, style) in self.ownStyles(in: area) {
      let new = try WorkbookSheet.changed(style) { try change(&$0, pos) }
      self.changeStyle(at: pos) { $0 = new }
    }
  }

  /// Returns `style` after a change, without the properties that it did not have before.
  private static func changed(_ style: CellStyle,
                              _ change: (inout CellStyle) throws -> Void) rethrows -> CellStyle {
    var new = style
    try change(&new)
    return new.restricted(to: style)
  }

  /// Returns the cells in `area` that have a style themselves.
  private func ownStyles(in area: StyleArea) -> [(CellPosition, CellStyle)] {
    func ownStyle(_ pos: CellPosition, _ cell: Cell?) -> (CellPosition, CellStyle)? {
      return cell?.style.flatMap { $0.isEmpty ? nil : (pos, $0) }
    }
    if let columns = area.columns, let rows = area.rows,
       columns.count * rows.count < self.cells.count {
      return rows.flatMap { row in
        columns.compactMap { column in
          let pos = CellPosition(column: column, row: row)
          return ownStyle(pos, self.cells[pos])
        }
      }
    }
    return self.cells.compactMap { pos, cell in
      area.contains(pos) ? ownStyle(pos, cell) : nil
    }
  }

  // MARK: - Borders

  /// Sets borders of the cells in `area`, or removes them if `edge` is nil. Whole columns and rows
  /// have no edges at their ends.
  ///
  /// Two cells share an edge. If both are in the area, only the left or upper one gets the border,
  /// so that it is not drawn twice. Removing a border also removes that of the other cell, even if
  /// it is outside of the area.
  mutating func setBorders(_ edges: BorderEdges,
                           _ edge: CellBorders.Edge?,
                           in area: StyleArea,
                           workbookStyle: CellStyle) {
    switch (area.columns, area.rows) {
      case (.some(let columns), .some(let rows)):
        for row in rows {
          for column in columns {
            let pos = CellPosition(column: column, row: row)
            for side in CellBorders.Side.allCases {
              switch WorkbookSheet.border(side, of: pos, area, edges, edge) {
                case nil:
                  break
                case .some(.some(let edge)):
                  self.changeStyle(at: pos) { $0.setBorder(edge, side) }
                case .some(nil):
                  self.removeBorder(side, at: pos, workbookStyle)
              }
            }
          }
        }
        guard edge == nil else {
          return
        }
        for column in columns {
          if edges.contains(.top) && rows.lowerBound > 0 {
            self.removeBorder(.bottom, at: CellPosition(column: column, row: rows.lowerBound - 1),
                              workbookStyle)
          }
          if edges.contains(.bottom) {
            self.removeBorder(.top, at: CellPosition(column: column, row: rows.upperBound + 1),
                              workbookStyle)
          }
        }
        for row in rows {
          if edges.contains(.left) && columns.lowerBound > 0 {
            self.removeBorder(.right, at: CellPosition(column: columns.lowerBound - 1, row: row),
                              workbookStyle)
          }
          if edges.contains(.right) && columns.upperBound < CellPosition.maxColumn {
            self.removeBorder(.left, at: CellPosition(column: columns.upperBound + 1, row: row),
                              workbookStyle)
          }
        }
      case (.some(let columns), nil):
        let defaults = [workbookStyle, self.styles.sheet] + self.styles.rows.values
        self.changeColumnStyles(columns) { style, column in
          let pos = CellPosition(column: column, row: 0)
          WorkbookSheet.setBorders(&style, of: pos, area, edges, edge, defaults)
        }
        if edge == nil && edges.contains(.left) && columns.lowerBound > 0 {
          let column = columns.lowerBound - 1
          self.changeColumnStyles(column...column) { style, _ in
            style.setBorder(WorkbookSheet.removedBorder(.right, defaults), .right)
          }
        }
        if edge == nil && edges.contains(.right) && columns.upperBound < CellPosition.maxColumn {
          let column = columns.upperBound + 1
          self.changeColumnStyles(column...column) { style, _ in
            style.setBorder(WorkbookSheet.removedBorder(.left, defaults), .left)
          }
        }
      case (nil, .some(let rows)):
        let defaults = [workbookStyle, self.styles.sheet] + self.styles.columns.values
        self.changeRowStyles(rows) { style, row in
          let pos = CellPosition(column: 0, row: row)
          WorkbookSheet.setBorders(&style, of: pos, area, edges, edge, defaults)
        }
        if edge == nil && edges.contains(.top) && rows.lowerBound > 0 {
          let row = rows.lowerBound - 1
          self.changeRowStyles(row...row) { style, _ in
            style.setBorder(WorkbookSheet.removedBorder(.bottom, defaults), .bottom)
          }
        }
        if edge == nil && edges.contains(.bottom) {
          let row = rows.upperBound + 1
          self.changeRowStyles(row...row) { style, _ in
            style.setBorder(WorkbookSheet.removedBorder(.top, defaults), .top)
          }
        }
      case (nil, nil):
        self.changeSheetStyle { style in
          let pos = CellPosition(column: 0, row: 0)
          WorkbookSheet.setBorders(&style, of: pos, area, edges, edge, [workbookStyle])
        }
    }
  }

  /// Returns the new border of a cell at one side: nil if it does not change, and nil in an
  /// optional if it is removed.
  private static func border(_ side: CellBorders.Side,
                             of pos: CellPosition,
                             _ area: StyleArea,
                             _ edges: BorderEdges,
                             _ edge: CellBorders.Edge?) -> CellBorders.Edge?? {
    let outer: BorderEdges
    let isOuter: Bool
    switch side {
      case .top:
        (outer, isOuter) = (.top, pos.row == area.rows?.lowerBound)
      case .left:
        (outer, isOuter) = (.left, pos.column == area.columns?.lowerBound)
      case .bottom:
        (outer, isOuter) = (.bottom, pos.row == area.rows?.upperBound)
      case .right:
        (outer, isOuter) = (.right, pos.column == area.columns?.upperBound)
    }
    if isOuter {
      return edges.contains(outer) ? .some(edge) : nil
    }
    let isHorizontal = side == .top || side == .bottom
    guard edges.contains(isHorizontal ? .horizontal : .vertical) else {
      return nil
    }
    return .some(side == .top || side == .left ? nil : edge)
  }

  /// Sets the borders in the default style of a column, a row or the sheet. `defaults` are the
  /// styles whose borders could be visible instead of a removed one.
  private static func setBorders(_ style: inout CellStyle,
                                 of pos: CellPosition,
                                 _ area: StyleArea,
                                 _ edges: BorderEdges,
                                 _ edge: CellBorders.Edge?,
                                 _ defaults: [CellStyle]) {
    for side in CellBorders.Side.allCases {
      if let border = WorkbookSheet.border(side, of: pos, area, edges, edge) {
        style.setBorder(border ?? WorkbookSheet.removedBorder(side, defaults), side)
      }
    }
  }

  /// Returns what a removed border has to be replaced with: a border without width if it would
  /// otherwise come from one of the `defaults`.
  private static func removedBorder(_ side: CellBorders.Side,
                                    _ defaults: [CellStyle]) -> CellBorders.Edge? {
    let isVisible = defaults.contains { ($0.borders?[side]?.width ?? 0) > 0 }
    return isVisible ? CellBorders.Edge(width: 0) : nil
  }

  private mutating func removeBorder(_ side: CellBorders.Side,
                                     at pos: CellPosition,
                                     _ workbookStyle: CellStyle) {
    let edges = [self.styles.rows[pos.row], self.styles.columns[pos.column], self.styles.sheet,
                 workbookStyle].compactMap { $0?.borders?[side] }
    // The first one is the default that the cell would show
    let isVisible = (edges.first?.width ?? 0) > 0
    if isVisible || self.cells[pos]?.style?.borders?[side] != nil {
      self.changeStyle(at: pos) {
        $0.setBorder(isVisible ? CellBorders.Edge(width: 0) : nil, side)
      }
    }
  }

  // MARK: - Reading styles

  /// Returns the different ways in which the cells in `area` look, including the defaults.
  func effectiveStyles(in area: StyleArea, workbookStyle: CellStyle) -> Set<CellStyle> {
    let columns = WorkbookSheet.counts(self.styles.columns, in: area.columns)
    let rows = WorkbookSheet.counts(self.styles.rows, in: area.rows)
    var result: Set<CellStyle> = []
    var seen: Set<[CellStyle?]> = []
    func add(_ styles: [CellStyle?]) {
      if seen.insert(styles).inserted {
        var style = workbookStyle
        style.merge(self.styles.sheet)
        for case .some(let other) in styles {
          style.merge(other)
        }
        result.insert(style)
      }
    }
    // The number of cells with a style of their own, by the defaults of their column and row
    var own: [[CellStyle?]: Int] = [:]
    for (pos, style) in self.ownStyles(in: area) {
      let defaults = [self.styles.columns[pos.column], self.styles.rows[pos.row]]
      own[defaults, default: 0] += 1
      add(defaults + [style])
    }
    for (column, columnCount) in columns {
      for (row, rowCount) in rows where own[[column, row]] ?? 0 < columnCount * rowCount {
        add([column, row])
      }
    }
    return result
  }

  /// Returns how many columns or rows have each of the default styles.
  private static func counts(_ styles: [Int: CellStyle],
                             in indices: ClosedRange<Int>?) -> [CellStyle?: Int] {
    var counts: [CellStyle?: Int] = [:]
    // Without limits, there are more columns or rows than styles
    var rest = indices?.count ?? 1 << 30
    for (index, style) in styles where indices?.contains(index) ?? true {
      counts[.some(style), default: 0] += 1
      rest -= 1
    }
    if rest > 0 {
      counts[CellStyle?.none] = rest
    }
    return counts
  }
}

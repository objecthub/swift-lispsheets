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

    /// The side at which the neighbor has the same edge
    var opposite: Side {
      switch self {
        case .top:
          return .bottom
        case .left:
          return .right
        case .bottom:
          return .top
        case .right:
          return .left
      }
    }
  }

  /// Makes two opposite sides equal if only one of them was changed. In the default style of a
  /// column, for example, the lower edge of each cell is the upper one of the next.
  mutating func align(_ side: Side, since old: CellBorders?) {
    let (hasChanged, hasOppositeChanged) = (self[side] != old?[side],
                                            self[side.opposite] != old?[side.opposite])
    if hasChanged && !hasOppositeChanged {
      self[side.opposite] = self[side]
    } else if hasOppositeChanged && !hasChanged {
      self[side] = self[side.opposite]
    }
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

nonisolated extension CellPosition {

  /// Returns the next cell at one side; nil at the end of the sheet
  func neighbor(at side: CellBorders.Side) -> CellPosition? {
    switch side {
      case .top:
        return self.row > 0 ? CellPosition(column: self.column, row: self.row - 1) : nil
      case .left:
        return self.column > 0 ? CellPosition(column: self.column - 1, row: self.row) : nil
      case .bottom:
        return CellPosition(column: self.column, row: self.row + 1)
      case .right:
        return self.column < CellPosition.maxColumn ?
          CellPosition(column: self.column + 1, row: self.row) : nil
    }
  }
}

nonisolated extension CellStyle {

  /// Returns the style with only those properties that `other` has, too. Borders are compared edge
  /// by edge.
  func restricted(to other: CellStyle) -> CellStyle {
    var style = self
    style.remove(StyleProperties.all.subtracting(other.ownProperties))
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
/// Two neighbors share an edge. So changing the border at one side of it also changes the other.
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

  /// Changes the style of a cell. Its neighbors get changed borders, too.
  mutating func changeStyle(at pos: CellPosition,
                            _ change: (inout CellStyle) throws -> Void) rethrows {
    let old = self.cells[pos]?.style?.borders
    var style = self.cells[pos]?.style ?? CellStyle()
    try change(&style)
    self.setStyle(style, at: pos)
    guard style.borders != old else {
      return
    }
    for side in CellBorders.Side.allCases where style.borders?[side] != old?[side] {
      if let neighbor = pos.neighbor(at: side) {
        var other = self.cells[neighbor]?.style ?? CellStyle()
        other.setBorder(style.borders?[side], side.opposite)
        self.setStyle(other, at: neighbor)
      }
    }
  }

  mutating func setStyle(_ style: CellStyle, at pos: CellPosition) {
    var cell = self.cells[pos] ?? Cell()
    cell.style = style.isEmpty ? nil : style
    self.cells[pos] = cell.isEmpty ? nil : cell
  }

  /// `change` gets the index of the column, too. If `sharesBorders` is true, the neighbors of the
  /// columns get changed borders.
  private mutating func changeColumnStyles(
    _ columns: ClosedRange<Int>,
    sharesBorders: Bool = true,
    _ change: (inout CellStyle, Int) throws -> Void
  ) rethrows {
    for column in columns {
      let old = self.styles.columns[column] ?? CellStyle()
      var style = old
      try WorkbookSheet.change(&style, aligning: [.top]) { try change(&$0, column) }
      self.styles.columns[column] = style.isEmpty ? nil : style
      if sharesBorders {
        for side in [CellBorders.Side.left, .right]
            where style.borders?[side] != old.borders?[side] {
          self.setColumnBorder(style.borders?[side], side.opposite,
                               of: side == .left ? column - 1 : column + 1)
        }
      }
    }
    try self.changeOwnStyles(in: StyleArea(columns: columns, rows: nil)) { style, pos in
      try WorkbookSheet.change(&style, aligning: [.top]) { try change(&$0, pos.column) }
    }
    // Where a row has the property as well, the cell needs a style of its own
    for column in columns where !self.styles.rows.isEmpty {
      var new = CellStyle()
      try WorkbookSheet.change(&new, aligning: [.top]) { try change(&$0, column) }
      for (row, style) in self.styles.rows {
        let hidden = new.restricted(to: style)
        if !hidden.isEmpty {
          self.changeStyle(at: CellPosition(column: column, row: row)) { $0.merge(hidden) }
        }
      }
    }
  }

  /// `change` gets the index of the row, too. If `sharesBorders` is true, the neighbors of the rows
  /// get changed borders.
  private mutating func changeRowStyles(
    _ rows: ClosedRange<Int>,
    sharesBorders: Bool = true,
    _ change: (inout CellStyle, Int) throws -> Void
  ) rethrows {
    for row in rows {
      let old = self.styles.rows[row] ?? CellStyle()
      var style = old
      try WorkbookSheet.change(&style, aligning: [.left]) { try change(&$0, row) }
      self.styles.rows[row] = style.isEmpty ? nil : style
      if sharesBorders {
        for side in [CellBorders.Side.top, .bottom]
            where style.borders?[side] != old.borders?[side] {
          self.setRowBorder(style.borders?[side], side.opposite,
                            of: side == .top ? row - 1 : row + 1)
        }
      }
    }
    try self.changeOwnStyles(in: StyleArea(columns: nil, rows: rows)) { style, pos in
      try WorkbookSheet.change(&style, aligning: [.left]) { try change(&$0, pos.row) }
    }
  }

  private mutating func changeSheetStyle(_ change: (inout CellStyle) throws -> Void) rethrows {
    try WorkbookSheet.change(&self.styles.sheet, aligning: [.top, .left], change)
    for (column, style) in self.styles.columns {
      let new = try WorkbookSheet.changed(style) {
        try WorkbookSheet.change(&$0, aligning: [.top, .left], change)
      }
      self.styles.columns[column] = new.isEmpty ? nil : new
    }
    for (row, style) in self.styles.rows {
      let new = try WorkbookSheet.changed(style) {
        try WorkbookSheet.change(&$0, aligning: [.top, .left], change)
      }
      self.styles.rows[row] = new.isEmpty ? nil : new
    }
    try self.changeOwnStyles(in: StyleArea(columns: nil, rows: nil)) { style, _ in
      try WorkbookSheet.change(&style, aligning: [.top, .left], change)
    }
  }

  /// Changes a style for cells that are neighbors, so that `sides` and the opposite ones are the
  /// same edges.
  private static func change(_ style: inout CellStyle,
                             aligning sides: [CellBorders.Side],
                             _ change: (inout CellStyle) throws -> Void) rethrows {
    let old = style.borders
    try change(&style)
    if style.borders != old {
      var borders = style.borders ?? CellBorders()
      for side in sides {
        borders.align(side, since: old)
      }
      style.borders = borders == CellBorders() ? nil : borders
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

  // MARK: - Resetting styles

  /// Makes `properties` of the cells in `area` automatic, also if their defaults have others.
  mutating func resetStyles(_ properties: StyleProperties,
                            in area: StyleArea,
                            workbookStyle: CellStyle) {
    var shared = workbookStyle
    shared.merge(self.styles.sheet)
    switch (area.columns, area.rows) {
      case (.some(let columns), .some(let rows)):
        for column in columns {
          for row in rows {
            self.resetStyle(properties, at: CellPosition(column: column, row: row), shared)
          }
        }
      case (.some(let columns), nil):
        for column in columns {
          var style = self.styles.columns[column] ?? CellStyle()
          style.reset(properties, over: shared.visibleProperties)
          self.styles.columns[column] = style.isEmpty ? nil : style
        }
        self.resetOwnStyles(properties, in: area, shared)
        // The styles of rows precede those of columns
        for (row, style) in self.styles.rows
            where !style.visibleProperties.isDisjoint(with: properties) {
          for column in columns {
            self.resetStyle(properties, at: CellPosition(column: column, row: row), shared)
          }
        }
      case (nil, .some(let rows)):
        let defaults = self.styles.columns.values.reduce(shared.visibleProperties) {
          $0.union($1.visibleProperties)
        }
        for row in rows {
          var style = self.styles.rows[row] ?? CellStyle()
          style.reset(properties, over: defaults)
          self.styles.rows[row] = style.isEmpty ? nil : style
        }
        self.resetOwnStyles(properties, in: area, shared)
      case (nil, nil):
        self.styles.sheet.reset(properties, over: workbookStyle.visibleProperties)
        for (column, style) in self.styles.columns {
          var style = style
          style.remove(properties)
          self.styles.columns[column] = style.isEmpty ? nil : style
        }
        for (row, style) in self.styles.rows {
          var style = style
          style.remove(properties)
          self.styles.rows[row] = style.isEmpty ? nil : style
        }
        for (pos, style) in self.ownStyles(in: area) {
          var style = style
          style.remove(properties)
          self.setStyle(style, at: pos)
        }
    }
  }

  /// Makes the cells in `area` look as if they never had a style. Their neighbors lose the shared
  /// borders, too.
  mutating func clearStyles(in area: StyleArea, workbookStyle: CellStyle) {
    self.changeStyles(in: area) { $0 = CellStyle() }
    self.resetStyles(.all, in: area, workbookStyle: workbookStyle)
    self.setBorders(.all, nil, in: area, workbookStyle: workbookStyle)
  }

  /// `shared` is the default style of all cells in the sheet.
  private mutating func resetStyle(_ properties: StyleProperties,
                                   at pos: CellPosition,
                                   _ shared: CellStyle) {
    var defaults = shared
    for case .some(let style) in [self.styles.columns[pos.column], self.styles.rows[pos.row]] {
      defaults.merge(style)
    }
    var style = self.cells[pos]?.style ?? CellStyle()
    style.reset(properties, over: defaults.visibleProperties)
    self.setStyle(style, at: pos)
  }

  /// Resets the cells that have one of the properties themselves.
  private mutating func resetOwnStyles(_ properties: StyleProperties,
                                       in area: StyleArea,
                                       _ shared: CellStyle) {
    for (pos, style) in self.ownStyles(in: area)
        where !style.ownProperties.isDisjoint(with: properties) {
      self.resetStyle(properties, at: pos, shared)
    }
  }

  // MARK: - Borders

  /// Sets borders of the cells in `area`, or removes them if `edge` is nil. The cells next to the
  /// area share some of the edges, so they change, too. Whole columns and rows have no edges at
  /// their ends.
  mutating func setBorders(_ edges: BorderEdges,
                           _ edge: CellBorders.Edge?,
                           in area: StyleArea,
                           workbookStyle: CellStyle) {
    // The default styles that a removed border must not make visible
    let shared = [workbookStyle, self.styles.sheet]
    switch (area.columns, area.rows) {
      case (.some(let columns), .some(let rows)):
        for row in rows {
          for column in columns {
            let pos = CellPosition(column: column, row: row)
            for side in CellBorders.Side.allCases
                where edges.contains(WorkbookSheet.edge(side, of: pos, area)) {
              self.setBorder(edge, side, at: pos, workbookStyle)
            }
          }
        }
      case (.some(let columns), nil):
        let defaults = shared + self.styles.rows.values
        self.changeColumnStyles(columns, sharesBorders: false) { style, column in
          let pos = CellPosition(column: column, row: 0)
          WorkbookSheet.setBorders(&style, of: pos, area, edges, edge, defaults)
        }
        if edges.contains(.left) {
          self.setColumnBorder(edge ?? WorkbookSheet.removedBorder(.right, defaults), .right,
                               of: columns.lowerBound - 1)
        }
        if edges.contains(.right) {
          self.setColumnBorder(edge ?? WorkbookSheet.removedBorder(.left, defaults), .left,
                               of: columns.upperBound + 1)
        }
      case (nil, .some(let rows)):
        let defaults = shared + self.styles.columns.values
        self.changeRowStyles(rows, sharesBorders: false) { style, row in
          let pos = CellPosition(column: 0, row: row)
          WorkbookSheet.setBorders(&style, of: pos, area, edges, edge, defaults)
        }
        if edges.contains(.top) {
          self.setRowBorder(edge ?? WorkbookSheet.removedBorder(.bottom, defaults), .bottom,
                            of: rows.lowerBound - 1)
        }
        if edges.contains(.bottom) {
          self.setRowBorder(edge ?? WorkbookSheet.removedBorder(.top, defaults), .top,
                            of: rows.upperBound + 1)
        }
      case (nil, nil):
        self.changeSheetStyle { style in
          let pos = CellPosition(column: 0, row: 0)
          WorkbookSheet.setBorders(&style, of: pos, area, edges, edge, [workbookStyle])
        }
    }
  }

  /// Which edge of `area` is at one side of a cell in it?
  private static func edge(_ side: CellBorders.Side,
                           of pos: CellPosition,
                           _ area: StyleArea) -> BorderEdges {
    switch side {
      case .top:
        return pos.row == area.rows?.lowerBound ? .top : .horizontal
      case .left:
        return pos.column == area.columns?.lowerBound ? .left : .vertical
      case .bottom:
        return pos.row == area.rows?.upperBound ? .bottom : .horizontal
      case .right:
        return pos.column == area.columns?.upperBound ? .right : .vertical
    }
  }

  /// Sets the borders in the default style of a column, a row or the sheet. `defaults` are the
  /// styles whose borders could be visible instead of a removed one.
  private static func setBorders(_ style: inout CellStyle,
                                 of pos: CellPosition,
                                 _ area: StyleArea,
                                 _ edges: BorderEdges,
                                 _ edge: CellBorders.Edge?,
                                 _ defaults: [CellStyle]) {
    for side in CellBorders.Side.allCases
        where edges.contains(WorkbookSheet.edge(side, of: pos, area)) {
      style.setBorder(edge ?? WorkbookSheet.removedBorder(side, defaults), side)
    }
  }

  /// Returns what a removed border has to be replaced with: a border without width if it would
  /// otherwise come from one of the `defaults`, of the cell or of its neighbor.
  private static func removedBorder(_ side: CellBorders.Side,
                                    _ defaults: [CellStyle]) -> CellBorders.Edge? {
    let isVisible = defaults.contains {
      ($0.borders?[side]?.width ?? 0) > 0 || ($0.borders?[side.opposite]?.width ?? 0) > 0
    }
    return isVisible ? CellBorders.Edge(width: 0) : nil
  }

  private mutating func setColumnBorder(_ edge: CellBorders.Edge?,
                                        _ side: CellBorders.Side,
                                        of column: Int) {
    if 0...CellPosition.maxColumn ~= column {
      self.changeColumnStyles(column...column, sharesBorders: false) { style, _ in
        style.setBorder(edge, side)
      }
    }
  }

  private mutating func setRowBorder(_ edge: CellBorders.Edge?,
                                     _ side: CellBorders.Side,
                                     of row: Int) {
    if row >= 0 {
      self.changeRowStyles(row...row, sharesBorders: false) { style, _ in
        style.setBorder(edge, side)
      }
    }
  }

  /// Replaces the default styles of all columns, of which only those in `columns` change (nil means
  /// all). The columns next to them get changed borders.
  mutating func setColumnStyles(_ styles: [Int: CellStyle], in columns: ClosedRange<Int>?) {
    let old = self.styles.columns
    self.styles.columns = styles
    if let columns {
      let left = styles[columns.lowerBound]?.borders?.left
      if left != old[columns.lowerBound]?.borders?.left {
        self.setColumnBorder(left, .right, of: columns.lowerBound - 1)
      }
      let right = styles[columns.upperBound]?.borders?.right
      if right != old[columns.upperBound]?.borders?.right {
        self.setColumnBorder(right, .left, of: columns.upperBound + 1)
      }
    }
  }

  /// Replaces the default styles of all rows, like `setColumnStyles`.
  mutating func setRowStyles(_ styles: [Int: CellStyle], in rows: ClosedRange<Int>?) {
    let old = self.styles.rows
    self.styles.rows = styles
    if let rows {
      let top = styles[rows.lowerBound]?.borders?.top
      if top != old[rows.lowerBound]?.borders?.top {
        self.setRowBorder(top, .bottom, of: rows.lowerBound - 1)
      }
      let bottom = styles[rows.upperBound]?.borders?.bottom
      if bottom != old[rows.upperBound]?.borders?.bottom {
        self.setRowBorder(bottom, .top, of: rows.upperBound + 1)
      }
    }
  }

  /// Sets the border between a cell and its neighbor, or removes it if `edge` is nil.
  mutating func setBorder(_ edge: CellBorders.Edge?,
                          _ side: CellBorders.Side,
                          at pos: CellPosition,
                          _ workbookStyle: CellStyle) {
    let cells = [(pos, side)] + (pos.neighbor(at: side).map { [($0, side.opposite)] } ?? [])
    let isDefault = cells.contains { pos, side in
      (self.defaultBorder(side, at: pos, workbookStyle)?.width ?? 0) > 0
    }
    let new = edge ?? (isDefault ? CellBorders.Edge(width: 0) : nil)
    for (pos, side) in cells {
      var style = self.cells[pos]?.style ?? CellStyle()
      style.setBorder(new, side)
      self.setStyle(style, at: pos)
    }
  }

  /// Returns the border that a cell has if its own style has none.
  private func defaultBorder(_ side: CellBorders.Side,
                             at pos: CellPosition,
                             _ workbookStyle: CellStyle) -> CellBorders.Edge? {
    return self.styles.rows[pos.row]?.borders?[side] ??
      self.styles.columns[pos.column]?.borders?[side] ??
      self.styles.sheet.borders?[side] ?? workbookStyle.borders?[side]
  }

  /// Returns the border at one side of a cell, or nil if there is none. The neighbor returns the
  /// same for this edge. If the styles of both cells differ, which can only come from their
  /// defaults, this is the wider border.
  func border(_ side: CellBorders.Side,
              at pos: CellPosition,
              workbookStyle: CellStyle) -> CellBorders.Edge? {
    func edge(_ side: CellBorders.Side, _ pos: CellPosition) -> CellBorders.Edge? {
      return self.cells[pos]?.style?.borders?[side] ?? self.defaultBorder(side, at: pos,
                                                                          workbookStyle)
    }
    var edges = [edge(side, pos), pos.neighbor(at: side).flatMap { edge(side.opposite, $0) }]
    if side == .top || side == .left {
      // Both cells have to look at the edges in the same order
      edges.reverse()
    }
    let first = edges[0]
    let widest = (edges[1]?.width ?? 0) > (first?.width ?? 0) ? edges[1] : first
    return (widest?.width ?? 0) > 0 ? widest : nil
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
        style.automatic = []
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

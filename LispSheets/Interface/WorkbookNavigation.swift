//
//  WorkbookNavigation.swift
//  LispSheets
//

import Foundation

///
/// A part of a workbook that the main view can show
///
nonisolated enum WorkbookItem: Hashable, Sendable {
  case sheet(SheetID)
  case table(TableID, SheetID)
  /// A sheet as one of its views shows it
  case view(ViewID, SheetID)
  /// An initializer, a program or a library
  case code(WorkbookBundle.Part)
  /// An asset with text, by its identity (see `AssetNode`)
  case asset(String)

  var isSheet: Bool {
    return self.shownSheet != nil
  }

  /// The sheet whose cells the item shows, with all rows or through a view
  var shownSheet: SheetID? {
    switch self {
      case .sheet(let id), .view(_, let id):
        return id
      case .table, .code, .asset:
        return nil
    }
  }

  /// The view through which the item shows a sheet; nil if it shows all rows
  var viewID: ViewID? {
    if case .view(let id, _) = self {
      return id
    }
    return nil
  }

  var assetID: String? {
    if case .asset(let id) = self {
      return id
    }
    return nil
  }

  /// The sheet to which the item belongs, or nil if it belongs to the workbook
  var sheet: SheetID? {
    switch self {
      case .sheet(let id), .table(_, let id), .view(_, let id), .code(.sheetInitializer(let id)):
        return id
      case .code, .asset:
        return nil
    }
  }
}

///
/// What the main view shows, and what it has shown before
///
nonisolated struct WorkbookNavigation: Equatable {

  /// The number of items that are remembered in each direction
  private static let maxCount = 100

  /// What the user has opened last. The workbook may not contain it any more.
  private(set) var item: WorkbookItem? = nil

  /// The sheet of the visible item, or of the last one that belonged to a sheet. Commands and
  /// expressions of the console run in this sheet.
  private(set) var sheet: SheetID? = nil

  private var previous: [WorkbookItem] = []
  private var next: [WorkbookItem] = []

  /// Shows `item` instead of `current`, which is visible now. This is not always `self.item`, since
  /// a workbook starts with its first sheet, and the user can delete what is visible.
  mutating func open(_ item: WorkbookItem, from current: WorkbookItem?) {
    if let current, current != item {
      self.previous.append(current)
      self.previous.removeFirst(max(0, self.previous.count - WorkbookNavigation.maxCount))
      self.next = []
    }
    self.show(item)
  }

  func canGoBack(from current: WorkbookItem?, in workbook: Workbook) -> Bool {
    return self.previous.contains { $0 != current && workbook.contains($0) }
  }

  func canGoForward(from current: WorkbookItem?, in workbook: Workbook) -> Bool {
    return self.next.contains { $0 != current && workbook.contains($0) }
  }

  /// Shows what was visible before. Items that were deleted are left out.
  mutating func goBack(from current: WorkbookItem?, in workbook: Workbook) {
    if let item = WorkbookNavigation.pop(&self.previous, current, workbook) {
      if let current {
        self.next.append(current)
      }
      self.show(item)
    }
  }

  mutating func goForward(from current: WorkbookItem?, in workbook: Workbook) {
    if let item = WorkbookNavigation.pop(&self.next, current, workbook) {
      if let current {
        self.previous.append(current)
      }
      self.show(item)
    }
  }

  private static func pop(_ items: inout [WorkbookItem],
                          _ current: WorkbookItem?,
                          _ workbook: Workbook) -> WorkbookItem? {
    while let item = items.popLast() {
      if item != current && workbook.contains(item) {
        return item
      }
    }
    return nil
  }

  private mutating func show(_ item: WorkbookItem) {
    self.item = item
    self.sheet = item.sheet ?? self.sheet
  }
}

nonisolated extension Workbook {

  /// The items among which the user can move `item`, in their order. Nil if it has a fixed place,
  /// like the initializers.
  func siblings(of item: WorkbookItem) -> [WorkbookItem]? {
    let siblings: [WorkbookItem]
    switch item {
      case .sheet:
        siblings = self.sheets.map { .sheet($0.id) }
      case .table(_, let sheet):
        siblings = self[sheet: sheet]?.tables.map { .table($0.id, sheet) } ?? []
      case .view(_, let sheet):
        siblings = self[sheet: sheet]?.views.map { .view($0.id, sheet) } ?? []
      case .code(.program):
        siblings = self.programs.map { .code(.program($0.id)) }
      case .code(.library):
        siblings = self.libraries.map { .code(.library($0.id)) }
      case .code, .asset:
        siblings = []
    }
    return siblings.contains(item) ? siblings : nil
  }

  /// Returns the position among its siblings that `item` gets when it is dropped onto the row of
  /// `target`: it goes before the sibling that is there now. Nil if it cannot be dropped there, or
  /// if it would stay where it is.
  func dropIndex(of item: WorkbookItem, onto target: WorkbookItem, isUpperHalf: Bool) -> Int? {
    guard let siblings = self.siblings(of: item),
          let position = siblings.firstIndex(of: item) else {
      return nil
    }
    let index: Int
    if let row = siblings.firstIndex(of: target) {
      index = isUpperHalf ? row : row + 1
    } else if case .sheet = item, let sheet = target.sheet,
              let row = siblings.firstIndex(of: .sheet(sheet)) {
      // The initializer, the tables and the views are below their sheet
      index = row + 1
    } else if case .table(_, let sheet) = item, target == .code(.sheetInitializer(sheet)) {
      index = 0
    } else if case .code(.program) = item, target == .code(.program(self.initializer.id)) {
      index = 0
    } else {
      return nil
    }
    return index == position || index == position + 1 ? nil : index
  }

  /// Returns the cells with a name such as `B3`, `B2:C9` or `Data.B3`. Without a sheet, they belong
  /// to `sheet`. It is nil if the sheet does not have these cells.
  func selection(named name: String, sheet: SheetID) -> (SheetID, GridSelection)? {
    func found(_ selection: GridSelection, in sheet: WorkbookSheet?) -> (SheetID, GridSelection)? {
      guard let sheet, sheet.layout.contains(selection.styleArea) else {
        return nil
      }
      return (sheet.id, selection)
    }
    if let selection = GridSelection(name) {
      return found(selection, in: self[sheet: sheet])
    }
    guard let dot = name.lastIndex(where: { $0 == "." || $0 == "!" }),
          let selection = GridSelection(String(name[name.index(after: dot)...])) else {
      return nil
    }
    let sheetName = name[..<dot].trimmingCharacters(in: CharacterSet(charactersIn: "`' "))
    return found(selection, in: self.sheets.first { $0.name == sheetName } ??
                   self.sheets.first { $0.name.lowercased() == sheetName.lowercased() })
  }

  /// Can the user give the item another name in the sidebar? The name of a library is part of its
  /// source.
  func canRename(_ item: WorkbookItem) -> Bool {
    switch item {
      case .sheet, .table, .view:
        return true
      case .code(.program(let id)):
        return id != self.initializer.id
      case .code, .asset:
        return false
    }
  }

  func contains(_ item: WorkbookItem) -> Bool {
    switch item {
      case .sheet(let id), .code(.sheetInitializer(let id)):
        return self[sheet: id] != nil
      case .table(let id, let sheet):
        return self[sheet: sheet]?.tables.contains { $0.id == id } ?? false
      case .view(let id, let sheet):
        return self[sheet: sheet]?.view(id) != nil
      case .code(.program(let id)):
        return self.initializer.id == id || self.programs.contains { $0.id == id }
      case .code(.library(let id)):
        return self.libraries.contains { $0.id == id }
      case .code:
        return false
      case .asset(let id):
        return self.assets.node(id)?.entry != nil
    }
  }
}

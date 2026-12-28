//
//  WorkbookNavigation.swift
//  LispSheets
//

///
/// A part of a workbook that the main view can show
///
nonisolated enum WorkbookItem: Hashable, Sendable {
  case sheet(SheetID)
  case table(TableID, SheetID)
  /// An initializer, a program or a library
  case code(WorkbookBundle.Part)
  /// An asset with text, by its identity (see `AssetNode`)
  case asset(String)

  var assetID: String? {
    if case .asset(let id) = self {
      return id
    }
    return nil
  }

  /// The sheet to which the item belongs, or nil if it belongs to the workbook
  var sheet: SheetID? {
    switch self {
      case .sheet(let id), .table(_, let id), .code(.sheetInitializer(let id)):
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

  func contains(_ item: WorkbookItem) -> Bool {
    switch item {
      case .sheet(let id), .code(.sheetInitializer(let id)):
        return self[sheet: id] != nil
      case .table(let id, let sheet):
        return self[sheet: sheet]?.tables.contains { $0.id == id } ?? false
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

//
//  SheetSnapshot.swift
//  LispSheets
//

import Foundation

///
/// A sheet for views. SwiftUI compares the values that views contain with the previous ones after
/// each change, also those that closures capture or `ForEach` gets. For all cells of a large sheet,
/// this takes long. Two snapshots are equal if they belong to the same version of the workbook.
///
/// Views should never contain a `WorkbookSheet` or `Workbook`.
///
@dynamicMemberLookup
nonisolated struct SheetSnapshot: Identifiable, Equatable {
  /// The sheet, in which the rows are hidden that the active view leaves out
  let value: WorkbookSheet

  /// The rows that the user has hidden, in the active view or in the sheet
  let ownHiddenRows: IndexRanges

  /// Identifies the model. The model of a file that was read again has other content, although it
  /// counts the versions from the start and the sheets have the same identifiers.
  let model: UUID

  /// The version of the workbook (see `WorkbookModel.version`)
  let version: Int

  /// The version of the active views (see `WorkbookModel.viewVersion`)
  let viewVersion: Int

  init(value: WorkbookSheet,
       ownHiddenRows: IndexRanges? = nil,
       model: UUID,
       version: Int,
       viewVersion: Int = 0) {
    self.value = value
    self.ownHiddenRows = ownHiddenRows ?? value.layout.hiddenRows
    self.model = model
    self.version = version
    self.viewVersion = viewVersion
  }

  var id: SheetID {
    return self.value.id
  }

  subscript<Member>(dynamicMember path: KeyPath<WorkbookSheet, Member>) -> Member {
    return self.value[keyPath: path]
  }

  static func ==(left: SheetSnapshot, right: SheetSnapshot) -> Bool {
    return left.version == right.version && left.viewVersion == right.viewVersion &&
      left.id == right.id && left.model == right.model
  }
}

///
/// What the tab of a sheet shows
///
nonisolated struct SheetTab: Identifiable, Equatable {
  let id: SheetID
  let name: String
}

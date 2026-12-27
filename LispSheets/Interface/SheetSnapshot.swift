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
  let value: WorkbookSheet

  /// Identifies the model. The model of a file that was read again has other content, although it
  /// counts the versions from the start and the sheets have the same identifiers.
  let model: UUID

  /// The version of the workbook (see `WorkbookModel.version`)
  let version: Int

  var id: SheetID {
    return self.value.id
  }

  subscript<Member>(dynamicMember path: KeyPath<WorkbookSheet, Member>) -> Member {
    return self.value[keyPath: path]
  }

  static func ==(left: SheetSnapshot, right: SheetSnapshot) -> Bool {
    return left.version == right.version && left.id == right.id && left.model == right.model
  }
}

///
/// What the tab of a sheet shows
///
nonisolated struct SheetTab: Identifiable, Equatable {
  let id: SheetID
  let name: String
}

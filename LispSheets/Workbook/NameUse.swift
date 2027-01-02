//
//  NameUse.swift
//  LispSheets
//

import Foundation
import LispKitCS

///
/// A place in a workbook that contains the name of an asset, a sheet, a table or a program
///
nonisolated enum NameUse: Hashable, Sendable {
  /// The formula in a cell contains the name
  case cell(SheetID, CellPosition)
  /// The table is read from the asset
  case table(SheetID, TableID)
  /// The program, the query or the invariant of a table contains the name
  case tableCode(SheetID, TableID)
  /// The row invariant of a view contains the name
  case viewCode(SheetID, ViewID)
  /// A program, a library, or an asset with a program contains the name
  case code(WorkbookBundle.Part)
}

nonisolated extension Workbook {

  /// Returns where the workbook uses assets. In code, a use is the name of an asset in quotes, so
  /// names that code computes are not found. `data` returns the data of an asset.
  func uses(ofAssets names: [String], data: (String) -> Data?) -> [NameUse] {
    let keys = Set(names.map { AssetCatalog.key($0) })
    guard !keys.isEmpty else {
      return []
    }
    var uses: [NameUse] = []
    for sheet in self.sheets {
      for (pos, cell) in sheet.cells.sorted(by: { $0.key < $1.key }) {
        if case .formula(let source, _) = cell.content,
           AssetReference.isMentioned(keys, in: source) {
          uses.append(.cell(sheet.id, pos))
        }
      }
    }
    for sheet in self.sheets {
      for table in sheet.tables {
        if let asset = table.source.asset, keys.contains(AssetCatalog.key(asset)) {
          uses.append(.table(sheet.id, table.id))
        }
        if AssetReference.isMentioned(keys, in: table.source.code) ||
            AssetReference.isMentioned(keys, in: table.invariant?.predicate) ||
            AssetReference.isMentioned(keys, in: table.tableInvariant?.predicate) {
          uses.append(.tableCode(sheet.id, table.id))
        }
      }
      for view in sheet.views
          where AssetReference.isMentioned(keys, in: view.rowInvariant?.predicate) {
        uses.append(.viewCode(sheet.id, view.id))
      }
    }
    return uses + self.programs(usingAssets: keys, data: data).map { .code($0) }
  }

  /// Returns the programs and libraries that contain the name of an asset in quotes. `keys` are the
  /// keys of the names (see `AssetCatalog.key`).
  func programs(usingAssets keys: Set<String>, data: (String) -> Data?) -> [WorkbookBundle.Part] {
    return self.programs(where: { AssetReference.isMentioned(keys, in: $0) }, data: data)
  }

  /// Returns the programs and libraries whose source satisfies `condition`, also those in assets.
  func programs(where condition: (String) -> Bool,
                data: (String) -> Data?) -> [WorkbookBundle.Part] {
    var parts: [WorkbookBundle.Part] = []
    for program in [self.initializer] + self.programs where condition(program.source) {
      parts.append(.program(program.id))
    }
    for sheet in self.sheets where condition(sheet.initializer.source) {
      parts.append(.sheetInitializer(sheet.id))
    }
    for library in self.libraries where condition(library.source) {
      parts.append(.library(library.id))
    }
    for asset in self.assets.entries where EngineWorkbook.syntax(ofAsset: asset.name) != nil {
      if let data = data(asset.name), let file = TextFile(data, asset.encoding),
         condition(file.text) {
        parts.append(.asset(asset.name))
      }
    }
    return parts
  }

  /// Gives assets new names in the formulas and tables. `names` contains the new names by the keys
  /// of the old ones. The text of programs stays as it is.
  mutating func renameUses(ofAssets names: [String: String]) {
    for index in self.sheets.indices {
      var sheet = self.sheets[index]
      for (pos, cell) in sheet.cells {
        if let content = cell.content {
          let new = AssetReference.renaming(names, in: content)
          if new != content {
            sheet.setContent(new, at: pos)
          }
        }
      }
      for position in sheet.tables.indices {
        sheet.tables[position].source.renameAsset(names)
      }
      if sheet != self.sheets[index] {
        self.sheets[index] = sheet
      }
    }
  }
}

nonisolated extension TableSource {

  /// The code of the source, in which a name can be mentioned
  var code: String? {
    switch self {
      case .program(let source, _):
        return source
      default:
        return nil
    }
  }

  fileprivate mutating func renameAsset(_ names: [String: String]) {
    guard let asset = self.asset, let new = names[AssetCatalog.key(asset)] else {
      return
    }
    switch self {
      case .csv(_, let delimiter, let hasHeader):
        self = .csv(asset: new, delimiter: delimiter, hasHeader: hasHeader)
      case .json:
        self = .json(asset: new)
      case .yaml:
        self = .yaml(asset: new)
      case .sqliteTable(_, let table):
        self = .sqliteTable(asset: new, table: table)
      case .sqliteQuery(_, let query, let parameters):
        self = .sqliteQuery(asset: new, query: query, parameters: parameters)
      case .region, .program, .other:
        break
    }
  }
}

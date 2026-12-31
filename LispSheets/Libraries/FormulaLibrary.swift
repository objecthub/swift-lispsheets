//
//  FormulaLibrary.swift
//  LispSheets
//

import Foundation
import LispKit

///
/// The spreadsheet functions that every formula can call, e.g. `sum`: the Scheme library
/// `(lispsheets formula)`, which is defined in `Formula.sld`.
///
nonisolated enum FormulaLibrary {

  /// The name of the library
  static let name = ["lispsheets", "formula"]

  /// Registers the library with the library manager of `context`. The library uses
  /// `(lispkit cs)`, so the CS context of `context` has to be created before the library is
  /// imported.
  static func register(in context: Context) throws {
    try context.registerLibrary(resource: "Formula")
  }
}

nonisolated extension Context {

  /// Registers the library that is defined in the file `resource` in the bundle of the app.
  func registerLibrary(resource: String) throws {
    guard let url = Bundle.main.url(forResource: resource, withExtension: "sld") else {
      throw RuntimeError.custom("error", "cannot find the library \(resource).sld", [])
    }
    let source = try String(contentsOf: url, encoding: .utf8)
    let parser = Parser(symbols: self.symbols, input: TextInput(string: source))
    guard case .pair(_, .pair(let name, let declarations)) = try parser.parse().datum else {
      throw RuntimeError.custom("error", "malformed library \(resource).sld", [])
    }
    try self.libraries.register(name: name, declarations: declarations, origin: url.path)
  }
}

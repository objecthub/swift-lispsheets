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

  /// The source code of the library in the bundle of the app
  static var url: URL? {
    return Bundle.main.url(forResource: "Formula", withExtension: "sld")
  }

  /// Registers the library with the library manager of `context`. The library uses
  /// `(lispkit cs)`, so the CS context of `context` has to be created before the library is
  /// imported.
  static func register(in context: Context) throws {
    guard let url = FormulaLibrary.url else {
      throw RuntimeError.custom("error", "cannot find the formula library Formula.sld", [])
    }
    let source = try String(contentsOf: url, encoding: .utf8)
    let parser = Parser(symbols: context.symbols, input: TextInput(string: source))
    guard case .pair(_, .pair(let name, let declarations)) = try parser.parse().datum else {
      throw RuntimeError.custom("error", "malformed formula library Formula.sld", [])
    }
    try context.libraries.register(name: name, declarations: declarations, origin: url.path)
  }
}

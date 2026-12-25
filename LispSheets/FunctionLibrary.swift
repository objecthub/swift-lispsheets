//
//  FunctionLibrary.swift
//  LispSheets
//

import Foundation
import LispKit

///
/// The spreadsheet functions that every formula can call, e.g. `sum`: the Scheme library
/// `(lispsheets functions)`, which is defined in `Functions.sld`.
///
nonisolated enum FunctionLibrary {

  /// The name of the library
  static let name = ["lispsheets", "functions"]

  /// The source code of the library in the bundle of the app
  static var url: URL? {
    return Bundle.main.url(forResource: "Functions", withExtension: "sld")
  }

  /// Registers the library with the library manager of `context`. The library uses
  /// `(lispkit cs)`, so the CS context of `context` has to be created before the library is
  /// imported.
  static func register(in context: Context) throws {
    guard let url = FunctionLibrary.url else {
      throw RuntimeError.custom("error", "cannot find the function library Functions.sld", [])
    }
    let source = try String(contentsOf: url, encoding: .utf8)
    let parser = Parser(symbols: context.symbols, input: TextInput(string: source))
    guard case .pair(_, .pair(let name, let declarations)) = try parser.parse().datum else {
      throw RuntimeError.custom("error", "malformed function library Functions.sld", [])
    }
    try context.libraries.register(name: name, declarations: declarations, origin: url.path)
  }
}

//
//  ViewReference.swift
//  LispSheets
//

import Foundation
import LispKitCS

///
/// The views that formulas refer to by name, as in `=sum(filtered(E2:E36, "Large orders"))`. Names
/// that a formula computes are not found.
///
nonisolated enum ViewReference {

  /// Matches `filtered(Data.E2:E36, "Large orders")`. The first argument has no brackets.
  private static var filteredCS: Regex<(Substring, target: Substring, name: Substring)> {
    return #/
      \b filtered \s* \( \s*
      (?<target> (?: `(?:[^`\\]|\\.)*` | [^`"\(\),] )* ) , \s*
      "(?<name> (?:[^"\\]|\\.)* )"
    /#
  }

  /// Matches `(filtered Data.E2:E36 "Large orders")`.
  private static var filteredLispKit: Regex<(Substring, target: Substring, name: Substring)> {
    return #/
      \( \s* filtered \s+
      (?<target> \|(?:[^\|\\]|\\.)*\| | [^\|"\(\)\s]+ ) \s+
      "(?<name> (?:[^"\\]|\\.)* )"
    /#
  }

  /// Matches `view-rows("Large orders", Data)`; the sheet can be missing.
  private static var rowsCS: Regex<(Substring, name: Substring, target: Substring?)> {
    return #/
      \b view-rows \s* \( \s* "(?<name> (?:[^"\\]|\\.)* )"
      (?: \s* , \s* (?<target> `(?:[^`\\]|\\.)*` | [^`"\(\),\s]+ ) )?
    /#
  }

  /// Matches `(view-rows "Large orders" Data)`; the sheet can be missing.
  private static var rowsLispKit: Regex<(Substring, name: Substring, target: Substring?)> {
    return #/
      \( \s* view-rows \s+ "(?<name> (?:[^"\\]|\\.)* )"
      (?: \s+ (?<target> \|(?:[^\|\\]|\\.)*\| | [^\|"\(\)\s]+ ) )?
    /#
  }

  /// Returns the source of a formula after a view of `sheet` got a new name. `isOwnSheet` tells
  /// that the formula belongs to this sheet.
  static func renaming(_ old: String,
                       ofSheet sheet: String,
                       to new: String,
                       in source: String,
                       _ syntax: CSSyntax,
                       isOwnSheet: Bool) -> String {
    guard self.isMentioned(old, in: source) else {
      return source
    }
    var names: [Range<Substring.Index>] = []
    func add(_ name: Substring, _ target: Substring?, isRange: Bool) {
      if name == self.escaped(old),
         self.isAbout(sheet, target, syntax, isRange: isRange, isOwnSheet: isOwnSheet) {
        names.append(name.startIndex..<name.endIndex)
      }
    }
    for match in source.matches(of: syntax == .cs ? self.filteredCS : self.filteredLispKit) {
      add(match.output.name, match.output.target, isRange: true)
    }
    for match in source.matches(of: syntax == .cs ? self.rowsCS : self.rowsLispKit) {
      add(match.output.name, match.output.target, isRange: false)
    }
    var result = source
    for range in names.sorted(by: { $0.lowerBound > $1.lowerBound }) {
      result.replaceSubrange(range, with: self.escaped(new))
    }
    return result
  }

  /// Does `target`, the range or sheet in a call, belong to `sheet`? Without one, it is the sheet
  /// of the formula.
  private static func isAbout(_ sheet: String,
                              _ target: Substring?,
                              _ syntax: CSSyntax,
                              isRange: Bool,
                              isOwnSheet: Bool) -> Bool {
    guard var name = target.map({ $0.trimmingCharacters(in: .whitespaces) }) else {
      return isOwnSheet
    }
    if syntax == .lispkit {
      // Within bars, the name of the sheet is followed by the range
      name = self.unquoted(name, "|")
      if isRange {
        name = name.lastIndex(of: ".").map { String(name[..<$0]) } ?? ""
      }
    } else {
      if isRange {
        name = name.lastIndex(of: ".").map { String(name[..<$0]) } ?? ""
      }
      name = self.unquoted(name.trimmingCharacters(in: .whitespaces), "`")
    }
    return name.isEmpty || name == "self" || name == "false" || name == "#f" ? isOwnSheet :
      name == sheet
  }

  private static func unquoted(_ name: String, _ quote: Character) -> String {
    guard name.count > 1, name.first == quote, name.last == quote else {
      return name
    }
    return String(name.dropFirst().dropLast()).replacing("\\\(quote)", with: String(quote))
      .replacing("\\\\", with: "\\")
  }

  private static func escaped(_ name: String) -> String {
    return name.replacing("\\", with: "\\\\").replacing("\"", with: "\\\"")
  }

  /// The name as text in code
  static func quoted(_ name: String) -> String {
    return "\"" + self.escaped(name) + "\""
  }

  /// Does a formula contain the name of a view together with a function that uses views?
  static func isMentioned(_ name: String, in source: String) -> Bool {
    return (source.contains("filtered") || source.contains("view-rows")) &&
      source.contains(self.quoted(name))
  }
}

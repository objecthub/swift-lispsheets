//
//  CopyName.swift
//  LispSheets
//

nonisolated extension String {

  /// Returns an unused name for a copy: `Data_2` for `Data`, and `Data_3` for `Data_2`. Unlike a
  /// name with a space, it needs no quotes in formulas.
  func copyName(isUsed: (String) -> Bool) -> String {
    let base = self.replacing(#/_[0-9]+$/#, with: "")
    var number = 2
    while isUsed("\(base)_\(number)") {
      number += 1
    }
    return "\(base)_\(number)"
  }
}

nonisolated extension WorkbookLibrary {

  /// The parts of the name in the source, e.g. `budget` and `tax`; empty if there is no name
  var nameParts: [Substring] {
    // Comments can be before the name
    let start = #/(?>(?:\s|;.*+|\#\|(?s:.*?)\|\#)*)\(\s*define-library\s*\(([^()]*)\)/#
    return self.source.prefixMatch(of: start)?.1.split(whereSeparator: \.isWhitespace) ?? []
  }

  /// Returns a copy with a new identifier. The last part of its name is different from those of the
  /// other libraries, since a workbook cannot have two libraries with the same name.
  func copy(among libraries: [WorkbookLibrary]) -> WorkbookLibrary {
    let parts = self.nameParts
    guard let last = parts.last else {
      return WorkbookLibrary(source: self.source)
    }
    let names = Set(libraries.map(\.nameParts))
    func isUsed(_ part: String) -> Bool {
      return names.contains(parts.dropLast() + [Substring(part)])
    }
    let new: String
    if last.allSatisfy({ "0"..."9" ~= $0 }), let number = Int(last), number < 1_000_000 {
      // As in `(srfi 1)`
      new = String((number + 1...Int.max).first { !isUsed(String($0)) } ?? number)
    } else if last.count > 1 && last.hasSuffix("|") {
      new = String(last.dropLast()).copyName { isUsed($0 + "|") } + "|"
    } else {
      new = String(last).copyName(isUsed: isUsed)
    }
    var source = self.source
    source.replaceSubrange(last.startIndex..<last.endIndex, with: new)
    return WorkbookLibrary(source: source)
  }
}

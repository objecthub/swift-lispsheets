//
//  CodeText.swift
//  LispSheets
//

import Foundation
import LispKitCS

///
/// The characters at the ends of lines
///
nonisolated enum LineEnding {
  case lf
  case crlf
  case cr
  case mixed

  /// The characters for a new line
  var text: String {
    switch self {
      case .lf, .mixed:
        return "\n"
      case .crlf:
        return "\r\n"
      case .cr:
        return "\r"
    }
  }
}

///
/// The starts of the lines of a text, in UTF-16 code units
///
nonisolated struct CodeLines: Equatable {
  private(set) var starts: [Int] = [0]

  /// How the lines end; nil if there is only one. If they end in different ways, this is `mixed`.
  private(set) var ending: LineEnding? = nil

  init(_ text: String) {
    self.init(Array(text.utf16))
  }

  init(_ units: [UInt16]) {
    // Much faster than searching with `NSString`
    var offset = 0
    var previous: UInt16 = 0
    // The numbers of LF and CR, and of LF after CR
    var (lf, cr, crlf) = (0, 0, 0)
    for unit in units {
      offset += 1
      if unit == 10 && previous == 13 {
        self.starts[self.starts.count - 1] = offset
        cr -= 1
        crlf += 1
      } else if unit == 10 || unit == 13 {
        self.starts.append(offset)
        if unit == 10 {
          lf += 1
        } else {
          cr += 1
        }
      }
      previous = unit
    }
    let endings = [(LineEnding.lf, lf), (.cr, cr), (.crlf, crlf)].filter { $0.1 > 0 }
    self.ending = endings.count > 1 ? .mixed : endings.first?.0
  }

  var count: Int {
    return self.starts.count
  }

  /// Returns the index of the line that contains `offset`.
  func line(at offset: Int) -> Int {
    var low = 0
    var high = self.starts.count - 1
    while low < high {
      let middle = (low + high + 1) / 2
      if self.starts[middle] <= offset {
        low = middle
      } else {
        high = middle - 1
      }
    }
    return low
  }
}

///
/// The part in which a text differs from another one. When undo changes the text of an editor, only
/// this part is replaced, so that the cursor and the visible lines stay.
///
nonisolated struct TextChange: Equatable {
  /// The replaced part of the old text, in UTF-16 code units
  let range: NSRange
  let replacement: String

  /// Returns nil if the texts are the same.
  init?(from old: String, to new: String) {
    self.init(from: Array(old.utf16), to: new)
  }

  init?(from old: [UInt16], to new: String) {
    let new = Array(new.utf16)
    guard old != new else {
      return nil
    }
    let shorter = min(old.count, new.count)
    var start = 0
    while start < shorter && old[start] == new[start] {
      start += 1
    }
    // A character with two code units must not be split
    if start > 0 && UTF16.isLeadSurrogate(old[start - 1]) {
      start -= 1
    }
    var end = 0
    while end < shorter - start && old[old.count - 1 - end] == new[new.count - 1 - end] {
      end += 1
    }
    if end > 0 && UTF16.isTrailSurrogate(old[old.count - end]) {
      end -= 1
    }
    self.range = NSRange(location: start, length: old.count - end - start)
    self.replacement = String(decoding: new[start..<(new.count - end)], as: UTF16.self)
  }
}

///
/// The indentation of code
///
nonisolated enum CodeIndentation {
  static let width = 2

  /// Returns the spaces for a new line at `offset`. `bracket` is the offset of the innermost
  /// bracket that is open there. In Scheme, the line is aligned with this bracket, and in CS with
  /// the line that contains it.
  static func indentation(in text: NSString,
                          at offset: Int,
                          bracket: Int?,
                          syntax: CSSyntax) -> String {
    guard let bracket, bracket < text.length else {
      return syntax == .lispkit ? "" : self.leadingSpaces(in: text, at: offset)
    }
    switch syntax {
      case .cs:
        return self.leadingSpaces(in: text, at: bracket) +
          String(repeating: " ", count: self.width)
      case .lispkit:
        let column = bracket - self.lineStart(in: text, at: bracket)
        // Lists of lists, e.g. the bindings of `let`, are aligned with their first element
        let next = bracket + 1 < text.length ? text.character(at: bracket + 1) : 0
        let isNested = next == 0x28 || next == 0x5B
        return String(repeating: " ", count: column + (isNested ? 1 : self.width))
    }
  }

  /// The spaces and tabs at the start of the line, but not those after `offset`
  static func leadingSpaces(in text: NSString, at offset: Int) -> String {
    let start = self.lineStart(in: text, at: offset)
    var end = start
    while end < offset, [0x20, 0x09].contains(text.character(at: end)) {
      end += 1
    }
    return text.substring(with: NSRange(location: start, length: end - start))
  }

  static func lineStart(in text: NSString, at offset: Int) -> Int {
    return text.lineRange(for: NSRange(location: offset, length: 0)).location
  }
}

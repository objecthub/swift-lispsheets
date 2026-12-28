//
//  ConsoleLog.swift
//  LispSheets
//

import Foundation
@preconcurrency import LispKitCS

///
/// What the console shows: the expressions that the user has typed, their values and errors, and
/// what programs have printed. Text is only added at the end, and old text is dropped at the start.
///
nonisolated struct ConsoleLog: Equatable, Sendable {

  nonisolated enum Kind: Sendable {
    /// An expression that the user has typed
    case input
    /// What was printed
    case output
    case value
    case error
    /// A message of the app
    case note
    /// A line between two runs of the programs
    case separator
  }

  nonisolated struct Entry: Identifiable, Equatable, Sendable {
    let id: Int
    let kind: Kind
    /// It contains the line breaks. Output can end in the middle of a line.
    let text: String
  }

  /// The number of UTF-16 code units from which on old entries are dropped
  static let limit = 2 * Console.limit

  /// The longest value that is shown, in characters
  static let maxValueLength = 10_000

  private(set) var entries: [Entry] = []

  private var nextID = 0
  private var size = 0

  /// The whole text
  var text: String {
    return self.entries.map(\.text).joined()
  }

  /// The line break that is needed if the last entry ends in the middle of a line
  private var lineBreak: String {
    return self.entries.last?.text.hasSuffix("\n") ?? true ? "" : "\n"
  }

  mutating func append(_ kind: Kind, _ text: String) {
    guard !text.isEmpty else {
      return
    }
    let prefix = kind == .input ? "> " : kind == .value ? "⇒ " : ""
    self.add(kind, kind == .output ? text : self.lineBreak + prefix + text + "\n")
  }

  /// Separates what follows from the text before, if there is any.
  mutating func separate() {
    if let last = self.entries.last, last.kind != .separator {
      self.add(.separator, self.lineBreak + "\n")
    }
  }

  private mutating func add(_ kind: Kind, _ line: String) {
    self.entries.append(Entry(id: self.nextID, kind: kind, text: line))
    self.nextID += 1
    self.size += line.utf16.count
    // The newest entry stays in any case
    var dropped = 0
    while self.size > ConsoleLog.limit && dropped < self.entries.count - 1 {
      self.size -= self.entries[dropped].text.utf16.count
      dropped += 1
    }
    self.entries.removeFirst(dropped)
  }

  mutating func clear() {
    self.entries = []
    self.size = 0
  }
}

///
/// An expression that the user has typed into the console
///
nonisolated struct ConsoleExpression: Equatable, Sendable {
  let source: String
  let syntax: CSSyntax

  /// An expression is in the syntax of LispKit, or in the one of LispKit CS after `=`. As in cells,
  /// `@=` is allowed for LispKit, too. Returns nil if there is no expression.
  init?(input: String) {
    // The keyboard may have typed typographic quotes
    let input = CellContent.withStraightQuotes(input)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    if input.hasPrefix("@=") {
      self.source = String(input.dropFirst(2))
      self.syntax = .lispkit
    } else if input.hasPrefix("=") {
      self.source = String(input.dropFirst())
      self.syntax = .cs
    } else {
      self.source = input
      self.syntax = .lispkit
    }
    guard !self.source.allSatisfy(\.isWhitespace) else {
      return nil
    }
  }
}

///
/// The expressions that the user has typed before, for the arrow keys
///
nonisolated struct InputHistory: Equatable {
  static let limit = 200

  private(set) var inputs: [String] = []

  /// The index of the visible input; nil if it is the one that the user is typing
  private var index: Int? = nil

  /// What the user was typing before going back
  private var draft = ""

  mutating func add(_ input: String) {
    if self.inputs.last != input {
      self.inputs.append(input)
      self.inputs.removeFirst(max(0, self.inputs.count - InputHistory.limit))
    }
    self.index = nil
  }

  /// Returns the input before the visible one, or nil if there is none.
  mutating func previous(_ current: String) -> String? {
    let index = (self.index ?? self.inputs.count) - 1
    guard index >= 0 else {
      return nil
    }
    if self.index == nil {
      self.draft = current
    }
    self.index = index
    return self.inputs[index]
  }

  /// Returns the input after the visible one, or nil if there is none.
  mutating func next() -> String? {
    guard let index = self.index else {
      return nil
    }
    guard index + 1 < self.inputs.count else {
      self.index = nil
      return self.draft
    }
    self.index = index + 1
    return self.inputs[index + 1]
  }
}

///
/// The errors of a workbook as it is now: those of its programs, and those of each sheet
///
nonisolated struct WorkbookProblems: Equatable, Sendable {

  nonisolated enum Source: Hashable, Sendable {
    case code(WorkbookBundle.Part)
    case table(TableID, SheetID)
    case cell(CellPosition, SheetID)
  }

  nonisolated struct Problem: Identifiable, Equatable, Sendable {
    let source: Source
    /// The part of the sheet or workbook, e.g. `C10`; nil for its initializer
    let origin: String?
    let message: String

    var id: Source {
      return self.source
    }
  }

  /// The errors of a sheet, or of the programs and libraries of the workbook
  nonisolated struct Group: Identifiable, Equatable, Sendable {
    /// More errors are only counted.
    static let limit = 100

    /// Nil for the workbook
    let id: SheetID?
    let name: String
    private(set) var problems: [Problem] = []
    private(set) var count = 0

    init(id: SheetID?, name: String) {
      self.id = id
      self.name = name
    }

    mutating func add(_ source: Source, _ origin: String?, _ message: String) {
      self.count += 1
      if self.problems.count < Group.limit {
        self.problems.append(Problem(source: source, origin: origin, message: message))
      }
    }
  }

  private(set) var groups: [Group] = []

  /// The number of all errors
  var count: Int {
    return self.groups.reduce(0) { $0 + $1.count }
  }

  mutating func add(_ group: Group) {
    if group.count > 0 {
      self.groups.append(group)
    }
  }
}

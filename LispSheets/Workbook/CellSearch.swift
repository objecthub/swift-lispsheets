//
//  CellSearch.swift
//  LispSheets
//

import Foundation

///
/// What the user is looking for in the cells of sheets, and the rules for replacing it
///
/// A cell matches if its content matches as text that can be typed, or if what it shows matches,
/// which can be different: `1250` may be shown as `1,250.00`. Only the content can be replaced.
///
nonisolated struct CellSearch: Hashable, Sendable {

  /// How the text is compared with a cell
  nonisolated enum Kind: String, Codable, Sendable {
    case contains
    /// The start of a word, not of the cell
    case startsWith
    case fullWord
    case wholeCell
    /// The expression itself defines which part of a cell has to match
    case regularExpression
  }

  nonisolated struct Options: Hashable, Sendable {
    var matchesCase = false
    var kind = Kind.contains
    /// Is the source of formulas searched, too? Their results always are.
    var includesFormulas = false
  }

  nonisolated struct InvalidExpression: LocalizedError {
    var errorDescription: String? {
      return "This is not a valid regular expression."
    }
  }

  /// A cell that was found
  nonisolated struct Match: Hashable, Sendable {
    let sheet: SheetID
    let position: CellPosition
    /// Does the content match, rather than only what the cell shows?
    let canReplace: Bool
  }

  nonisolated struct Result: Equatable, Sendable {
    /// In the order of the sheets, and row by row
    var matches: [Match] = []
    /// The number of cells that match, but are in hidden columns or rows
    var hiddenCount = 0
  }

  /// A sheet that is searched
  nonisolated struct Source: Sendable {
    let sheet: WorkbookSheet
    let states: [CellPosition: CellState]
    /// The cells that are searched; nil for all
    let area: StyleArea?
  }

  /// The new content of a cell
  nonisolated enum Replacement: Equatable, Sendable {
    /// Nil if the cell becomes empty
    case content(CellContent?)
    /// The formula or expression would have a syntax error
    case invalid
  }

  /// What a cell shows instead of an error
  static let error = "#ERROR"

  /// The start or the end of a word. Other than `\b`, this is also true beside characters that do
  /// not belong to words, so that text such as `-5` or `$` can be found.
  private static let wordBoundary = "(?:(?<!\\w)|(?!\\w))"

  let options: Options
  private let expression: NSRegularExpression

  /// Returns nil if there is nothing to look for. Throws `InvalidExpression`.
  init?(_ text: String, _ options: Options = Options()) throws {
    guard !text.isEmpty else {
      return nil
    }
    let escaped = NSRegularExpression.escapedPattern(for: text)
    let pattern: String
    switch options.kind {
      case .contains:
        pattern = escaped
      case .startsWith:
        pattern = CellSearch.wordBoundary + escaped
      case .fullWord:
        pattern = CellSearch.wordBoundary + escaped + CellSearch.wordBoundary
      case .wholeCell:
        pattern = "\\A\(escaped)\\z"
      case .regularExpression:
        pattern = text
    }
    do {
      self.expression = try NSRegularExpression(
        pattern: pattern, options: options.matchesCase ? [] : [.caseInsensitive])
    } catch {
      throw InvalidExpression()
    }
    self.options = options
  }

  /// Does the text match? Expressions can take very long, so this ends when the task is cancelled,
  /// or whatever else `isCancelled` checks.
  func matches(_ text: String,
               isCancelled: () -> Bool = { Task.isCancelled }) -> Bool {
    var isFound = false
    self.expression.enumerateMatches(in: text, options: [.reportProgress],
                                     range: NSRange(text.startIndex..., in: text)) {
      result, _, stop in
      if result != nil {
        isFound = true
        stop.pointee = true
      } else if isCancelled() {
        stop.pointee = true
      }
    }
    return isFound
  }

  // MARK: - Finding

  /// Finds the cells that match. Those in hidden columns and rows are only counted, unless
  /// `includesHidden` is set. The result is not complete if the search is cancelled.
  func result(in sources: [Source],
              settings: WorkbookSettings,
              includesHidden: Bool = false,
              isCancelled: () -> Bool = { Task.isCancelled }) -> Result {
    var result = Result()
    let formatter = ValueFormatter()
    for source in sources {
      let layout = source.sheet.layout
      var found: [Match] = []
      for (pos, cell) in source.sheet.cells {
        if isCancelled() {
          return result
        }
        guard let content = cell.content, source.area?.contains(pos) ?? true,
              !self.isCheckbox(pos, content, source, settings) else {
          continue
        }
        let canReplace = self.text(of: content)
          .map { self.matches($0, isCancelled: isCancelled) } ?? false
        guard canReplace || self.shownText(at: pos, content, source, settings, formatter)
          .map({ self.matches($0, isCancelled: isCancelled) }) ?? false else {
          continue
        }
        if !includesHidden,
           layout.hiddenColumns.contains(pos.column) || layout.hiddenRows.contains(pos.row) {
          result.hiddenCount += 1
        } else {
          found.append(Match(sheet: source.sheet.id, position: pos, canReplace: canReplace))
        }
      }
      result.matches += found.sorted { $0.position < $1.position }
    }
    return result
  }

  /// Is this a boolean that is shown as a checkbox?
  private func isCheckbox(_ pos: CellPosition,
                          _ content: CellContent,
                          _ source: Source,
                          _ settings: WorkbookSettings) -> Bool {
    guard case .value(let value, _) = content, value.boolean != nil else {
      return false
    }
    return source.sheet.effectiveStyle(at: pos, workbookStyle: settings.style)
      .format?.kind == .checkbox
  }

  /// Returns the content as the text in which something can be replaced, or nil if there is none.
  /// Text does not have the apostrophe with which it may have to be typed.
  private func text(of content: CellContent) -> String? {
    switch content {
      case .value(let value, let input):
        return value.string ?? input ?? value.input
      case .formula:
        return self.options.includesFormulas ? content.input : nil
      case .unavailable:
        return nil
    }
  }

  /// Returns what a cell shows, or nil if it shows no text, or the same as its content.
  private func shownText(at pos: CellPosition,
                         _ content: CellContent,
                         _ source: Source,
                         _ settings: WorkbookSettings,
                         _ formatter: ValueFormatter) -> String? {
    if case .value(let value, _) = content, value.string != nil {
      return nil
    }
    guard let state = source.states[pos] else {
      return nil
    }
    if state.error != nil {
      return CellSearch.error
    }
    guard state.value != nil || state.boolean != nil else {
      return state.text
    }
    let format = source.sheet.effectiveStyle(at: pos, workbookStyle: settings.style).format
    if state.boolean != nil {
      return format?.kind == .checkbox ? nil : state.text
    }
    return state.value.flatMap { value in
      format.flatMap { formatter.text(value, $0, locale: settings.locale) }
    } ?? state.text
  }

  // MARK: - Replacing

  /// Replaces all occurrences in a cell. The new text is read as if the user had typed it, but
  /// text and other values never become a formula or an expression. Returns nil if the content does
  /// not match.
  func replacement(in content: CellContent, with replacement: String) -> Replacement? {
    guard let text = self.text(of: content), self.matches(text) else {
      return nil
    }
    let template: String
    if self.options.kind == .regularExpression {
      template = CellSearch.unescaped(replacement)
    } else {
      template = NSRegularExpression.escapedTemplate(for: replacement)
    }
    let new = self.expression.stringByReplacingMatches(
      in: text, range: NSRange(text.startIndex..., in: text), withTemplate: template)
    if case .formula = content {
      // It cannot become something else
      guard CellContent.isFormula(new), let formula = try? CellContent(input: new) else {
        return .invalid
      }
      return .content(formula)
    }
    guard case .value(let value, let input) = content, !new.isEmpty else {
      return .content(nil)
    }
    if value.string == nil && text.hasPrefix("@") {
      // An expression
      guard new.hasPrefix("@"), !CellContent.isFormula(new),
            let content = try? CellContent(input: new) else {
        return .invalid
      }
      return .content(content)
    }
    let hasApostrophe = value.string != nil && (input ?? value.input)?.hasPrefix("'") ?? false
    let isText = hasApostrophe || new.hasPrefix("=") || new.hasPrefix("@") || new.hasPrefix("'")
    return (try? CellContent(input: isText ? "'" + new : new)).map { .content($0) } ?? .invalid
  }

  /// Replaces `\n` and `\t`, which are no escapes in templates of `NSRegularExpression`.
  private static func unescaped(_ template: String) -> String {
    var result = ""
    var isEscaped = false
    for char in template {
      if isEscaped {
        isEscaped = false
        switch char {
          case "n":
            result.append("\n")
          case "t":
            result.append("\t")
          default:
            result.append("\\")
            result.append(char)
        }
      } else if char == "\\" {
        isEscaped = true
      } else {
        result.append(char)
      }
    }
    return isEscaped ? result + "\\\\" : result
  }
}

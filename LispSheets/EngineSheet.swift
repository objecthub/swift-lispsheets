//
//  EngineSheet.swift
//  LispSheets
//

#if os(macOS)
import AppKit
#else
import UIKit
#endif
import Foundation
import LispKit
import LispKitCS

///
/// A sheet as the interpreter sees it: a grid of LispKit values and formulas, together with
/// the environment in which its code runs. `EngineWorkbook` creates it from the sheet of the
/// document and keeps the two in step.
///
/// The result of a formula stays until something that the formula read changes. Until it is
/// computed again, the formula is pending.
///
nonisolated final class EngineSheet: CSSheet {

  private enum Content {
    case value(Expr)
    case formula(CSFormula, CSFormulaResult?)
    /// An image that has not been loaded yet
    case image(asset: String)
    /// Content that cannot be used, e.g. a formula with a syntax error
    case unavailable(RuntimeError)
  }

  let id: SheetID
  let env: Env
  private let sheetName: String
  private unowned let workbook: EngineWorkbook
  private var contents: [CellPosition: Content] = [:]

  /// The cells whose state may differ from what `takeChanges` returned last
  private var changed: Set<CellPosition> = []

  /// The tag of the last garbage collection that marked the cells
  private var markedTag: UInt8 = 0

  init(id: SheetID, name: String, env: Env, workbook: EngineWorkbook) {
    self.id = id
    self.sheetName = name
    self.env = env
    self.workbook = workbook
    super.init()
  }

  private var cs: CSContext {
    return self.workbook.engine.cs
  }

  // MARK: - CSSheet

  override var name: String {
    return self.sheetName
  }

  override func cell(column: Int, row: Int) throws -> CSCell {
    let pos = CellPosition(column: column, row: row)
    switch self.contents[pos] {
      case .none:
        return .value(.void)
      case .value(let value):
        return .value(value)
      case .image(let asset):
        let image = try self.loadImage(asset)
        self.contents[pos] = .value(image)
        return .value(image)
      case .unavailable(let error):
        throw error
      case .formula(let formula, .none):
        return .pending(formula)
      case .formula(_, .some(let result)):
        if let error = result.error {
          throw error
        }
        return .value(result.value ?? .void)
    }
  }

  override var usedArea: CSArea? {
    guard let first = self.contents.keys.first else {
      return nil
    }
    var (c1, c2, r1, r2) = (first.column, first.column, first.row, first.row)
    for pos in self.contents.keys {
      c1 = min(c1, pos.column)
      c2 = max(c2, pos.column)
      r1 = min(r1, pos.row)
      r2 = max(r2, pos.row)
    }
    return CSArea(columns: c1...c2, rows: r1...r2)
  }

  override func computed(_ result: CSFormulaResult, column: Int, row: Int) {
    let pos = CellPosition(column: column, row: row)
    if case .some(.formula(let formula, _)) = self.contents[pos] {
      self.contents[pos] = .formula(formula, result)
      self.changed.insert(pos)
    }
  }

  /// Values in cells are only reachable through the sheet. LispKit would clear them if they
  /// were not marked.
  override func mark(in gc: GarbageCollector) {
    // Every environment refers to the sheet, but its cells need to be marked only once
    guard self.markedTag != gc.tag else {
      return
    }
    self.markedTag = gc.tag
    for content in self.contents.values {
      switch content {
        case .value(let value):
          gc.markLater(value)
        case .formula(let formula, let result):
          gc.markLater(formula.expr)
          if let value = result?.value {
            gc.markLater(value)
          }
          if let error = result?.error {
            gc.markLater(.error(error))
          }
        case .image:
          break
        case .unavailable(let error):
          gc.markLater(.error(error))
      }
    }
  }

  // MARK: - Content

  /// Sets a cell to the content that it has in the document. The caller invalidates the
  /// formulas that depend on it.
  func set(_ content: CellContent?, at pos: CellPosition) {
    self.changed.insert(pos)
    guard let content else {
      self.contents[pos] = nil
      return
    }
    do {
      self.contents[pos] = try self.make(content)
    } catch let error as RuntimeError {
      self.contents[pos] = .unavailable(error)
    } catch {
      self.contents[pos] = .unavailable(.custom("error", error.localizedDescription, []))
    }
  }

  private func make(_ content: CellContent) throws -> Content {
    let context = self.workbook.engine.context
    switch content {
      case .text(let text):
        return .value(.makeString(text))
      case .datum(let source):
        let parser = Parser(symbols: context.symbols, input: TextInput(string: source))
        let value = try parser.parse().datum
        guard parser.finished else {
          throw RuntimeError.custom("error", "the cell contains more than one value", [])
        }
        return .value(value)
      case .date(let date):
        return .value(.object(try self.dateTime(date)))
      case .serialized(let data):
        return .value(try Serialization(data: data).deserialize(in: context))
      case .image(let asset):
        return .image(asset: asset)
      case .formula(let source, let syntax):
        return .formula(try self.makeFormula(source, syntax), nil)
    }
  }

  private func makeFormula(_ source: String, _ syntax: CSSyntax) throws -> CSFormula {
    return try self.cs.makeFormula(source, options: SchemeEngine.options(syntax), in: self.env)
  }

  /// Returns a date-time object of `(lispkit date-time)`. These always have a time and a time
  /// zone; a date without them is midnight in the current time zone.
  private func dateTime(_ date: CellDate) throws -> NativeDateTime {
    var components = date.components
    let timeZone = components.timeZone ?? TimeZone.current
    components.timeZone = timeZone
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone
    guard let moment = calendar.date(from: components) else {
      throw RuntimeError.custom("error", "invalid date $0", [.makeString(date.text)])
    }
    return NativeDateTime(calendar.dateComponents(in: timeZone, from: moment))
  }

  private func loadImage(_ asset: String) throws -> Expr {
    let data = try self.workbook.data(ofAsset: asset)
    #if os(macOS)
    let image = NSImage(data: data)
    #else
    let image = UIImage(data: data)
    #endif
    guard let image else {
      throw RuntimeError.custom("error", "the asset $0 is not an image", [.makeString(asset)])
    }
    return .object(NativeImage(image))
  }

  // MARK: - Formulas

  /// Is the cell at `pos` a formula whose result is not known?
  func isPending(_ pos: CellPosition) -> Bool {
    guard case .some(.formula(_, .none)) = self.contents[pos] else {
      return false
    }
    return true
  }

  /// The formulas whose results are not known, ordered by rows
  var pendingCells: [CellPosition] {
    return self.contents.keys.filter { self.isPending($0) }.sorted()
  }

  /// Computes the formula at `pos` if it is pending. Must not be called while LispKit
  /// evaluates code.
  func compute(_ pos: CellPosition) {
    if case .some(.formula(let formula, .none)) = self.contents[pos] {
      _ = self.cs.evaluate(formula, sheet: self, column: pos.column, row: pos.row)
    }
  }

  /// Makes all formulas pending, e.g. because definitions changed, which are no dependencies.
  func invalidateFormulas() {
    for (pos, content) in self.contents {
      if case .formula(let formula, .some) = content {
        self.contents[pos] = .formula(formula, nil)
        self.changed.insert(pos)
      }
    }
  }

  /// Makes the formulas pending that read one of the cells `changed`, and returns their
  /// positions.
  func invalidate(dependingOn changed: [ObjectIdentifier: Set<CellPosition>]) -> Set<CellPosition> {
    var invalidated: Set<CellPosition> = []
    for (pos, content) in self.contents {
      guard case .formula(let formula, .some(let result)) = content else {
        continue
      }
      let depends = result.dependencies.contains { dependency in
        guard let cells = changed[ObjectIdentifier(dependency.sheet)] else {
          return false
        }
        if case .cell(_, let column, let row) = dependency {
          return cells.contains(CellPosition(column: column, row: row))
        }
        return cells.contains {
          dependency.includes(sheet: dependency.sheet, column: $0.column, row: $0.row)
        }
      }
      if depends {
        self.contents[pos] = .formula(formula, nil)
        invalidated.insert(pos)
      }
    }
    self.changed.formUnion(invalidated)
    return invalidated
  }

  // MARK: - Rows and columns

  /// Moves the cells after rows or columns were inserted or deleted.
  func moveCells(_ change: CSSheetChange) {
    self.changed.formUnion(self.contents.keys)
    self.contents = change.moved(self.contents)
    self.changed.formUnion(self.contents.keys)
  }

  /// Adjusts the references of the formulas after `change` was made to `sheet`. Returns the
  /// new source of the formulas that changed. Formulas whose references cannot be located
  /// stay as they are.
  func adjustFormulas(for change: CSSheetChange, of sheet: EngineSheet) -> [CellPosition: String] {
    var sources: [CellPosition: String] = [:]
    for (pos, content) in self.contents {
      guard case .formula(let formula, _) = content,
            let source = try? formula.adjusted(for: change, sheet: sheet.name,
                                               formulaSheet: self === sheet),
            let adjusted = try? self.makeFormula(source, formula.syntax) else {
        continue
      }
      self.contents[pos] = .formula(adjusted, nil)
      self.changed.insert(pos)
      sources[pos] = source
    }
    return sources
  }

  // MARK: - State for the interface

  /// Returns the cells whose state may have changed since the last call.
  func takeChanges() -> Set<CellPosition> {
    let changed = self.changed
    self.changed = []
    return changed
  }

  /// Returns the state of the cell at `pos`, or nil if it is empty. This evaluates nothing.
  /// `previous` is the last known state of the cell.
  func state(at pos: CellPosition, previous: CellState?) -> CellState? {
    switch self.contents[pos] {
      case .none:
        return nil
      case .value(let value):
        return CellState(text: self.display(value, .cs))
      case .image(let asset):
        return CellState(text: asset)
      case .unavailable(let error):
        return CellState(error: error.message)
      case .formula(_, .none):
        return CellState(text: previous?.text ?? "",
                         dependencies: previous?.dependencies ?? [],
                         isPending: true)
      case .formula(let formula, .some(let result)):
        return CellState(text: result.value.map { self.display($0, formula.syntax) } ?? "",
                         error: result.error?.message,
                         dependencies: result.dependencies.map(\.description))
    }
  }

  private func display(_ value: Expr, _ syntax: CSSyntax) -> String {
    if case .void = value {
      return ""
    }
    return String(self.cs.display(value, syntax: syntax).prefix(CellState.maxLength))
  }
}

///
/// What the interface shows of a cell besides its style. States are copies, so they can be
/// shown while the engine evaluates code.
///
nonisolated struct CellState: Hashable, Sendable {

  /// The longest text shown in a cell
  static let maxLength = 1000

  /// The text of the value. While `isPending` is true, this is the text of the last known
  /// value, which may be outdated.
  var text = ""

  /// The message of the error of a failed formula
  var error: String? = nil

  /// What the formula read, e.g. `Data.A1`
  var dependencies: [String] = []

  /// Does the formula need to be computed?
  var isPending = false
}

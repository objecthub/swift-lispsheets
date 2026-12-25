//
//  WorkbookModel.swift
//  LispSheets
//

import Foundation
import Observation
import LispKit
import LispKitCS

///
/// The state of a workbook for the interface. Scripts and formulas are evaluated on a thread
/// of their own, one job at a time, so the interface stays responsive.
///
/// While a job runs, the engine belongs to it: the model does not touch the engine's sheets,
/// and the interface shows the copies in `sheets`. Changes wait until the engine is free. They
/// interrupt a recalculation, which continues afterwards, but not a script, whose effects
/// cannot be repeated.
///
/// Formulas can call the same procedures as scripts, e.g. `delete-file`. Neither runs in a
/// workbook that comes from a file until the user trusts its code (see `isTrusted`).
///
@Observable
final class WorkbookModel {

  typealias Position = CSGridSheet.Position

  /// The content of a workbook, independent of how it is stored
  struct Contents {
    /// The names of the sheets and their cells as CSV text, with formulas as `=…` or `#=…`
    var sheets: [(name: String, csv: String)] = []
    /// The script, a Scheme program whose definitions the formulas can use
    var script = ""
  }

  nonisolated enum Activity {
    case idle
    case runningScript
    case calculating
  }

  nonisolated enum Status {
    /// The cell is a value, or its formula was computed or has failed
    case current
    /// The formula is going to be computed
    case calculating
    /// The user stopped the formula. It is computed again when it is changed, when the script
    /// runs, or with `recalculate`.
    case stopped
    /// The recalculation was stopped before it reached the formula
    case notCalculated
    /// The formula is not computed until the user trusts the workbook
    case needsTrust
  }

  nonisolated enum ModelError: LocalizedError {
    case notTrusted

    var errorDescription: String? {
      return "The code of this workbook does not run until you trust it."
    }
  }

  /// A copy of a sheet
  struct Sheet {
    let name: String
    fileprivate(set) var cells: [Position: CellState] = [:]
  }

  /// The sheets
  private(set) var sheets: [Sheet] = []

  /// The script
  var script: String

  /// What scripts and formulas printed since the script was started
  private(set) var console = ""

  /// The outcome of the last run of the script
  private(set) var evaluation: SchemeEngine.Evaluation? = nil

  /// What is being evaluated
  private(set) var activity: Activity = .idle

  /// Did the user cancel the activity, which has not ended yet?
  private(set) var isStopping = false

  /// May the script and the formulas run? False for a workbook from a file with code that the
  /// user has not trusted yet.
  private(set) var isTrusted: Bool

  /// Formulas that the user stopped, by identity
  private var stopped: [ObjectIdentifier: CSFormula] = [:]

  @ObservationIgnored private let engine: SchemeEngine
  @ObservationIgnored private let codeTrust: CodeTrust

  /// The running job
  @ObservationIgnored private var job: EvaluationJob? = nil

  /// Actions waiting for the engine, in the order in which they were requested
  @ObservationIgnored private var waiting: [() -> Void] = []
  @ObservationIgnored private var isRunningActions = false

  /// Do pending formulas need to be computed once the engine is free?
  @ObservationIgnored private var needsRecalculation = false

  /// Was the recalculation cancelled for a waiting action rather than by the user?
  @ObservationIgnored private var isInterrupted = false

  @ObservationIgnored private var idleContinuations: [CheckedContinuation<Void, Never>] = []

  /// Creates an empty workbook. Its code is written by the user, so it is trusted.
  init(engine: SchemeEngine, codeTrust: CodeTrust = CodeTrust()) {
    self.engine = engine
    self.codeTrust = codeTrust
    self.script = ""
    self.isTrusted = true
  }

  /// Opens a workbook that comes from a file. If it has no code, or code that the user trusted
  /// before, its script runs and its formulas are computed. Otherwise, nothing runs until
  /// `trust` is called.
  init(engine: SchemeEngine, opening contents: Contents, codeTrust: CodeTrust) throws {
    self.engine = engine
    self.codeTrust = codeTrust
    self.script = contents.script
    self.isTrusted = false
    // Loading compiles formulas, but evaluates nothing
    for (name, csv) in contents.sheets {
      try self.load(name: name, csv: csv)
    }
    let code = self.code
    if code.isEmpty || codeTrust.isTrusted(CodeTrust.fingerprint(of: code)) {
      self.isTrusted = true
      self.runLoadedCode()
    }
  }

  deinit {
    self.job?.cancel()
  }

  // MARK: - Trust

  /// The code of the workbook: the script and the formulas with their positions, for a review
  /// by the user and for recognizing the code again. Empty if there is no code.
  var code: [String] {
    var code: [String] = []
    if !self.script.allSatisfy(\.isWhitespace) {
      code.append(self.script)
    }
    for sheet in self.sheets {
      let formulas = sheet.cells.filter { $0.value.formula != nil }
      for (pos, cell) in formulas.sorted(by: { ($0.key.row, $0.key.column) <
                                               ($1.key.row, $1.key.column) }) {
        code.append("\(sheet.name).\(CSReferenceName.cell(column: pos.column, row: pos.row)): " +
                    cell.input)
      }
    }
    return code
  }

  /// Call this only when the user agreed to run the code of the workbook. The consent is
  /// remembered for exactly this code. It does not cover files that the script loads.
  func trust() {
    guard !self.isTrusted else {
      return
    }
    self.isTrusted = true
    self.rememberTrust()
    self.runLoadedCode()
  }

  /// To be called after the workbook was saved, so that a trusted workbook with changed code
  /// does not need consent when it is opened again.
  func rememberTrust() {
    let code = self.code
    if self.isTrusted && !code.isEmpty {
      self.codeTrust.trust(CodeTrust.fingerprint(of: code))
    }
  }

  private func runLoadedCode() {
    if self.script.allSatisfy(\.isWhitespace) {
      self.needsRecalculation = true
    } else {
      self.waiting.append { self.startScript() }
    }
    self.runWaitingActions()
  }

  // MARK: - Cells

  func status(of pos: Position, sheet index: Int) -> Status {
    guard let cell = self.sheets[index].cells[pos], cell.isPending else {
      return .current
    }
    if !self.isTrusted {
      return .needsTrust
    } else if let formula = cell.formula, self.stopped[ObjectIdentifier(formula)] != nil {
      return .stopped
    }
    return self.activity == .idle || self.isStopping ? .notCalculated : .calculating
  }

  /// Adds a sheet with the content of the CSV text `csv`.
  func addSheet(named name: String, csv: String = "") async throws {
    try await self.change {
      try self.load(name: name, csv: csv)
    }
  }

  /// Sets a cell to `input`, as if it was typed. Throws syntax errors of formulas, which leave
  /// the cell unchanged. Returns when the cell is set; dependent formulas are computed later.
  func setCell(_ input: String, at pos: Position, sheet index: Int) async throws {
    try await self.change {
      try self.engine.workbook.sheets[index].set(input: input, column: pos.column, row: pos.row)
      self.refresh(adding: pos, to: index)
    }
  }

  /// Inserts or deletes rows or columns. Formulas follow the moved cells.
  func apply(_ change: CSSheetChange, toSheet index: Int) async throws {
    try await self.change {
      try self.engine.workbook.sheets[index].apply(change)
      var moved: [Position: CellState] = [:]
      for (pos, cell) in self.sheets[index].cells {
        if let new = change.adjusted(column: pos.column, row: pos.row) {
          moved[Position(column: new.column, row: new.row)] = cell
        }
      }
      self.sheets[index].cells = moved
      self.refresh()
    }
  }

  private func load(name: String, csv: String) throws {
    let sheet = try self.engine.workbook.addSheet(named: name)
    var state = Sheet(name: name)
    defer {
      self.sheets.append(state)
    }
    try sheet.load(csv: csv)
    if let area = sheet.usedArea {
      for row in area.rows {
        for column in area.columns {
          let pos = Position(column: column, row: row)
          state.cells[pos] = CellState.current(at: pos, of: sheet, previous: nil)
        }
      }
    }
  }

  /// Updates the copies of the cells from the sheets of the engine, which must be free.
  private func refresh(adding added: Position? = nil, to index: Int? = nil) {
    var formulas: Set<ObjectIdentifier> = []
    for (i, sheet) in self.engine.workbook.sheets.enumerated() {
      let old = self.sheets[i].cells
      var positions = Set(old.keys)
      if let added, i == index {
        positions.insert(added)
      }
      var cells: [Position: CellState] = [:]
      for pos in positions {
        let cell = CellState.current(at: pos, of: sheet, previous: old[pos])
        cells[pos] = cell
        if let formula = cell?.formula {
          formulas.insert(ObjectIdentifier(formula))
        }
      }
      self.sheets[i].cells = cells
    }
    self.stopped = self.stopped.filter { formulas.contains($0.key) }
  }

  // MARK: - Evaluation

  /// Runs the script and then computes all formulas, since definitions are no dependencies.
  /// Returns when the script has been started. Throws if the workbook is not trusted.
  func runScript() async throws {
    guard self.isTrusted else {
      throw ModelError.notTrusted
    }
    try await self.whenFree {
      self.startScript()
    }
  }

  /// Computes all formulas again, including stopped formulas. Throws if the workbook is not
  /// trusted.
  func recalculate() async throws {
    guard self.isTrusted else {
      throw ModelError.notTrusted
    }
    try await self.change {
      self.stopped = [:]
      self.engine.workbook.invalidateFormulas()
      self.refresh()
    }
  }

  /// Stops the script or the recalculation. After a script, the formulas are still computed.
  func stop() {
    guard let job = self.job else {
      return
    }
    self.isStopping = true
    job.cancel()
  }

  /// Returns when nothing is being evaluated and nothing waits for the engine.
  func waitUntilIdle() async {
    guard self.activity != .idle else {
      return
    }
    await withCheckedContinuation { continuation in
      self.idleContinuations.append(continuation)
    }
  }

  /// Performs a change of the sheets when the engine is free, and then computes the pending
  /// formulas.
  private func change(_ change: @escaping () throws -> Void) async throws {
    try await self.whenFree {
      try change()
      self.needsRecalculation = true
    }
  }

  /// Performs `action` when the engine is free: right away, or after the running job.
  private func whenFree(_ action: @escaping () throws -> Void) async throws {
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
      self.waiting.append {
        continuation.resume(with: Result { try action() })
      }
      if self.activity == .calculating, let job = self.job {
        self.isInterrupted = true
        job.cancel()
      }
      self.runWaitingActions()
    }
  }

  private func runWaitingActions() {
    guard !self.isRunningActions else {
      return
    }
    self.isRunningActions = true
    while self.activity == .idle && !self.waiting.isEmpty {
      self.waiting.removeFirst()()
    }
    self.isRunningActions = false
    if self.activity == .idle && self.needsRecalculation {
      self.needsRecalculation = false
      self.startRecalculation()
    }
    if self.activity == .idle {
      let continuations = self.idleContinuations
      self.idleContinuations = []
      continuations.forEach { $0.resume() }
    }
  }

  private func startScript() {
    self.stopped = [:]
    self.engine.workbook.invalidateFormulas()
    self.refresh()
    self.evaluation = nil
    let run = ScriptRun(engine: self.engine, source: self.script)
    self.start(.runningScript, work: { run.run($0) }, update: { _ in }, completion: { model in
      model.evaluation = run.evaluation
      // Formulas that the script read were computed while it was still defining procedures
      model.engine.workbook.invalidateFormulas()
      model.refresh()
      model.needsRecalculation = true
    })
  }

  private func startRecalculation() {
    guard self.isTrusted else {
      return
    }
    var targets: [Recalculation.Target] = []
    for (i, sheet) in self.engine.workbook.sheets.enumerated() {
      let pending = self.sheets[i].cells.filter { (_, cell) in
        cell.isPending && cell.formula.map { self.stopped[ObjectIdentifier($0)] == nil } ?? false
      }
      targets.append(contentsOf: pending.keys
        .sorted { ($0.row, $0.column) < ($1.row, $1.column) }
        .map { Recalculation.Target(sheetIndex: i, sheet: sheet, position: $0) })
    }
    guard !targets.isEmpty else {
      return
    }
    let recalculation = Recalculation(targets: targets)
    self.start(.calculating, work: { recalculation.run($0) }, update: { model in
      for (target, cell) in recalculation.takeResults() {
        model.sheets[target.sheetIndex].cells[target.position] = cell
      }
    }, completion: { model in
      if model.isStopping {
        if let formula = recalculation.interrupted {
          model.stopped[ObjectIdentifier(formula)] = formula
        }
      } else if model.isInterrupted {
        model.needsRecalculation = true
      }
    })
  }

  /// Starts a job. While it runs, `update` is called regularly to show its progress, and once
  /// more before `completion`.
  private func start(_ activity: Activity,
                     work: @escaping @Sendable (EvaluationJob) -> Void,
                     update: @escaping (WorkbookModel) -> Void,
                     completion: @escaping (WorkbookModel) -> Void) {
    let job = EvaluationJob(engine: self.engine)
    self.job = job
    self.activity = activity
    // The tasks do not retain the model while the job runs, so that closing a workbook
    // releases the model, which cancels the job
    let progress = Task { [weak self] in
      while true {
        try? await Task.sleep(for: .milliseconds(50))
        guard !Task.isCancelled, let self else {
          return
        }
        update(self)
        self.updateConsole()
      }
    }
    Task { [weak self] in
      await job.run(work)
      progress.cancel()
      guard let self else {
        return
      }
      update(self)
      self.updateConsole()
      completion(self)
      self.job = nil
      self.activity = .idle
      self.isStopping = false
      self.isInterrupted = false
      self.runWaitingActions()
    }
  }

  private func updateConsole() {
    let output = self.engine.output
    if output != self.console {
      self.console = output
    }
  }
}

///
/// A run of a script, the work of an `EvaluationJob`
///
nonisolated private final class ScriptRun: @unchecked Sendable {
  private let engine: SchemeEngine
  private let source: String

  /// The outcome; read it only after the job has ended
  private(set) var evaluation: SchemeEngine.Evaluation? = nil

  init(engine: SchemeEngine, source: String) {
    self.engine = engine
    self.source = source
  }

  func run(_ job: EvaluationJob) {
    let stopped = "The script was stopped."
    guard !job.isCancelled else {
      self.evaluation = SchemeEngine.Evaluation(output: "", value: nil, error: stopped)
      return
    }
    let evaluation = self.engine.evaluate(self.source)
    if evaluation.error != nil && job.isCancelled {
      self.evaluation = SchemeEngine.Evaluation(output: evaluation.output, value: nil,
                                                error: stopped)
    } else {
      self.evaluation = evaluation
    }
  }
}

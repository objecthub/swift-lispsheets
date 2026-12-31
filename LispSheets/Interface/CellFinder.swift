//
//  CellFinder.swift
//  LispSheets
//

import Observation
import SwiftUI

///
/// The state of the find bar of a window: what the user is looking for, and the cells that were
/// found
///
@Observable
final class CellFinder {

  /// Where to search
  enum Scope: Hashable {
    case sheet
    case selection
    case allSheets
  }

  /// What the grid shows of a cell that was found
  enum Highlight: Equatable {
    case content
    /// Only what the cell shows matches, so nothing can be replaced
    case shownText
  }

  /// What determines the result
  private struct Request: Equatable {
    let query: Query
    let version: Int
    let stateVersion: Int
    /// Another view can hide other cells.
    let viewVersion: Int

    init(_ query: Query, _ model: WorkbookModel) {
      self.query = query
      self.version = model.version
      self.stateVersion = model.stateVersion
      self.viewVersion = model.viewVersion
    }
  }

  /// What the user has chosen
  struct Query: Equatable {
    var text = ""
    var options = CellSearch.Options()
    /// Nil for all sheets
    var sheet: SheetID? = nil
    var area: StyleArea? = nil
  }

  /// Is the bar visible?
  var isActive = false
  var showsReplace = false
  var text = ""
  var replacement = ""
  var options = CellSearch.Options()
  /// Does the first match follow after the last one?
  var wrapsAround = true
  private(set) var scope = Scope.sheet

  /// The cells that are searched with the scope `selection`
  private(set) var selection: (sheet: SheetID, cells: GridSelection)? = nil

  private(set) var result = CellSearch.Result()

  /// The indices of the matches
  private var indices: [SheetID: [CellPosition: Int]] = [:]

  /// Why the text is not valid
  private(set) var error: String? = nil

  /// What the last replacement has done
  var message: String? = nil

  /// Is a replacement running, or waiting for a program?
  var isReplacing = false

  /// The last searches and replacements
  @ObservationIgnored let history: SearchHistory

  /// What was found, until something else is searched
  @ObservationIgnored private(set) var search: CellSearch? = nil
  @ObservationIgnored private var lastRequest: Request? = nil
  /// Is the first match selected when the bar opens, and not only after the text has changed?
  @ObservationIgnored private var showsFirstMatch = false
  @ObservationIgnored private var nextRequest: Request? = nil
  @ObservationIgnored private var task: Task<Void, Never>? = nil
  /// Is called once after the text or the options have changed
  @ObservationIgnored private var found: (() -> Void)? = nil

  init(history: SearchHistory = .shared) {
    self.history = history
  }

  var matches: [CellSearch.Match] {
    return self.result.matches
  }

  func setScope(_ scope: Scope, sheet: SheetID?, selection: GridSelection?) {
    self.scope = scope
    self.selection = nil
    if scope == .selection, let sheet, let selection {
      self.selection = (sheet, selection)
    }
  }

  /// What to search while `sheet` is visible
  func query(sheet: SheetID?) -> Query {
    return Query(text: self.text, options: self.options,
                 sheet: self.scope == .allSheets ? nil : self.selection?.sheet ?? sheet,
                 area: self.selection?.cells.styleArea)
  }

  func open(showsMatch: Bool) {
    self.showsFirstMatch = showsMatch
    self.isActive = true
  }

  /// Searches again if something has changed. `found` is called with the first result after the user
  /// has changed what to search, but not after choosing another sheet. If only the workbook changes,
  /// a search that is running ends first, since there would never be a result while many formulas
  /// are being computed.
  func update(_ query: Query, _ model: WorkbookModel, found: @escaping () -> Void) {
    let request = Request(query, model)
    guard self.isActive, request != self.lastRequest else {
      return
    }
    if self.lastRequest?.query != query {
      self.task?.cancel()
      self.task = nil
      self.message = nil
      let last = self.lastRequest?.query
      let isNew = last.map {
        $0.text != query.text || $0.options != query.options || $0.area != query.area ||
          ($0.sheet == nil) != (query.sheet == nil)
      } ?? self.showsFirstMatch
      self.found = isNew ? found : self.found
    } else if self.task != nil {
      self.nextRequest = request
      return
    }
    self.start(request, model)
  }

  private func start(_ request: Request, _ model: WorkbookModel) {
    self.lastRequest = request
    self.nextRequest = nil
    self.error = nil
    do {
      self.search = try CellSearch(request.query.text, request.query.options)
    } catch {
      self.search = nil
      self.error = error.localizedDescription
    }
    guard let search = self.search else {
      self.show(CellSearch.Result())
      self.found = nil
      return
    }
    let sources = model.searchSources(sheet: request.query.sheet, area: request.query.area)
    let settings = model.workbook.settings
    self.task = Task {
      let task = Task.detached {
        search.result(in: sources, settings: settings)
      }
      let result = await withTaskCancellationHandler {
        await task.value
      } onCancel: {
        task.cancel()
      }
      guard !Task.isCancelled else {
        return
      }
      self.task = nil
      self.show(result)
      let found = self.found
      self.found = nil
      found?()
      if self.nextRequest != nil {
        // The workbook has changed meanwhile, perhaps more than once
        self.start(Request(request.query, model), model)
      }
    }
  }

  private func show(_ result: CellSearch.Result) {
    guard result != self.result else {
      return
    }
    var indices: [SheetID: [CellPosition: Int]] = [:]
    for (index, match) in result.matches.enumerated() {
      indices[match.sheet, default: [:]][match.position] = index
    }
    self.result = result
    self.indices = indices
  }

  // MARK: - History

  /// What the history has to know about the text and the options
  private var currentSearch: SearchHistory.Search {
    return SearchHistory.Search(
      text: self.text, matchesCase: self.options.matchesCase, kind: self.options.kind,
      wrapsAround: self.wrapsAround)
  }

  /// Remembers the search when the user does something with it, not while typing.
  func recordSearch() {
    if self.error == nil {
      self.history.add(self.currentSearch)
    }
  }

  func recordReplacement() {
    if self.error == nil {
      self.history.add(self.currentSearch)
      self.history.add(SearchHistory.Replacement(search: self.currentSearch,
                                                 text: self.replacement))
    }
  }

  /// Searches the text as before. Where to search stays as it is.
  func use(_ search: SearchHistory.Search) {
    self.text = search.text
    self.options.matchesCase = search.matchesCase
    self.options.kind = search.kind
    self.wrapsAround = search.wrapsAround
  }

  /// Searches the text as before, and gets ready to replace it.
  func use(_ replacement: SearchHistory.Replacement) {
    self.use(replacement.search)
    self.replacement = replacement.text
    self.showsReplace = true
  }

  /// Closes the bar. The next search starts with the same text.
  func close() {
    self.task?.cancel()
    self.task = nil
    self.found = nil
    self.lastRequest = nil
    self.nextRequest = nil
    self.search = nil
    self.error = nil
    self.message = nil
    self.isActive = false
    self.setScope(.sheet, sheet: nil, selection: nil)
    self.show(CellSearch.Result())
  }

  // MARK: - Matches

  /// The index of the match in a cell; nil if the cell does not match
  func index(of pos: CellPosition, sheet: SheetID) -> Int? {
    return self.indices[sheet]?[pos]
  }

  func highlight(of pos: CellPosition, sheet: SheetID) -> Highlight? {
    return self.index(of: pos, sheet: sheet).map {
      self.matches[$0].canReplace ? .content : .shownText
    }
  }

  /// Returns the next or previous match, seen from a cell. After the last one, the first one
  /// follows if `wrapsAround` is true, or else there is none. `sheets` are all sheets in their
  /// order. If `includesCell` is true, the cell itself can be the next match.
  func match(after pos: CellPosition,
             sheet: SheetID,
             sheets: [SheetID],
             isForward: Bool = true,
             includesCell: Bool = false) -> CellSearch.Match? {
    let order = Dictionary(uniqueKeysWithValues: sheets.enumerated().map { ($1, $0) })
    let start = order[sheet] ?? 0
    func isBehind(_ match: CellSearch.Match) -> Bool {
      let index = order[match.sheet] ?? 0
      return index != start ? index > start : match.position > pos
    }
    if includesCell, let index = self.index(of: pos, sheet: sheet) {
      return self.matches[index]
    }
    if isForward {
      return self.matches.first(where: isBehind) ?? (self.wrapsAround ? self.matches.first : nil)
    }
    let previous = self.matches.last { match in
      !isBehind(match) && (match.sheet != sheet || match.position != pos)
    }
    return previous ?? (self.wrapsAround ? self.matches.last : nil)
  }
}

//
//  FindBar.swift
//  LispSheets
//

import SwiftUI
#if os(macOS)
import AppKit
#endif

///
/// What the submenu Find and the find bar can do
///
enum FindAction {
  case find
  case replace
  case next
  case previous
  /// Searches the content of the active cell
  case useSelection
}

///
/// The bar above the grid for finding and replacing text in cells
///
struct FindBar: View {

  enum Action {
    case next
    case previous
    case replace
    case replaceAll
    case close
  }

  let model: WorkbookModel
  @Bindable var finder: CellFinder
  let sheet: SheetID
  let selection: GridSelection
  @FocusState.Binding var focus: WorkbookView.Field?
  let isEditable: Bool
  let perform: (Action) -> Void

  @State private var width: CGFloat = 1000
  @State private var matchButtonsWidth: CGFloat = 0
  @State private var controlsWidth: CGFloat = 0
  /// The height of the message in the space beside the buttons for replacing
  @State private var messageHeight: CGFloat = 0

  private static let spacing: CGFloat = 8

  /// With less space, only the buttons for the matches stay beside the text
  private static let minWidth: CGFloat = 700

  private static let expressionImage = "curlybraces"

  /// The index of the match that is selected
  private var index: Int? {
    return self.finder.index(of: self.selection.active, sheet: self.sheet)
  }

  private var showsReplace: Bool {
    return self.finder.showsReplace && self.isEditable
  }

  private var isNarrow: Bool {
    return self.width < FindBar.minWidth
  }

  var body: some View {
    let layout = self.isNarrow ? AnyLayout(VStackLayout(alignment: .leading)) :
      AnyLayout(HStackLayout(spacing: FindBar.spacing))
    VStack(alignment: .leading, spacing: 6) {
      layout {
        HStack(spacing: FindBar.spacing) {
          self.textField
          self.matchButtons
            .fixedSize()
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: {
              self.matchButtonsWidth = $0
            }
        }
        self.controls
          .fixedSize(horizontal: !self.isNarrow, vertical: true)
          .onGeometryChange(for: CGFloat.self) { $0.size.width } action: {
            self.controlsWidth = $0
          }
      }
      if self.showsReplace {
        HStack(spacing: FindBar.spacing) {
          self.replaceField
          if self.isNarrow {
            self.replaceButtons
              .fixedSize()
          } else {
            HStack(spacing: FindBar.spacing) {
              self.replaceButtons
                .fixedSize()
              self.messageBeside
            }
            // The field is as wide as the one above
            .frame(width: self.matchButtonsWidth + FindBar.spacing + self.controlsWidth,
                   alignment: .leading)
          }
        }
      }
      if self.message != nil && !(self.showsReplace && self.fitsBeside) {
        self.messageText
          .padding(.leading, 10)
      }
    }
    .padding(8)
    // Without a minimum, the bar would never get narrow if the wide one does not fit
    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
    .background(.bar)
    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: {
      self.width = $0
    }
    .onKeyPress(.escape) {
      self.perform(.close)
      return .handled
    }
  }

  private var textField: some View {
    HStack(spacing: 6) {
      self.searchMenu
      TextField("Find", text: self.$finder.text)
        .textFieldStyle(.plain)
        .focused(self.$focus, equals: .find)
        .onKeyPress(keys: [.return]) { press in
          guard press.modifiers.contains(.shift) else {
            return .ignored
          }
          self.perform(.previous)
          return .handled
        }
        .onSubmit {
          self.perform(.next)
        }
      if self.finder.options.kind == .regularExpression {
        // This is hidden in the menu, but often the reason why something is not found
        Image(systemName: FindBar.expressionImage)
          .font(.caption)
          .foregroundStyle(.secondary)
          .help("Regular Expression")
          .accessibilityLabel("Regular Expression")
      }
      Text(verbatim: self.count)
        .font(.callout.monospacedDigit())
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .fixedSize()
      if !self.finder.text.isEmpty {
        Button("Clear", systemImage: "xmark.circle.fill") {
          self.finder.text = ""
          self.focus = .find
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .help("Clear the text")
      }
    }
    .modifier(FindFieldStyle(isFocused: self.focus == .find))
  }

  private var messageText: some View {
    Text(verbatim: self.message ?? "")
      .font(.caption)
      .foregroundStyle(self.finder.error == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.red))
      .fixedSize(horizontal: false, vertical: true)
  }

  /// The message beside the buttons for replacing. If it is higher than they are, it is hidden, and
  /// there is another one below.
  private var messageBeside: some View {
    self.messageText
      .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
        self.messageHeight = $0
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .frame(height: FieldStyle.height)
      .opacity(self.fitsBeside ? 1 : 0)
      .accessibilityHidden(!self.fitsBeside)
  }

  private var fitsBeside: Bool {
    return !self.isNarrow && self.messageHeight <= FieldStyle.height + 2
  }

  private var matchButtons: some View {
    ControlGroup {
      self.button("Previous Match", "chevron.left", .previous)
      self.button("Next Match", "chevron.right", .next)
    }
    .disabled(self.finder.matches.isEmpty)
  }

  /// Where to search, and the other buttons
  private var controls: some View {
    HStack(spacing: FindBar.spacing) {
      Toggle(isOn: self.$finder.options.includesFormulas) {
        // As high as the text of the other buttons
        Image(systemName: "function")
          .frame(minHeight: 16)
      }
      .toggleStyle(.button)
      .fixedSize()
      .help("Search in formulas, too")
      .accessibilityLabel("Search in formulas, too")
      self.scope
      if self.isNarrow {
        Spacer(minLength: 0)
      }
      Button("Done") {
        self.perform(.close)
      }
      .fixedSize()
      if self.isEditable {
        Toggle("Replace", isOn: self.$finder.showsReplace)
          #if os(macOS)
          .toggleStyle(.checkbox)
          #else
          .toggleStyle(.button)
          #endif
          .fixedSize()
          .help("Show or hide the field for replacing")
      }
    }
  }

  private var replaceField: some View {
    TextField("Replace with", text: self.$finder.replacement)
      .textFieldStyle(.plain)
      .focused(self.$focus, equals: .replacement)
      .onSubmit {
        if self.canReplace {
          self.perform(.replace)
        }
      }
      .modifier(FindFieldStyle(isFocused: self.focus == .replacement))
  }

  private var replaceButtons: some View {
    HStack {
      Button("Replace") {
        self.perform(.replace)
      }
      .disabled(!self.canReplace)
      Button("Replace All") {
        self.perform(.replaceAll)
      }
      .disabled(self.finder.isReplacing || !self.finder.matches.contains(where: \.canReplace))
    }
  }

  /// Can something in the selected cell be replaced?
  private var canReplace: Bool {
    return !self.finder.isReplacing &&
      self.index.map { self.finder.matches[$0].canReplace } ?? false
  }

  // MARK: - Menu

  /// The options, and what the user has searched before
  private var searchMenu: some View {
    Menu {
      Toggle("Ignore Case", isOn: Binding {
        !self.finder.options.matchesCase
      } set: {
        self.finder.options.matchesCase = !$0
      })
      Toggle("Wrap Around", isOn: self.$finder.wrapsAround)
      Divider()
      Picker("Match", selection: self.$finder.options.kind) {
        Text("Contains")
          .tag(CellSearch.Kind.contains)
        Text("Starts With")
          .tag(CellSearch.Kind.startsWith)
        Text("Full Word")
          .tag(CellSearch.Kind.fullWord)
        Text("Whole Cell")
          .tag(CellSearch.Kind.wholeCell)
        Text("Regular Expression")
          .tag(CellSearch.Kind.regularExpression)
      }
      .pickerStyle(.inline)
      .labelsHidden()
      Divider()
      self.recentSearches
      if self.isEditable {
        self.recentReplacements
      }
      Button("Clear Recent") {
        self.finder.history.clear()
      }
      .disabled(self.finder.history.searches.isEmpty && self.finder.history.replacements.isEmpty)
    } label: {
      HStack(spacing: 2) {
        Image(systemName: "magnifyingglass")
        Image(systemName: "chevron.down")
          .font(.system(size: 8, weight: .semibold))
      }
      .foregroundStyle(.secondary)
      .contentShape(.rect)
    }
    .menuStyle(.button)
    .buttonStyle(.plain)
    .menuIndicator(.hidden)
    .fixedSize()
    .help("Options and recent searches")
    .accessibilityLabel("Options and recent searches")
  }

  private var recentSearches: some View {
    Menu("Recent Searches") {
      ForEach(self.finder.history.searches, id: \.self) { search in
        self.recentItem(FindBar.title(search.text, maxLength: 40), search) {
          self.finder.use(search)
          self.focus = .find
        }
      }
    }
    .disabled(self.finder.history.searches.isEmpty)
  }

  private var recentReplacements: some View {
    Menu("Recent Replacements") {
      ForEach(self.finder.history.replacements, id: \.self) { replacement in
        let old = FindBar.title(replacement.search.text, maxLength: 30)
        let new = replacement.text.isEmpty ? String(localized: "(nothing)") :
          FindBar.title(replacement.text, maxLength: 30)
        self.recentItem("\(old) → \(new)", replacement.search) {
          self.finder.use(replacement)
          // The field may exist only after the next update of the views
          Task {
            self.focus = .replacement
          }
        }
        .accessibilityLabel("Replace \(old) with \(new)")
      }
    }
    .disabled(self.finder.history.replacements.isEmpty)
  }

  /// A menu item, with a symbol if the text is a regular expression
  private func recentItem(_ title: String,
                          _ search: SearchHistory.Search,
                          action: @escaping () -> Void) -> some View {
    Button(action: action) {
      if search.kind == .regularExpression {
        Label(title, systemImage: FindBar.expressionImage)
      } else {
        Text(verbatim: title)
      }
    }
  }

  /// Returns the text for the title of a menu item, which has one line.
  private static func title(_ text: String, maxLength: Int) -> String {
    let line = text.replacing(/\s+/, with: " ")
    return line.count > maxLength ? line.prefix(maxLength - 1) + "…" : line
  }

  private func button(_ title: LocalizedStringKey,
                      _ systemImage: String,
                      _ action: Action) -> some View {
    Button(title, systemImage: systemImage) {
      self.perform(action)
    }
    .labelStyle(.iconOnly)
    .help(title)
  }

  private var scope: some View {
    #if os(macOS)
    self.scopePicker
      .labelsHidden()
      .pickerStyle(.menu)
    #else
    // The label of a picker would get several lines if there is little space
    Menu {
      self.scopePicker
        .pickerStyle(.inline)
        .labelsHidden()
    } label: {
      HStack(spacing: 4) {
        self.title(self.finder.scope)
          .lineLimit(1)
        Image(systemName: "chevron.up.chevron.down")
          .imageScale(.small)
      }
    }
    .accessibilityLabel("Search in")
    .accessibilityValue(self.title(self.finder.scope))
    #endif
  }

  private var scopePicker: some View {
    Picker("Search in", selection: Binding {
      self.finder.scope
    } set: {
      self.finder.setScope($0, sheet: self.sheet, selection: self.selection)
    }) {
      ForEach([CellFinder.Scope.sheet, .selection, .allSheets], id: \.self) {
        self.title($0)
          .tag($0)
      }
    }
  }

  private func title(_ scope: CellFinder.Scope) -> Text {
    switch scope {
      case .sheet:
        return Text("This Sheet")
      case .selection:
        // The chosen cells do not follow the matches. The name of the active cell must not be
        // here, since the selector is as wide as its widest item.
        return self.finder.selection.map { Text("Selection \($0.cells.name)") } ?? Text("Selection")
      case .allSheets:
        return Text("All Sheets")
    }
  }

  private var count: String {
    let count = self.finder.matches.count
    if self.finder.text.isEmpty || self.finder.error != nil {
      return ""
    } else if count == 0 {
      return String(localized: "Not found")
    } else if let index = self.index {
      return String(localized: "\(index + 1) of \(count)")
    }
    return String(localized: "\(count) found")
  }

  /// What the user should know about the result
  private var message: String? {
    if let message = self.finder.error ?? self.finder.message {
      return message
    }
    var parts: [String] = []
    if self.showsReplace, let index = self.index, !self.finder.matches[index].canReplace {
      let cell = self.model.workbook[sheet: self.sheet]?.cells[self.selection.active]
      if case .formula = cell?.content {
        parts.append(self.finder.options.includesFormulas ?
          String(localized: "Only the result of this formula matches.") :
          String(localized: """
            Only the result matches. Turn on “ƒ(x)” to search the formula, too.
            """))
      } else {
        parts.append(String(localized: """
          Only the format of this value matches.
          """))
      }
    }
    if self.finder.result.hiddenCount > 0 {
      parts.append(String(localized: "\(self.finder.result.hiddenCount) more in hidden cells."))
    }
    return parts.isEmpty ? nil : parts.joined(separator: " ")
  }

  private struct FindFieldStyle: ViewModifier {
    let isFocused: Bool

    func body(content: Content) -> some View {
      content
        .autocorrectionDisabled()
        #if os(iOS)
        .textInputAutocapitalization(.never)
        #endif
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .frame(minHeight: FieldStyle.height)
        .modifier(FieldStyle(isFocused: self.isFocused))
    }
  }
}

extension WorkbookModel.ReplaceOutcome {

  /// What the user should know. `shownCount` cells match only in what they show, and `hiddenCount`
  /// cells are hidden.
  func message(shownCount: Int, hiddenCount: Int) -> String {
    var parts = [self.count == 1 ? String(localized: "Replaced in 1 cell.") :
                   String(localized: "Replaced in \(self.count) cells.")]
    if self.invalidCount == 1 {
      parts.append(String(localized: "1 formula stays, since it would not be valid."))
    } else if self.invalidCount > 1 {
      parts.append(String(localized:
        "\(self.invalidCount) formulas stay, since they would not be valid."))
    }
    if shownCount == 1 {
      parts.append(String(localized: "1 cell matches only in what it shows."))
    } else if shownCount > 1 {
      parts.append(String(localized: "\(shownCount) cells match only in what they show."))
    }
    if hiddenCount == 1 {
      parts.append(String(localized: "1 hidden cell was not changed."))
    } else if hiddenCount > 1 {
      parts.append(String(localized: "\(hiddenCount) hidden cells were not changed."))
    }
    return parts.joined(separator: " ")
  }
}

///
/// What the submenu Find can do with the sheet of the window in front
///
struct FindMenu {
  /// While the user is typing a formula, it would have to be finished first
  let isEnabled: Bool
  let isEditable: Bool
  let perform: (FindAction) -> Void
}

///
/// The submenu Find of the menu Edit. In programs and in the console, it is about their text.
///
struct FindCommands: Commands {
  @FocusedValue(\.findMenu) private var menu

  var body: some Commands {
    CommandGroup(replacing: .textEditing) {
      Menu("Find") {
        self.button("Find…", .find)
          .keyboardShortcut("f")
        self.button("Find and Replace…", .replace)
          .keyboardShortcut("f", modifiers: [.command, .option])
        self.button("Find Next", .next)
          .keyboardShortcut("g")
        self.button("Find Previous", .previous)
          .keyboardShortcut("g", modifiers: [.command, .shift])
        self.button("Use Selection for Find", .useSelection)
          .keyboardShortcut("e")
      }
    }
  }

  private func button(_ title: LocalizedStringKey, _ action: FindAction) -> some View {
    Button(title) {
      #if os(macOS)
      if FindCommands.performInText(action) {
        return
      }
      #endif
      self.menu?.perform(action)
    }
    .disabled(self.isDisabled(action))
  }

  private func isDisabled(_ action: FindAction) -> Bool {
    guard let menu = self.menu else {
      #if os(macOS)
      // There may be a program
      return false
      #else
      return true
      #endif
    }
    return !menu.isEnabled || action == .replace && !menu.isEditable
  }

  #if os(macOS)
  /// Performs the action in the text view that has the focus. Returns false if there is none with a
  /// find bar.
  private static func performInText(_ action: FindAction) -> Bool {
    guard let responder = NSApp.keyWindow?.firstResponder as? NSView else {
      return false
    }
    var client = responder as? NSTextView
    if client?.usesFindBar != true {
      // In a find bar, its text field has the focus
      client = sequence(first: responder, next: \.superview)
        .first { ($0 as? NSScrollView)?.isFindBarVisible ?? false }
        .flatMap { ($0 as? NSScrollView)?.documentView as? NSTextView }
    }
    guard let client, client.usesFindBar else {
      return false
    }
    let item = NSMenuItem()
    let textAction: NSTextFinder.Action
    switch action {
      case .find:
        textAction = .showFindInterface
      case .replace:
        textAction = client.isEditable ? .showReplaceInterface : .showFindInterface
      case .next:
        textAction = .nextMatch
      case .previous:
        textAction = .previousMatch
      case .useSelection:
        textAction = .setSearchString
    }
    item.tag = textAction.rawValue
    client.performTextFinderAction(item)
    return true
  }
  #endif
}

extension FocusedValues {
  private struct FindMenuKey: FocusedValueKey {
    typealias Value = FindMenu
  }

  /// Finds text in the visible sheet of the active window
  var findMenu: FindMenu? {
    get { self[FindMenuKey.self] }
    set { self[FindMenuKey.self] = newValue }
  }
}

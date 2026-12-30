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

  /// With less space, the options are below the text
  private static let minWidth: CGFloat = 640

  /// The index of the match that is selected
  private var index: Int? {
    return self.finder.index(of: self.selection.active, sheet: self.sheet)
  }

  private var showsReplace: Bool {
    return self.finder.showsReplace && self.isEditable
  }

  var body: some View {
    let layout = self.width < FindBar.minWidth ? AnyLayout(VStackLayout(alignment: .leading)) :
      AnyLayout(HStackLayout())
    VStack(alignment: .leading, spacing: 8) {
      layout {
        HStack {
          self.textField
          self.button("Previous Match", "chevron.left", .previous)
            .disabled(self.finder.matches.isEmpty)
          self.button("Next Match", "chevron.right", .next)
            .disabled(self.finder.matches.isEmpty)
        }
        HStack {
          self.options
          self.scope
          if self.isEditable {
            Toggle("Replace", isOn: self.$finder.showsReplace)
              .toggleStyle(.button)
              .help("Show or hide the field for replacing")
          }
          Button("Done") {
            self.perform(.close)
          }
        }
        .fixedSize()
      }
      if self.showsReplace {
        self.replaceFields
      }
      if let message = self.message {
        Text(verbatim: message)
          .font(.caption)
          .foregroundStyle(self.finder.error == nil ? AnyShapeStyle(.secondary) :
                             AnyShapeStyle(.red))
          .fixedSize(horizontal: false, vertical: true)
      }
    }
    .padding(8)
    .frame(maxWidth: .infinity, alignment: .leading)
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
    HStack(spacing: 4) {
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
      Text(verbatim: self.count)
        .font(.callout.monospacedDigit())
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .fixedSize()
    }
    .modifier(FieldStyle())
  }

  private var replaceFields: some View {
    HStack {
      TextField("Replace with", text: self.$finder.replacement)
        .textFieldStyle(.plain)
        .focused(self.$focus, equals: .replacement)
        .onSubmit {
          if self.canReplace {
            self.perform(.replace)
          }
        }
        .modifier(FieldStyle())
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

  private var options: some View {
    HStack(spacing: 4) {
      self.option("Match Case", "textformat", self.$finder.options.matchesCase)
      self.option("Whole Cell", "arrow.left.and.line.vertical.and.arrow.right",
                  self.$finder.options.matchesWholeCell)
      self.option("Regular Expression", "curlybraces", self.$finder.options.isRegularExpression)
      self.option("Formulas", "function", self.$finder.options.includesFormulas)
    }
  }

  private func option(_ title: LocalizedStringKey,
                      _ systemImage: String,
                      _ isOn: Binding<Bool>) -> some View {
    Toggle(title, systemImage: systemImage, isOn: isOn)
      .toggleStyle(.button)
      .labelStyle(.iconOnly)
      .help(title)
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
    Picker("Search in", selection: Binding {
      self.finder.scope
    } set: {
      self.finder.setScope($0, sheet: self.sheet, selection: self.selection)
    }) {
      Text("This Sheet")
        .tag(CellFinder.Scope.sheet)
      // The selection does not follow the matches
      Text("Selection \((self.finder.selection?.cells ?? self.selection).name)")
        .tag(CellFinder.Scope.selection)
      Text("All Sheets")
        .tag(CellFinder.Scope.allSheets)
    }
    .labelsHidden()
    .pickerStyle(.menu)
    .fixedSize()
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
            This is the result of a formula. The option “Formulas” also searches the formula \
            itself.
            """))
      } else {
        parts.append(String(localized: """
          Only the format of this value matches, so there is nothing to replace.
          """))
      }
    }
    if self.finder.result.hiddenCount > 0 {
      parts.append(String(localized: "\(self.finder.result.hiddenCount) more in hidden cells."))
    }
    return parts.isEmpty ? nil : parts.joined(separator: " ")
  }

  private struct FieldStyle: ViewModifier {
    func body(content: Content) -> some View {
      content
        .autocorrectionDisabled()
        #if os(iOS)
        .textInputAutocapitalization(.never)
        #endif
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(.background, in: .rect(cornerRadius: 6))
        .overlay {
          RoundedRectangle(cornerRadius: 6)
            .strokeBorder(.separator)
            .allowsHitTesting(false)
        }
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

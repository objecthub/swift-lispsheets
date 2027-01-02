//
//  SidebarView.swift
//  LispSheets
//

#if os(macOS)
import SwiftUI
import UniformTypeIdentifiers

///
/// Something that the user can do with the parts of a workbook, from the sidebar, the toolbar or
/// the menu Insert
///
enum WorkbookAction {
  case addSheet
  case duplicate(WorkbookItem)
  case deleteSheet(SheetID)
  case rename(WorkbookItem, String)
  /// Moves an item to a position among its siblings (see `WorkbookModel.move`).
  case move(WorkbookItem, Int)
  /// Without a sheet, it is the one that was visible last.
  case importTable(SheetID? = nil)
  /// Adds a table that is read from the asset with this name.
  case addTableFromAsset(String, SheetID? = nil)
  case addTableFromCells(SheetID? = nil)
  case addTableFromProgram(SheetID? = nil)
  case deleteTable(TableID, SheetID, includingAsset: Bool)
  /// Adds a view without filters. Without a sheet, it is the one that was visible last.
  case addView(SheetID?)
  case deleteView(ViewID, SheetID)
  case addProgram
  case addLibrary
  case deleteCode(WorkbookBundle.Part)
  /// Adds rows or columns at the end of the visible sheet, after asking for their number.
  case addRows
  case addColumns
  case insertImage
  case insertButton
  case insertCheckboxes
}

///
/// The sidebar with everything that a workbook contains: its sheets with their tables and views,
/// the programs and libraries, and the assets
///
struct SidebarView: View {
  let model: WorkbookModel
  /// What the main view shows
  let item: WorkbookItem?
  /// The identity of the selected asset. The main view then still shows `item`.
  @Binding var assetID: String?
  let isEditable: Bool
  /// Is the user typing a formula? The user can still choose and add sheets for it. Everything that
  /// would have to finish it first is disabled.
  let isTypingFormula: Bool
  @FocusState.Binding var focus: WorkbookView.Field?

  /// Called when the user selects something else for the main view, and with true if this was a
  /// click
  let open: (WorkbookItem, Bool) -> Void
  let perform: (WorkbookAction) -> Void

  /// Puts what the user has typed into the selected cell (see `AssetsView.commit`).
  let commit: () -> Void

  /// The sheets whose initializer, tables and views are hidden
  @State private var collapsedIDs: Set<SheetID> = []
  @State private var keys = SidebarKeys()
  /// The item whose name is a text field
  @State private var renamedItem: WorkbookItem? = nil
  @State private var drag = SidebarDrag()

  /// What the sidebar shows of a sheet. It must not contain the cells (see `SheetSnapshot`).
  private struct Sheet: Identifiable, Equatable {
    let id: SheetID
    let name: String
    let tables: [Table]
    let views: [FilteredView]
  }

  private struct Table: Identifiable, Equatable {
    let id: TableID
    let name: String
    let isOnlyUser: Bool
    /// Does it consist of cells?
    let isRegion: Bool
    /// Is its table invariant only checked on request?
    let isCheckedOnRequest: Bool
  }

  private struct FilteredView: Identifiable, Equatable {
    let id: ViewID
    let name: String
  }

  private struct Code: Identifiable, Equatable {
    let id: WorkbookBundle.Part
    let title: String

    var isLibrary: Bool {
      if case .library = self.id {
        return true
      }
      return false
    }
  }

  /// Can the user change the workbook now?
  private var canChange: Bool {
    return self.isEditable && !self.isTypingFormula
  }

  private var sheets: [Sheet] {
    return self.model.workbook.sheets.map { sheet in
      Sheet(id: sheet.id, name: sheet.name, tables: sheet.tables.map {
        Table(id: $0.id, name: $0.name, isOnlyUser: self.model.isOnlyUser($0),
              isRegion: $0.source.isRegion,
              isCheckedOnRequest: $0.requestedTableInvariant != nil)
      }, views: sheet.views.map {
        FilteredView(id: $0.id, name: $0.name)
      })
    }
  }

  private var programs: [Code] {
    let workbook = self.model.workbook
    let parts: [WorkbookBundle.Part] = [.program(workbook.initializer.id)] +
      workbook.programs.map { .program($0.id) } + workbook.libraries.map { .library($0.id) }
    return parts.map { Code(id: $0, title: workbook.title(of: $0)) }
  }

  var body: some View {
    let sheets = self.sheets
    let programs = self.programs
    self.keys.action = { self.handle($0, sheets, programs) }
    return ScrollViewReader { proxy in
      ScrollView {
        VStack(alignment: .leading, spacing: 0) {
          SidebarHeader("Sheets") {
            Button("New Sheet…") {
              self.perform(.addSheet)
            }
            Divider()
            Group {
              Button("New Sheet View") {
                self.perform(.addView(nil))
              }
              .disabled(sheets.isEmpty)
              Divider()
              self.tableButtons(nil)
            }
            .disabled(self.isTypingFormula)
          }
          .disabled(!self.isEditable)
          ForEach(sheets) { sheet in
            self.rows(for: sheet)
          }
          SidebarHeader("Programs") {
            Button("New Program…") {
              self.perform(.addProgram)
            }
            Button("New Library") {
              self.perform(.addLibrary)
            }
          }
          .disabled(!self.canChange)
          ForEach(programs) { code in
            self.row(for: code)
          }
          AssetsView(model: self.model, isEditable: self.canChange, selectedID: self.$assetID,
                     visibleID: self.item?.assetID, keys: self.keys, leave: {
            self.assetID = nil
            if let last = self.items(self.sheets, self.programs).last {
              self.open(last, false)
            }
          }, addTable: {
            self.perform(.addTableFromAsset($0))
          }, commit: self.commit, focus: self.$focus)
            .disabled(self.isTypingFormula)
        }
        .focusable()
        .focusEffectDisabled()
        .focused(self.$focus, equals: .sidebar)
        .onKeyPress(keys: [.upArrow, .downArrow, .leftArrow, .rightArrow],
                    phases: [.down, .repeat]) { press in
          return self.keys.action(press.key)
        }
        .onKeyPress(keys: [.return, .delete, .deleteForward, .escape, "\u{7F}"]) { press in
          return self.keys.action(press.key)
        }
        .padding(.horizontal, 8)
      }
      .onChange(of: self.item) {
        if let item = self.item {
          proxy.scrollTo(item)
        }
      }
      .onChange(of: self.assetID) {
        if let id = self.assetID {
          // The list has to know the row first
          Task {
            proxy.scrollTo(id)
          }
        }
      }
    }
  }

  // MARK: - Rows

  @ViewBuilder
  private func rows(for sheet: Sheet) -> some View {
    let isExpanded = !self.collapsedIDs.contains(sheet.id)
    self.row(.sheet(sheet.id), sheet.name, systemImage: "tablecells.fill", isExpanded: isExpanded) {
      self.setExpanded(sheet.id, !isExpanded)
    } status: {
      EmptyView()
    }
    .contextMenu {
      Group {
        self.tableButtons(sheet.id)
        Divider()
        Button("New Sheet View") {
          self.perform(.addView(sheet.id))
        }
        Divider()
        Button("Rename Sheet") {
          self.rename(.sheet(sheet.id))
        }
        Button("Duplicate Sheet") {
          self.perform(.duplicate(.sheet(sheet.id)))
        }
        Divider()
        Button("Delete Sheet", role: .destructive) {
          self.perform(.deleteSheet(sheet.id))
        }
      }
      .disabled(!self.canChange)
    }
    if isExpanded {
      self.row(.code(.sheetInitializer(sheet.id)), String(localized: "Initializer"),
               systemImage: "ellipsis.curlybraces", depth: 1) {
        CodeStatus(model: self.model, part: .sheetInitializer(sheet.id))
      }
      ForEach(sheet.tables) { table in
        self.row(.table(table.id, sheet.id), table.name,
                 systemImage: "tablecells", depth: 1) {
          TableStatus(model: self.model, table: table.id)
        }
        .contextMenu {
          if table.isCheckedOnRequest {
            Button("Check Table Invariant") {
              Task {
                try? await self.model.checkTable(table.id)
              }
            }
            .disabled(!self.model.isTrusted)
            Divider()
          }
          Group {
            Button("Rename Table") {
              self.rename(.table(table.id, sheet.id))
            }
            // Two tables cannot have the same cells
            if !table.isRegion {
              Button("Duplicate Table") {
                self.perform(.duplicate(.table(table.id, sheet.id)))
              }
            }
            Divider()
            Button(table.isRegion ? "Remove Table" : "Delete Table", role: .destructive) {
              self.perform(.deleteTable(table.id, sheet.id, includingAsset: false))
            }
            if table.isOnlyUser {
              Button("Delete Table and File", role: .destructive) {
                self.perform(.deleteTable(table.id, sheet.id, includingAsset: true))
              }
            }
          }
          .disabled(!self.canChange)
        }
      }
      ForEach(sheet.views) { view in
        self.row(.view(view.id, sheet.id), view.name,
                 systemImage: "line.3.horizontal.decrease", depth: 1) {
          ViewStatus(model: self.model, view: view.id, sheet: sheet.id)
        }
        .contextMenu {
          Group {
            Button("Rename View") {
              self.rename(.view(view.id, sheet.id))
            }
            Button("Duplicate View") {
              self.perform(.duplicate(.view(view.id, sheet.id)))
            }
            Divider()
            Button("Delete View", role: .destructive) {
              self.perform(.deleteView(view.id, sheet.id))
            }
          }
          .disabled(!self.canChange)
        }
      }
    }
  }

  @ViewBuilder
  private func row(for code: Code) -> some View {
    let row = self.row(.code(code.id), code.title,
                       systemImage: code.isLibrary ? "books.vertical" :
                         "ellipsis.curlybraces") {
      CodeStatus(model: self.model, part: code.id)
    }
    if code.id == .program(self.model.workbook.initializer.id) {
      row
    } else {
      row.contextMenu {
        Group {
          if !code.isLibrary {
            Button("Rename Program") {
              self.rename(.code(code.id))
            }
          }
          Button(code.isLibrary ? "Duplicate Library" : "Duplicate Program") {
            self.perform(.duplicate(.code(code.id)))
          }
          Divider()
          Button(code.isLibrary ? "Delete Library" : "Delete Program", role: .destructive) {
            self.perform(.deleteCode(code.id))
          }
        }
        .disabled(!self.canChange)
      }
    }
  }

  @ViewBuilder
  private func row(_ item: WorkbookItem,
                   _ title: String,
                   systemImage: String,
                   depth: Int = 0,
                   isExpanded: Bool? = nil,
                   toggle: @escaping () -> Void = {},
                   @ViewBuilder status: () -> some View) -> some View {
    let isRenamed = self.renamedItem == item
    SidebarRow(title: title, systemImage: systemImage, depth: depth,
               highlight: item != self.item ? .none : self.assetID == nil ? .selected : .visible,
               isExpanded: isExpanded, toggle: toggle, select: {
      self.assetID = nil
      self.open(item, true)
    }, nameField: !isRenamed ? nil :
      ItemNameField(name: title, hasExtension: false, isSelected: true, focus: self.$focus) {
        self.finishRenaming(item, title, $0)
      }, status: status)
    .disabled(self.isTypingFormula && !item.isSheet)
    .modifier(SidebarDragging(item: item, model: self.model, drag: self.drag,
                              isEnabled: self.canChange && !isRenamed,
                              lastRow: { self.lastRow(of: $0) }, move: { item, index in
      self.perform(.move(item, index))
    }))
    .id(item)
  }

  // MARK: - Names

  /// Shows a text field instead of the name.
  private func rename(_ item: WorkbookItem) {
    self.commit()
    self.renamedItem = item
  }

  /// `new` is nil if the user has cancelled this.
  private func finishRenaming(_ item: WorkbookItem, _ old: String, _ new: String?) {
    // The user may have started to rename something else
    if self.renamedItem == item {
      self.renamedItem = nil
    }
    let name = new?.trimmingCharacters(in: .whitespaces) ?? ""
    if !name.isEmpty && name != old {
      self.perform(.rename(item, name))
    }
  }

  @ViewBuilder
  private func tableButtons(_ sheet: SheetID?) -> some View {
    Button("New Table from File…") {
      self.perform(.importTable(sheet))
    }
    AssetTableMenu(title: "New Table from Asset", assets: self.model.workbook.assets) {
      self.perform(.addTableFromAsset($0, sheet))
    }
    Button("New Table from Cells…") {
      self.perform(.addTableFromCells(sheet))
    }
    Button("New Table from Program…") {
      self.perform(.addTableFromProgram(sheet))
    }
  }

  private func setExpanded(_ id: SheetID, _ isExpanded: Bool) {
    if isExpanded {
      self.collapsedIDs.remove(id)
    } else {
      self.collapsedIDs.insert(id)
    }
  }

  // MARK: - Arrow keys

  /// The visible rows above the assets
  private func items(_ sheets: [Sheet], _ programs: [Code]) -> [WorkbookItem] {
    return sheets.flatMap { sheet -> [WorkbookItem] in
      self.collapsedIDs.contains(sheet.id) ? [.sheet(sheet.id)] :
        [.sheet(sheet.id), .code(.sheetInitializer(sheet.id))] +
          sheet.tables.map { .table($0.id, sheet.id) } +
          sheet.views.map { .view($0.id, sheet.id) }
    } + programs.map { .code($0.id) }
  }

  /// The last visible row that belongs to an item: for a sheet, its last view or
  /// table, or its initializer
  private func lastRow(of item: WorkbookItem) -> WorkbookItem {
    guard case .sheet(let id) = item, !self.collapsedIDs.contains(id) else {
      return item
    }
    let sheet = self.model.workbook[sheet: id]
    return sheet?.views.last.map { .view($0.id, id) } ??
      sheet?.tables.last.map { .table($0.id, id) } ?? .code(.sheetInitializer(id))
  }

  /// The sheet to which an initializer, a table or a view belongs
  private func parent(of item: WorkbookItem) -> SheetID? {
    switch item {
      case .table(_, let sheet), .view(_, let sheet), .code(.sheetInitializer(let sheet)):
        return sheet
      default:
        return nil
    }
  }

  /// Handles a key while the sidebar has the focus.
  private func handle(_ key: KeyEquivalent, _ sheets: [Sheet],
                      _ programs: [Code]) -> KeyPress.Result {
    // The text field for a name needs the keys
    guard self.renamedItem == nil && !self.isTypingFormula else {
      return .ignored
    }
    guard self.assetID == nil else {
      return self.keys.assetAction(key)
    }
    if key == .return, self.isEditable, let item = self.item,
       self.model.workbook.canRename(item) {
      self.rename(item)
      return .handled
    }
    guard [.upArrow, .downArrow, .leftArrow, .rightArrow].contains(key) else {
      return .ignored
    }
    if let id = self.item?.assetID {
      self.assetID = id
    } else {
      self.moveSelection(with: key, sheets, programs)
    }
    return .handled
  }

  private func moveSelection(with key: KeyEquivalent, _ sheets: [Sheet], _ programs: [Code]) {
    let items = self.items(sheets, programs)
    guard let item = self.item else {
      return
    }
    let parent = self.parent(of: item)
    // The row can be hidden
    guard let index = items.firstIndex(of: item) ??
            parent.flatMap({ items.firstIndex(of: .sheet($0)) }) else {
      return
    }
    switch key {
      case .upArrow:
        if index > 0 {
          self.open(items[index - 1], false)
        }
      case .downArrow:
        if index + 1 < items.count {
          self.open(items[index + 1], false)
        } else if let asset = self.model.workbook.assets.tree.first {
          self.assetID = asset.id
        }
      case .leftArrow:
        if let parent {
          self.open(.sheet(parent), false)
        } else if case .sheet(let id) = item {
          self.setExpanded(id, false)
        }
      case .rightArrow:
        if case .sheet(let id) = items[index] {
          self.setExpanded(id, true)
        }
      default:
        break
    }
  }
}

///
/// The title of a section of the sidebar, with a menu for adding something
///
struct SidebarHeader<Items: View>: View {
  let title: LocalizedStringKey
  let items: Items

  init(_ title: LocalizedStringKey, @ViewBuilder items: () -> Items) {
    self.title = title
    self.items = items()
  }

  var body: some View {
    HStack {
      Text(self.title)
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(.secondary)
        .accessibilityAddTraits(.isHeader)
      Spacer()
      Menu {
        self.items
      } label: {
        Label("Add", systemImage: "plus")
          .labelStyle(.iconOnly)
      }
      .menuStyle(.borderlessButton)
      .menuIndicator(.hidden)
      .fixedSize()
    }
    .padding(.leading, 8)
    .padding(.trailing, 6)
    .padding(.top, 14)
    .padding(.bottom, 4)
  }
}

///
/// A row of the sidebar
///
struct SidebarRow<Status: View>: View {

  enum Highlight {
    case none
    /// The main view shows it, but an asset is selected.
    case visible
    case selected
  }

  let title: String
  let systemImage: String
  let depth: Int
  let highlight: Highlight
  /// Nil if there is nothing below the row
  let isExpanded: Bool?
  let toggle: () -> Void
  let select: () -> Void
  /// The text field for a new name; nil if the user is not changing the name
  let nameField: ItemNameField?
  let status: Status

  @Environment(\.isEnabled) private var isEnabled

  init(title: String,
       systemImage: String,
       depth: Int,
       highlight: Highlight,
       isExpanded: Bool?,
       toggle: @escaping () -> Void,
       select: @escaping () -> Void,
       nameField: ItemNameField?,
       @ViewBuilder status: () -> Status) {
    self.title = title
    self.systemImage = systemImage
    self.depth = depth
    self.highlight = highlight
    self.isExpanded = isExpanded
    self.toggle = toggle
    self.select = select
    self.nameField = nameField
    self.status = status()
  }

  var body: some View {
    HStack(spacing: 0) {
      if let isExpanded = self.isExpanded {
        Button(action: self.toggle) {
          SidebarChevron(isExpanded: isExpanded)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isExpanded ? "Collapse" : "Expand")
      } else {
        // The symbols of all rows with the same depth are below each other
        Color.clear
          .frame(width: SidebarMetrics.chevronWidth, height: SidebarMetrics.iconSize)
      }
      if let nameField = self.nameField {
        HStack(spacing: SidebarMetrics.spacing) {
          self.icon
          nameField
        }
        .padding(.vertical, SidebarMetrics.padding)
        .padding(.trailing, 8)
      } else {
        self.label
      }
    }
    .padding(.leading, CGFloat(self.depth) * SidebarMetrics.indentation)
    .opacity(self.isEnabled ? 1 : SidebarMetrics.disabledOpacity)
    .background(self.background, in: .rect(cornerRadius: 6))
  }

  private var icon: some View {
    Image(systemName: self.systemImage)
      .foregroundStyle(.tint)
      .frame(width: SidebarMetrics.iconSize, height: SidebarMetrics.iconSize)
  }

  /// This is not a button, since the user could not drag it.
  private var label: some View {
    HStack(spacing: SidebarMetrics.spacing) {
      self.icon
      Text(verbatim: self.title)
        .lineLimit(1)
        .truncationMode(.middle)
      Spacer(minLength: 0)
      self.status
    }
    .padding(.vertical, SidebarMetrics.padding)
    .padding(.trailing, 8)
    .contentShape(Rectangle())
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(self.highlight == .none ? .isButton : [.isButton, .isSelected])
    .accessibilityAction(.default, self.select)
    .onTapGesture(perform: self.select)
  }

  private var background: AnyShapeStyle {
    switch self.highlight {
      case .none:
        return AnyShapeStyle(.clear)
      case .visible:
        return AnyShapeStyle(.secondary.opacity(0.2))
      case .selected:
        return AnyShapeStyle(.tint.opacity(0.2))
    }
  }
}

///
/// What the user drags in the sidebar, and where it would go
///
@Observable
final class SidebarDrag {

  struct Target: Equatable {
    /// The row over which the pointer is
    let pointed: WorkbookItem
    /// The new position
    let index: Int
    /// The row at which the line is, and whether the line is above or below it
    let row: WorkbookItem
    let isAbove: Bool
  }

  /// The drag that has started last in any window. The item of a cancelled drag stays, and must not
  /// move when something from another window arrives.
  private static weak var last: SidebarDrag? = nil

  @ObservationIgnored private var draggedItem: WorkbookItem? = nil
  var target: Target? = nil

  var item: WorkbookItem? {
    return SidebarDrag.last === self ? self.draggedItem : nil
  }

  func start(_ item: WorkbookItem) {
    self.draggedItem = item
    SidebarDrag.last = self
  }

  func end() {
    self.draggedItem = nil
    self.target = nil
  }
}

///
/// Lets the user drag a row of the sidebar to another place among its siblings. A line shows where
/// it goes.
///
private struct SidebarDragging: ViewModifier {
  let item: WorkbookItem
  let model: WorkbookModel
  let drag: SidebarDrag
  let isEnabled: Bool
  /// Returns the last visible row that belongs to an item
  let lastRow: (WorkbookItem) -> WorkbookItem
  let move: (WorkbookItem, Int) -> Void

  @State private var height: CGFloat = 0

  @ViewBuilder
  func body(content: Content) -> some View {
    let target = self.drag.target.flatMap { $0.row == self.item ? $0 : nil }
    let row = content
      .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
        self.height = $0
      }
      .overlay(alignment: target?.isAbove ?? true ? .top : .bottom) {
        if target != nil {
          Capsule()
            .fill(.tint)
            .frame(height: 2)
            .padding(.horizontal, 4)
            .allowsHitTesting(false)
        }
      }
      .onDrop(of: self.isEnabled ? [.lispSheetsItem] : [], delegate: self)
    if self.isEnabled && self.model.workbook.siblings(of: self.item) != nil {
      row.onDrag {
        self.drag.start(self.item)
        let provider = NSItemProvider()
        provider.registerDataRepresentation(for: .lispSheetsItem, visibility: .ownProcess) {
          $0(Data(), nil)
          return nil
        }
        return provider
      }
    } else {
      row
    }
  }
}

extension SidebarDragging: DropDelegate {

  private func target(_ info: DropInfo) -> SidebarDrag.Target? {
    let workbook = self.model.workbook
    // Something from another window has no item here
    guard let item = self.drag.item, let siblings = workbook.siblings(of: item),
          let index = workbook.dropIndex(of: item, onto: self.item,
                                         isUpperHalf: info.location.y < self.height / 2) else {
      return nil
    }
    let isAbove = index < siblings.count
    return SidebarDrag.Target(pointed: self.item, index: index,
                              row: isAbove ? siblings[index] : self.lastRow(siblings[index - 1]),
                              isAbove: isAbove)
  }

  func dropUpdated(info: DropInfo) -> DropProposal? {
    let target = self.target(info)
    if target != self.drag.target {
      self.drag.target = target
    }
    return DropProposal(operation: target == nil ? .forbidden : .move)
  }

  func dropExited(info: DropInfo) {
    if self.drag.target?.pointed == self.item {
      self.drag.target = nil
    }
  }

  func performDrop(info: DropInfo) -> Bool {
    let target = self.target(info)
    let item = self.drag.item
    self.drag.end()
    guard let target, let item else {
      return false
    }
    self.move(item, target.index)
    return true
  }
}

///
/// The sizes that the rows of the sidebar share with those of the assets
///
enum SidebarMetrics {
  static let iconSize: CGFloat = 18
  /// The space before the symbol, also in rows with nothing below them
  static let chevronWidth: CGFloat = 22
  /// The space between the symbol and the name
  static let spacing: CGFloat = 6
  static let indentation: CGFloat = 16
  static let padding: CGFloat = 5
  /// How visible rows are that cannot be used now
  static let disabledOpacity = 0.4
}

///
/// The arrow of a row with something below it
///
struct SidebarChevron: View {
  let isExpanded: Bool

  var body: some View {
    Image(systemName: "chevron.right")
      .font(.caption.weight(.semibold))
      .foregroundStyle(.secondary)
      .rotationEffect(.degrees(self.isExpanded ? 90 : 0))
      .frame(width: SidebarMetrics.chevronWidth, height: SidebarMetrics.iconSize)
      .contentShape(Rectangle())
  }
}

///
/// A symbol for an error of the last run of a program
///
private struct CodeStatus: View {
  let model: WorkbookModel
  let part: WorkbookBundle.Part

  var body: some View {
    if let error = self.model.error(of: self.part) {
      Image(systemName: "exclamationmark.triangle.fill")
        .font(.caption)
        .foregroundStyle(.red)
        .help(Text(verbatim: error))
        .accessibilityLabel("Error")
    }
  }
}

///
/// A symbol for a table that could not be loaded or has rows that are not valid
///
private struct TableStatus: View {
  let model: WorkbookModel
  let table: TableID

  var body: some View {
    let state = self.model.shownState(ofTable: self.table)
    if let error = state.failure {
      Image(systemName: "exclamationmark.triangle.fill")
        .font(.caption)
        .foregroundStyle(.red)
        .help(Text(verbatim: error))
        .accessibilityLabel("Error")
    } else if state.isViolatedAsWhole {
      Image(systemName: "exclamationmark.triangle.fill")
        .font(.caption)
        .foregroundStyle(.orange)
        .help("The table violates its table invariant")
        .accessibilityLabel("The table violates its table invariant")
    } else if state.content?.valid.contains(false) ?? false {
      Image(systemName: "exclamationmark.triangle.fill")
        .font(.caption)
        .foregroundStyle(.orange)
        .help("Some rows are not valid")
        .accessibilityLabel("Some rows are not valid")
    }
  }
}

///
/// A symbol for a view that does not work as defined, or if some of its rows have errors
///
private struct ViewStatus: View {
  let model: WorkbookModel
  let view: ViewID
  let sheet: SheetID

  var body: some View {
    if let error = self.model.error(of: self.view, ofSheet: self.sheet) {
      Image(systemName: "exclamationmark.triangle.fill")
        .font(.caption)
        .foregroundStyle(.red)
        .help(Text(verbatim: error))
        .accessibilityLabel("Error")
    } else if let active = self.model.activeViews[self.sheet], active.id == self.view,
              active.state.failedCount > 0 {
      Image(systemName: "exclamationmark.triangle.fill")
        .font(.caption)
        .foregroundStyle(.orange)
        .help("The row invariant has failed for some rows")
        .accessibilityLabel("The row invariant has failed for some rows")
    }
  }
}
#endif

//
//  SidebarView.swift
//  LispSheets
//

#if os(macOS)
import SwiftUI

///
/// Something that the user can do with the parts of a workbook, from the sidebar, the toolbar or
/// the menu Insert
///
enum WorkbookAction {
  case addSheet
  case deleteSheet(SheetID)
  /// Without a sheet, it is the one that was visible last.
  case importTable(SheetID? = nil)
  case addTableFromCells(SheetID? = nil)
  case addTableFromProgram(SheetID? = nil)
  case deleteTable(TableID, SheetID, includingAsset: Bool)
  case addProgram
  case addLibrary
  case deleteCode(WorkbookBundle.Part)
  case insertImage
}

///
/// The sidebar with everything that a workbook contains: its sheets with their tables, the programs
/// and libraries, and the assets
///
struct SidebarView: View {
  let model: WorkbookModel
  /// What the main view shows
  let item: WorkbookItem?
  /// The identity of the selected asset. The main view then still shows `item`.
  @Binding var assetID: String?
  let isEditable: Bool
  @FocusState.Binding var focus: WorkbookView.Field?

  /// Called when the user selects something else for the main view, and with true if this was a
  /// click
  let open: (WorkbookItem, Bool) -> Void
  let perform: (WorkbookAction) -> Void

  /// Puts what the user has typed into the selected cell (see `AssetsView.commit`).
  let commit: () -> Void

  /// The sheets whose initializer and tables are hidden
  @State private var collapsedIDs: Set<SheetID> = []
  @State private var keys = SidebarKeys()

  /// What the sidebar shows of a sheet. It must not contain the cells (see `SheetSnapshot`).
  private struct Sheet: Identifiable, Equatable {
    let id: SheetID
    let name: String
    let tables: [Table]
  }

  private struct Table: Identifiable, Equatable {
    let id: TableID
    let name: String
    let isOnlyUser: Bool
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

  private var sheets: [Sheet] {
    return self.model.workbook.sheets.map { sheet in
      Sheet(id: sheet.id, name: sheet.name, tables: sheet.tables.map {
        Table(id: $0.id, name: $0.name, isOnlyUser: self.model.isOnlyUser($0))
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
            self.tableButtons(nil)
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
          .disabled(!self.isEditable)
          ForEach(programs) { code in
            self.row(for: code)
          }
          AssetsView(model: self.model, isEditable: self.isEditable, selectedID: self.$assetID,
                     visibleID: self.item?.assetID, keys: self.keys, leave: {
            self.assetID = nil
            if let last = self.items(self.sheets, self.programs).last {
              self.open(last, false)
            }
          }, commit: self.commit, focus: self.$focus)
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
    self.row(.sheet(sheet.id), sheet.name, systemImage: "tablecells", isExpanded: isExpanded) {
      self.setExpanded(sheet.id, !isExpanded)
    } status: {
      EmptyView()
    }
    .contextMenu {
      Group {
        self.tableButtons(sheet.id)
        Divider()
        Button("Delete Sheet", role: .destructive) {
          self.perform(.deleteSheet(sheet.id))
        }
      }
      .disabled(!self.isEditable)
    }
    if isExpanded {
      self.row(.code(.sheetInitializer(sheet.id)), String(localized: "Initializer"),
               systemImage: "curlybraces", depth: 1) {
        CodeStatus(model: self.model, part: .sheetInitializer(sheet.id))
      }
      ForEach(sheet.tables) { table in
        self.row(.table(table.id, sheet.id), table.name,
                 systemImage: "tablecells.badge.ellipsis", depth: 1) {
          TableStatus(model: self.model, table: table.id)
        }
        .contextMenu {
          Group {
            Button("Delete Table", role: .destructive) {
              self.perform(.deleteTable(table.id, sheet.id, includingAsset: false))
            }
            if table.isOnlyUser {
              Button("Delete Table and File", role: .destructive) {
                self.perform(.deleteTable(table.id, sheet.id, includingAsset: true))
              }
            }
          }
          .disabled(!self.isEditable)
        }
      }
    }
  }

  @ViewBuilder
  private func row(for code: Code) -> some View {
    let row = self.row(.code(code.id), code.title,
                       systemImage: code.isLibrary ? "books.vertical" : "curlybraces") {
      CodeStatus(model: self.model, part: code.id)
    }
    if code.id == .program(self.model.workbook.initializer.id) {
      row
    } else {
      row.contextMenu {
        Button(code.isLibrary ? "Delete Library" : "Delete Program", role: .destructive) {
          self.perform(.deleteCode(code.id))
        }
        .disabled(!self.isEditable)
      }
    }
  }

  private func row(_ item: WorkbookItem,
                   _ title: String,
                   systemImage: String,
                   depth: Int = 0,
                   isExpanded: Bool? = nil,
                   toggle: @escaping () -> Void = {},
                   @ViewBuilder status: () -> some View) -> some View {
    SidebarRow(title: title, systemImage: systemImage, depth: depth,
               highlight: item != self.item ? .none : self.assetID == nil ? .selected : .visible,
               isExpanded: isExpanded, toggle: toggle, select: {
      self.assetID = nil
      self.open(item, true)
    }, status: status)
      .id(item)
  }

  @ViewBuilder
  private func tableButtons(_ sheet: SheetID?) -> some View {
    Button("New Table from File…") {
      self.perform(.importTable(sheet))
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
          sheet.tables.map { .table($0.id, sheet.id) }
    } + programs.map { .code($0.id) }
  }

  /// The sheet to which an initializer or a table belongs
  private func parent(of item: WorkbookItem) -> SheetID? {
    switch item {
      case .table(_, let sheet), .code(.sheetInitializer(let sheet)):
        return sheet
      default:
        return nil
    }
  }

  /// Handles a key while the sidebar has the focus.
  private func handle(_ key: KeyEquivalent, _ sheets: [Sheet],
                      _ programs: [Code]) -> KeyPress.Result {
    guard self.assetID == nil else {
      return self.keys.assetAction(key)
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
  let status: Status

  init(title: String,
       systemImage: String,
       depth: Int,
       highlight: Highlight,
       isExpanded: Bool?,
       toggle: @escaping () -> Void,
       select: @escaping () -> Void,
       @ViewBuilder status: () -> Status) {
    self.title = title
    self.systemImage = systemImage
    self.depth = depth
    self.highlight = highlight
    self.isExpanded = isExpanded
    self.toggle = toggle
    self.select = select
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
      Button(action: self.select) {
        HStack(spacing: SidebarMetrics.spacing) {
          Image(systemName: self.systemImage)
            .foregroundStyle(.tint)
            .frame(width: SidebarMetrics.iconSize, height: SidebarMetrics.iconSize)
          Text(verbatim: self.title)
            .lineLimit(1)
            .truncationMode(.middle)
          Spacer(minLength: 0)
          self.status
        }
        .padding(.vertical, SidebarMetrics.padding)
        .padding(.trailing, 8)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityAddTraits(self.highlight == .none ? [] : .isSelected)
    }
    .padding(.leading, CGFloat(self.depth) * SidebarMetrics.indentation)
    .background(self.background, in: .rect(cornerRadius: 6))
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
    let state = self.model.tableState(self.table)
    if let error = state.error ?? state.invariantError {
      Image(systemName: "exclamationmark.triangle.fill")
        .font(.caption)
        .foregroundStyle(.red)
        .help(Text(verbatim: error))
        .accessibilityLabel("Error")
    } else if state.content?.valid.contains(false) ?? false {
      Image(systemName: "exclamationmark.triangle.fill")
        .font(.caption)
        .foregroundStyle(.orange)
        .help("Some rows are not valid")
        .accessibilityLabel("Some rows are not valid")
    }
  }
}
#endif

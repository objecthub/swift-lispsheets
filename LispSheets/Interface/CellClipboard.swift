//
//  CellClipboard.swift
//  LispSheets
//

import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#else
import UIKit
#endif

///
/// Copied cells on the clipboard of the system. Other apps get text or an image; this app also
/// finds the formulas and styles, also in another workbook.
///
enum CellClipboard {

  enum Content {
    case cells(CellClip)
    case images([ImageFile])
    case text(String)
  }

  private static let type = "net.objecthub.lispsheets.cells"

  /// The formats of images, the preferred ones first
  private static let imageTypes: [UTType] = [.png, .jpeg, .heic, .gif, .webP, .tiff]

  /// If a single cell with an image was copied, `images` are its formats. Other apps then get no
  /// text.
  static func write(_ clip: CellClip, text: String, images: [ImageFile]) throws {
    var contents = [self.type: try clip.encoded()]
    for image in images {
      contents[image.type.identifier] = image.data
    }
    if images.isEmpty {
      contents[UTType.utf8PlainText.identifier] = Data(text.utf8)
    }
    #if os(macOS)
    let pasteboard = NSPasteboard.general
    pasteboard.clearContents()
    for (type, data) in contents {
      pasteboard.setData(data, forType: NSPasteboard.PasteboardType(type))
    }
    #else
    UIPasteboard.general.setItems([contents])
    #endif
  }

  static func write(text: String) {
    #if os(macOS)
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
    #else
    UIPasteboard.general.string = text
    #endif
  }

  /// Returns nil if there is nothing that cells can contain.
  static func read() -> Content? {
    #if os(macOS)
    let pasteboard = NSPasteboard.general
    let data = pasteboard.data(forType: NSPasteboard.PasteboardType(self.type))
    #else
    let pasteboard = UIPasteboard.general
    let data = pasteboard.data(forPasteboardType: self.type)
    #endif
    // A newer version of the app may have written cells in a way that this one does not know
    if let clip = data.flatMap({ try? CellClip(encoded: $0) }) {
      return .cells(clip)
    }
    #if os(macOS)
    let files = self.imageFiles(on: pasteboard)
    if !files.isEmpty {
      return .images(files)
    }
    let text = pasteboard.string(forType: .string)
    let url = pasteboard.string(forType: .URL)
    #else
    let text = pasteboard.string
    let url = pasteboard.url?.absoluteString
    #endif
    // Spreadsheet apps also provide a picture of the cells, and browsers the address of an image
    if text?.isEmpty ?? true || text == url {
      let images = self.images(on: pasteboard)
      if !images.isEmpty {
        return .images(images)
      }
    }
    return text.map { .text($0) }
  }

  #if os(macOS)
  /// Returns the images among the files that were copied in the Finder.
  private static func imageFiles(on pasteboard: NSPasteboard) -> [ImageFile] {
    let urls = pasteboard.readObjects(forClasses: [NSURL.self],
                                      options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    return urls.compactMap { url in
      guard let type = try? url.resourceValues(forKeys: [.contentTypeKey]).contentType,
            type.conforms(to: .image), let data = try? Data(contentsOf: url) else {
        return nil
      }
      return ImageFile(data, name: url.lastPathComponent)
    }
  }

  private static func images(on pasteboard: NSPasteboard) -> [ImageFile] {
    for type in self.imageTypes {
      if let data = pasteboard.data(forType: NSPasteboard.PasteboardType(type.identifier)),
         let image = ImageFile(data) {
        return [image.compressed]
      }
    }
    return []
  }
  #else
  /// Copied files are items of the clipboard that have a name.
  private static func images(on pasteboard: UIPasteboard) -> [ImageFile] {
    return (0..<pasteboard.numberOfItems).compactMap { index in
      let items = IndexSet(integer: index)
      for type in self.imageTypes {
        if let data = pasteboard.data(forPasteboardType: type.identifier, inItemSet: items)?.first {
          let name = pasteboard.itemProviders[index].suggestedName
          return ImageFile(data, name: name).map { name == nil ? $0.compressed : $0 }
        }
      }
      return nil
    }
  }
  #endif
}

///
/// What the user can do with the selected cells in the menu Edit and in the menu of the cells
///
enum CellAction {
  case cut
  case copy
  case paste(CellClip.Part)
  case insertImage
  case insertButton
  case insertCheckboxes
  /// Replaces text that looks like a value by the value
  case convertText
  case clear
  /// Fills the rest of the selection from its first cells
  case fill(FillCommand)
  case merge(MergeDirection)
  case unmerge
  case selectAll
  /// Leaves the cells that were cut where they are
  case cancelCut
  /// Makes the selected cells a table
  case newTable
  case table(TableID, TableCommand)
}

///
/// The items of the menu of cells, columns and rows
///
struct CellMenu: View {
  let isEditable: Bool
  /// Is the user typing a formula? It would have to be finished first.
  let isTypingFormula: Bool
  let hasCut: Bool
  let mergeDirections: [MergeDirection]
  let canUnmerge: Bool
  /// Are several cells selected?
  let canFill: Bool
  /// Is there text that looks like a value? It is called only when the menu opens, since this can
  /// take time for whole columns.
  let hasTextLikeValues: () -> Bool
  var sortMenu: SortMenu? = nil
  var filterMenu: FilterMenu? = nil
  var tableMenu: TableMenu? = nil
  let perform: (CellAction) -> Void

  var body: some View {
    Group {
      self.items
    }
    .disabled(self.isTypingFormula)
  }

  @ViewBuilder
  private var items: some View {
    if self.isEditable {
      Button("Cut", systemImage: "scissors") {
        self.perform(.cut)
      }
    }
    Button("Copy", systemImage: "document.on.document") {
      self.perform(.copy)
    }
    if self.isEditable {
      Button("Paste", systemImage: "document.on.clipboard") {
        self.perform(.paste(.all))
      }
      Menu("Paste special") {
        PasteSpecialItems(perform: self.perform)
      }
      if self.hasCut {
        Button("Cancel Cut") {
          self.perform(.cancelCut)
        }
      }
      Button("Insert Image…", systemImage: "photo") {
        self.perform(.insertImage)
      }
      Button("Insert Button…", systemImage: "button.horizontal") {
        self.perform(.insertButton)
      }
      Button("Insert Checkboxes", systemImage: "checkmark.square") {
        self.perform(.insertCheckboxes)
      }
      Divider()
      if self.hasTextLikeValues() {
        Button("Convert to Value", systemImage: "textformat.123") {
          self.perform(.convertText)
        }
      }
      if self.canFill {
        Button("Autofill", systemImage: "square.and.arrow.down.on.square") {
          self.perform(.fill(.automatic))
        }
      }
      Button("Clear Cells", systemImage: "delete.left") {
        self.perform(.clear)
      }
      if !self.mergeDirections.isEmpty || self.canUnmerge {
        Divider()
        // In a single column or row, the other commands would do the same
        ForEach(self.mergeDirections.count == 3 ? self.mergeDirections :
                  Array(self.mergeDirections.prefix(1)), id: \.self) { direction in
          Button(direction.title, systemImage: direction.systemImage) {
            self.perform(.merge(direction))
          }
        }
        if self.canUnmerge {
          Button("Unmerge Cells", systemImage: "arrow.left.and.line.vertical.and.arrow.right") {
            self.perform(.unmerge)
          }
        }
      }
      if let sortMenu = self.sortMenu {
        Divider()
        sortMenu
      }
      self.filterMenu
    }
    self.tableMenu
  }
}

extension MergeDirection {
  var title: LocalizedStringKey {
    switch self {
      case .all:
        return "Merge Cells"
      case .horizontal:
        return "Merge Horizontally"
      case .vertical:
        return "Merge Vertically"
    }
  }

  var systemImage: String {
    switch self {
      case .all:
        return "arrow.down.right.and.arrow.up.left"
      case .horizontal:
        return "arrow.right.and.line.vertical.and.arrow.left"
      case .vertical:
        return "arrow.down.and.line.horizontal.and.arrow.up"
    }
  }
}

private struct PasteSpecialItems: View {
  var hasShortcut = false
  let perform: (CellAction) -> Void

  var body: some View {
    Button("Values only") {
      self.perform(.paste(.values))
    }
    .keyboardShortcut(self.hasShortcut ? KeyboardShortcut("v", modifiers: [.command, .shift]) : nil)
    Button("Formula only") {
      self.perform(.paste(.formulas))
    }
    Button("Formatting only") {
      self.perform(.paste(.formatting))
    }
  }
}

///
/// The first part of the menu Edit. Its items apply to the cells if they have the focus, and
/// otherwise to the text that is being edited, as usual.
///
struct ClipboardCommands: Commands {
  @FocusedValue(\.cellCommands) private var cellCommands
  @FocusedValue(\.tableCommands) private var tableCommands

  var body: some Commands {
    CommandGroup(replacing: .pasteboard) {
      self.button("Cut", .cut, ClipboardCommands.cutText)
        .keyboardShortcut("x")
      self.button("Copy", .copy, ClipboardCommands.copyText)
        .keyboardShortcut("c")
      self.button("Paste", .paste(.all), ClipboardCommands.pasteText)
        .keyboardShortcut("v")
      Menu("Paste special") {
        PasteSpecialItems(hasShortcut: true) { action in
          self.cellCommands?.perform(action)
        }
      }
      .disabled(!(self.cellCommands?.isEditable ?? false))
      self.button("Delete", .clear, ClipboardCommands.deleteText)
      if self.cellCommands == nil, let deletion = self.tableCommands?.rowDeletion {
        DeleteRowsButton(deletion: deletion)
      }
      self.button("Select All", .selectAll, ClipboardCommands.selectAllText)
        .keyboardShortcut("a")
      Divider()
      // These have no meaning for text. While they are disabled, ⌃D deletes the next character, as
      // usual on macOS.
      self.fillButton("Fill Down", .down)
        .keyboardShortcut("d", modifiers: .control)
      self.fillButton("Fill Right", .right)
        .keyboardShortcut("r", modifiers: .control)
      self.fillButton("Autofill", .automatic)
    }
  }

  private func fillButton(_ title: LocalizedStringKey, _ command: FillCommand) -> some View {
    Button(title) {
      self.cellCommands?.perform(.fill(command))
    }
    .disabled(!(self.cellCommands?.isEditable ?? false))
  }

  private func button(_ title: LocalizedStringKey,
                      _ action: CellAction,
                      _ textAction: Selector) -> some View {
    let commands = self.cellCommands ?? self.tableCommands
    return Button(title) {
      if let commands {
        commands.perform(action)
      } else {
        #if os(macOS)
        NSApp.sendAction(textAction, to: nil, from: nil)
        #else
        UIApplication.shared.sendAction(textAction, to: nil, from: nil, for: nil)
        #endif
      }
    }
    // Text fields decide on their own
    .disabled(!(commands?.allows(action) ?? true))
  }

  #if os(macOS)
  private static let cutText = #selector(NSText.cut(_:))
  private static let copyText = #selector(NSText.copy(_:))
  private static let pasteText = #selector(NSText.paste(_:))
  private static let deleteText = #selector(NSText.delete(_:))
  private static let selectAllText = #selector(NSText.selectAll(_:))
  #else
  private static let cutText = #selector(UIResponderStandardEditActions.cut(_:))
  private static let copyText = #selector(UIResponderStandardEditActions.copy(_:))
  private static let pasteText = #selector(UIResponderStandardEditActions.paste(_:))
  private static let deleteText = #selector(UIResponderStandardEditActions.delete(_:))
  private static let selectAllText = #selector(UIResponderStandardEditActions.selectAll(_:))
  #endif
}

#if os(iOS)
///
/// The menu Insert. On macOS, it has more items (see `WorkbookCommands.swift`).
///
struct InsertCommands: Commands {
  @FocusedValue(\.cellCommands) private var cellCommands

  var body: some Commands {
    CommandMenu("Insert") {
      Group {
        Button("Image…") {
          self.cellCommands?.perform(.insertImage)
        }
        Button("Checkboxes") {
          self.cellCommands?.perform(.insertCheckboxes)
        }
        Button("Table from Selection…") {
          self.cellCommands?.perform(.newTable)
        }
      }
      .disabled(!(self.cellCommands?.isEditable ?? false))
    }
  }
}
#endif

///
/// Deleting the selected rows of a table
///
struct RowDeletion {
  let count: Int
  let isEnabled: Bool
  let perform: () -> Void
}

struct DeleteRowsButton: View {
  let deletion: RowDeletion

  var body: some View {
    Button(self.deletion.count > 1 ? "Delete \(self.deletion.count) Rows" : "Delete Row") {
      self.deletion.perform()
    }
    .disabled(!self.deletion.isEnabled)
  }
}

///
/// What the menus can do with the selected cells of a sheet, or with the selected values of a table
///
struct CellCommands {
  /// Can the selected cells be changed?
  let isEditable: Bool
  /// Is there something to copy?
  var hasContent = true
  /// Deletes the selected rows; nil in a sheet, which has other commands for this
  var rowDeletion: RowDeletion? = nil
  let perform: (CellAction) -> Void

  func allows(_ action: CellAction) -> Bool {
    switch action {
      case .copy:
        return self.hasContent
      case .cut, .clear:
        return self.isEditable && self.hasContent
      case .selectAll, .cancelCut:
        return true
      default:
        return self.isEditable
    }
  }
}

///
/// Offers the commands of a grid to the menus. SwiftUI does not always know that a grid has the
/// focus, for example after a click in the sidebar, although the grid gets the keys. Therefore, the
/// menus also use them while nothing else has the focus.
///
struct GridCommands: ViewModifier {
  let key: WritableKeyPath<FocusedValues, CellCommands?>
  let commands: CellCommands?
  /// Does something else have the focus, as far as the window knows?
  let isOtherFocused: Bool

  #if os(macOS)
  @State private var isTextFocused = false
  #endif

  func body(content: Content) -> some View {
    #if os(macOS)
    content
      .focusedValue(self.key, self.commands)
      .focusedSceneValue(self.key,
                         self.isOtherFocused || self.isTextFocused ? nil : self.commands)
      .background {
        TextFocusReader(isTextFocused: self.$isTextFocused)
      }
    #else
    content.focusedValue(self.key, self.commands)
    #endif
  }
}

#if os(macOS)
///
/// Notices whether any text field of the window has the focus, for example one of the inspector.
/// Cut, Copy and Paste then belong to it.
///
private struct TextFocusReader: NSViewRepresentable {
  @Binding var isTextFocused: Bool

  final class ReaderView: NSView {
    var changed: (Bool) -> Void = { _ in }
    private var observation: NSKeyValueObservation? = nil

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      self.observation = self.window?.observe(\.firstResponder, options: [.initial, .new]) {
        [weak self] window, _ in
        MainActor.assumeIsolated {
          let isText = window.firstResponder is NSText
          // Not while the views are being updated
          Task {
            self?.changed(isText)
          }
        }
      }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
      return nil
    }
  }

  func makeNSView(context: Context) -> ReaderView {
    return ReaderView()
  }

  func updateNSView(_ view: ReaderView, context: Context) {
    view.changed = { isText in
      if self.isTextFocused != isText {
        self.isTextFocused = isText
      }
    }
  }
}
#endif

extension FocusedValues {
  private struct CellCommandsKey: FocusedValueKey {
    typealias Value = CellCommands
  }

  private struct TableCommandsKey: FocusedValueKey {
    typealias Value = CellCommands
  }

  /// Cuts, copies, pastes, deletes or selects values while the table view has the focus. It has none
  /// of the other actions.
  var tableCommands: CellCommands? {
    get { self[TableCommandsKey.self] }
    set { self[TableCommandsKey.self] = newValue }
  }

  /// Performs an action with the selected cells while the grid has the focus
  var cellCommands: CellCommands? {
    get { self[CellCommandsKey.self] }
    set { self[CellCommandsKey.self] = newValue }
  }
}

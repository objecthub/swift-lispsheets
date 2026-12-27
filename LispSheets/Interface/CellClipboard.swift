//
//  CellClipboard.swift
//  LispSheets
//

import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

///
/// Copied cells on the clipboard of the system. Other apps get text; this app also finds the
/// formulas and styles, also in another workbook.
///
enum CellClipboard {

  enum Content {
    case cells(CellClip)
    case text(String)
  }

  private static let type = "net.objecthub.lispsheets.cells"

  static func write(_ clip: CellClip, text: String) throws {
    let data = try clip.encoded()
    #if os(macOS)
    let pasteboard = NSPasteboard.general
    pasteboard.clearContents()
    pasteboard.setData(data, forType: NSPasteboard.PasteboardType(self.type))
    pasteboard.setString(text, forType: .string)
    #else
    UIPasteboard.general.setItems([[self.type: data, "public.utf8-plain-text": text]])
    #endif
  }

  /// Returns nil if there are neither cells nor text.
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
    return pasteboard.string(forType: .string).map { .text($0) }
    #else
    return pasteboard.string.map { .text($0) }
    #endif
  }
}

///
/// What the user can do with the selected cells in the menu Edit and in the menu of the cells
///
enum CellAction {
  case cut
  case copy
  case paste(CellClip.Part)
  case clear
  case selectAll
  /// Leaves the cells that were cut where they are
  case cancelCut
}

///
/// The items of the menu of cells, columns and rows
///
struct CellMenu: View {
  let isEditable: Bool
  let hasCut: Bool
  let perform: (CellAction) -> Void

  var body: some View {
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
      Divider()
      Button("Clear Cells", systemImage: "delete.left") {
        self.perform(.clear)
      }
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
  @FocusedValue(\.cellAction) private var cellAction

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
          self.cellAction?(action)
        }
      }
      .disabled(self.cellAction == nil)
      self.button("Delete", .clear, ClipboardCommands.deleteText)
      self.button("Select All", .selectAll, ClipboardCommands.selectAllText)
        .keyboardShortcut("a")
    }
  }

  private func button(_ title: LocalizedStringKey,
                      _ action: CellAction,
                      _ textAction: Selector) -> some View {
    Button(title) {
      if let cellAction = self.cellAction {
        cellAction(action)
      } else {
        #if os(macOS)
        NSApp.sendAction(textAction, to: nil, from: nil)
        #else
        UIApplication.shared.sendAction(textAction, to: nil, from: nil, for: nil)
        #endif
      }
    }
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

extension FocusedValues {
  private struct CellActionKey: FocusedValueKey {
    typealias Value = (CellAction) -> Void
  }

  /// Performs an action with the selected cells while the grid has the focus
  var cellAction: ((CellAction) -> Void)? {
    get { self[CellActionKey.self] }
    set { self[CellActionKey.self] = newValue }
  }
}

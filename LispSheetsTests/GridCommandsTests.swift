//
//  GridCommandsTests.swift
//  LispSheetsTests
//

#if os(macOS)
import AppKit
import SwiftUI
import Testing
@testable import LispSheets

/// Tests of how the menus get the commands of a grid
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct GridCommandsTests {

  private final class Found {
    var table: CellCommands? = nil
  }

  /// Stands for the menu Edit
  private struct Menu: View {
    let found: Found
    @FocusedValue(\.tableCommands) private var tableCommands

    var body: some View {
      self.found.table = self.tableCommands
      return Color.clear
    }
  }

  private struct Content: View {
    let found: Found
    let isOtherFocused: Bool

    var body: some View {
      VStack {
        Color.clear
          .modifier(GridCommands(key: \.tableCommands,
                                 commands: CellCommands(isEditable: false) { _ in },
                                 isOtherFocused: self.isOtherFocused))
        Menu(found: self.found)
      }
    }
  }

  /// A window that is not visible cannot become the key window
  private final class KeyWindow: NSWindow {
    override var isKeyWindow: Bool {
      return true
    }
  }

  /// SwiftUI does not know that a table has the focus after it was opened in the sidebar. Copy then
  /// did nothing.
  @Test func knowTheGridWithoutFocus() async throws {
    let found = Found()
    let host = NSHostingView(rootView: Content(found: found, isOtherFocused: false))
    let window = KeyWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200),
                           styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    defer {
      window.close()
    }
    func update() async throws {
      try await Task.sleep(for: .milliseconds(300))
      host.layoutSubtreeIfNeeded()
      try await Task.sleep(for: .milliseconds(100))
    }
    try await update()
    #expect(found.table?.allows(.copy) == true && found.table?.allows(.paste(.all)) == false)
    // A text field of the inspector copies its own text
    let text = NSTextView(frame: NSRect(x: 0, y: 0, width: 50, height: 20))
    host.addSubview(text)
    #expect(window.makeFirstResponder(text))
    try await update()
    #expect(found.table == nil)
    #expect(window.makeFirstResponder(nil))
    try await update()
    #expect(found.table != nil)
    // The sidebar has the focus
    host.rootView = Content(found: found, isOtherFocused: true)
    try await update()
    #expect(found.table == nil)
  }
}
#endif

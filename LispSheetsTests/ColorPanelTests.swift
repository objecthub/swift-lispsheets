//
//  ColorPanelTests.swift
//  LispSheetsTests
//

#if os(macOS)
import AppKit
import LispKitCS
import SwiftUI
import Testing
@testable import LispSheets

/// Tests of text views that get the focus while the user chooses a color in the inspector. All of
/// them use the same color panel.
@MainActor
@Suite(.serialized)
struct ColorPanelTests {
  private static let green = NSColor(srgbRed: 0, green: 1, blue: 0, alpha: 1)
  private static let blue = NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)

  @Test(arguments: [CellInput.Place.cell, .bar])
  func cellFieldKeepsColor(_ place: CellInput.Place) async throws {
    let actions = CellTextField.Actions(
      text: { "Text" }, change: { _ in }, commit: { _, _ in }, cancel: {},
      arrow: { _, _, _ in false }, toggleDollars: {}, references: { [] }, began: {}, ended: {})
    try await self.checkColor(whileFocusing: CellTextField(
      input: CellInput(), place: place, isEditable: true,
      look: CellTextField.Look(font: .systemFont(ofSize: 13)), actions: actions))
  }

  @Test func codeEditorKeepsColor() async throws {
    try await self.checkColor(whileFocusing: CodeEditor(
      text: "(+ 1 2)", options: .program, isEditable: true, state: CodeEditorState(),
      isReady: false, undoManager: nil, change: { _ in }, commit: {}, focused: {}))
  }

  /// Gives the focus to the text view in `content` while a color well is active, like the one of
  /// the inspector after the user has chosen a color.
  private func checkColor(whileFocusing content: some View) async throws {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let root = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
    let host = NSHostingView(rootView: content)
    host.frame = NSRect(x: 0, y: 0, width: 300, height: 100)
    let well = NSColorWell(frame: NSRect(x: 0, y: 120, width: 60, height: 30))
    root.addSubview(host)
    root.addSubview(well)
    window.contentView = root
    window.makeKeyAndOrderFront(nil)
    root.layoutSubtreeIfNeeded()
    defer {
      well.deactivate()
      NSColorPanel.shared.orderOut(nil)
      window.close()
    }
    let view = try #require(self.textView(in: host))
    well.color = ColorPanelTests.green
    well.activate(true)
    // The panel only follows the focus once it is open, and a moment later
    try await Task.sleep(for: .milliseconds(200))
    window.makeKey()
    #expect(window.makeFirstResponder(view))
    try await Task.sleep(for: .milliseconds(200))
    #expect(window.firstResponder === view)
    #expect(well.isActive)
    #expect(well.color == ColorPanelTests.green)
    // The panel still changes the color that the user chooses, but not the text with the focus
    let textColor = view.textColor
    NSColorPanel.shared.color = ColorPanelTests.blue
    view.changeColor(NSColorPanel.shared)
    try await Task.sleep(for: .milliseconds(200))
    #expect(well.color == ColorPanelTests.blue)
    #expect(view.textColor == textColor)
  }

  private func textView(in view: NSView) -> NSTextView? {
    return view as? NSTextView ?? view.subviews.lazy.compactMap { self.textView(in: $0) }.first
  }
}
#endif

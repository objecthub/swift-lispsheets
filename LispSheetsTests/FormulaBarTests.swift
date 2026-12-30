//
//  FormulaBarTests.swift
//  LispSheetsTests
//

#if os(macOS)
import SwiftUI
import Testing
@testable import LispSheets

/// Tests of the size of the text fields in the formula bar
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct FormulaBarTests {

  private func contentField(in view: NSView) -> CellTextView? {
    return view as? CellTextView ?? view.subviews.lazy.compactMap(self.contentField).first
  }

  /// The formula bar grows on top of the grid, and keeps the focus and the first line.
  @Test func growsWhileTyping() async throws {
    let defaults = try #require(UserDefaults(suiteName: "test." + UUID().uuidString))
    let model = WorkbookModel(codeTrust: CodeTrust(defaults: defaults))
    let sheet = try model.addSheet(named: "Sheet1")
    let pos = CellPosition(column: 0, row: 0)
    try model.setCell("'1\n2\n3", at: pos, sheet: sheet)
    await model.waitUntilIdle()
    let host = NSHostingView(rootView: WorkbookView(model: model, problems: []))
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 400),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    defer {
      window.close()
    }
    func update() async throws {
      try await Task.sleep(for: .milliseconds(300))
      host.layoutSubtreeIfNeeded()
    }
    try await update()
    let view = try #require(self.contentField(in: host))
    let scrollView = try #require(view.enclosingScrollView)
    let line = CellTextField.Look.lineHeight(of: try #require(view.font))
    func height(_ lines: Int) -> CGFloat {
      return FieldStyle.height + CGFloat(lines - 1) * line
    }
    #expect(scrollView.frame.height == height(1))
    #expect(window.makeFirstResponder(view))
    try await update()
    #expect(scrollView.frame.height == height(3))
    for lines in 4...8 {
      view.insertText("\n\(lines)", replacementRange: NSRange(location: view.string.utf16.count,
                                                            length: 0))
      try await update()
      #expect(scrollView.frame.height == height(min(lines, CellTextField.maxLines)))
      if lines <= CellTextField.maxLines {
        // The first line is visible
        #expect(scrollView.contentView.bounds.minY == view.frame.minY)
      }
    }
    #expect(self.contentField(in: host) === view)
    #expect(window.firstResponder === view)
    // Long lines continue in the next one
    view.string = ""
    view.insertText(String(repeating: "word ", count: 40), replacementRange: view.selectedRange())
    try await update()
    #expect(scrollView.frame.height > height(1))
    // It gets small again when the input ends
    view.cancelOperation(nil)
    try await update()
    #expect(scrollView.frame.height == height(1))
    #expect(model.input(at: pos, sheet: sheet)?.hasSuffix("3") ?? false)
  }

  /// Nothing moves when the field grows.
  @Test func takesThePlaceOfOneLine() {
    for height in [FieldStyle.height, 100] {
      let field = ExpandingField(isFocused: true) {
        Color.clear
          .frame(height: height)
      }
      #expect(NSHostingView(rootView: field.frame(width: 200)).fittingSize.height ==
                FieldStyle.height)
    }
    // Neither when the buttons appear
    for isProminent in [false, true] {
      let button = FieldButton("Enter", systemImage: "checkmark", isProminent: isProminent) {}
      #expect(NSHostingView(rootView: button).fittingSize ==
                CGSize(width: FieldStyle.height, height: FieldStyle.height))
    }
  }
}
#endif

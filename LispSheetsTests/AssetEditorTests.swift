//
//  AssetEditorTests.swift
//  LispSheetsTests
//

import Foundation
import SwiftUI
import Testing
@testable import LispSheets

@MainActor
struct AssetEditorTests {

  @Test(arguments: [
    ("a.csv", "text.document"), ("b/a.TSV", "text.document"), ("a.txt", "text.document"),
    ("a.json", "text.document"), ("a.yaml", "text.document"), ("a.xml", "text.document"),
    ("a.html", "text.document"), ("a.log", "text.document"), ("a.md", "text.page"),
    ("a.markdown", "text.page"), ("a.rtf", "richtext.page"), ("a.rtfd", "richtext.page"),
    ("a.doc", "richtext.page"), ("a.docx", "richtext.page"), ("a.pages", "richtext.page"),
    ("a.odt", "richtext.page"), ("a.zip", "zipper.page"), ("a.png", "photo"),
    ("a.svg", "photo"), ("a.scm", "ellipsis.curlybraces"), ("a.sqlite", "cylinder"),
    ("a.pdf", "document"), ("a", "document")
  ])
  func symbols(name: String, symbol: String) {
    #expect(AssetIcon.symbol(forFile: name) == symbol)
    #if os(macOS)
    #expect(NSImage(systemSymbolName: symbol, accessibilityDescription: nil) != nil)
    #else
    #expect(UIImage(systemName: symbol) != nil)
    #endif
  }

  @Test(arguments: [("", nil), ("a", nil), ("a\n", .lf), ("a\r\nb\r\n", .crlf), ("a\rb", .cr),
                    ("a\r\nb\n", .mixed), ("a\n\rb", .mixed)] as [(String, LineEnding?)])
  func lineEndings(text: String, ending: LineEnding?) {
    #expect(CodeLines(text).ending == ending)
  }

  #if os(macOS)
  private func makeModel(_ name: String, _ text: String) throws -> WorkbookModel {
    let defaults = try #require(UserDefaults(suiteName: "test." + UUID().uuidString))
    let model = WorkbookModel(codeTrust: CodeTrust(defaults: defaults))
    try model.addAssets([ImportedFile(path: name, data: Data(text.utf8))])
    return model
  }

  /// Shows an asset, and returns the window and the view with its text.
  private func show(_ name: String, _ model: WorkbookModel) async throws -> (NSWindow, NSTextView) {
    let host = NSHostingView(rootView: EditorView(model: model, name: name))
    host.sizingOptions = []
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 300),
                          styleMask: [.titled], backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    window.contentView = host
    host.layoutSubtreeIfNeeded()
    func find(_ view: NSView) -> NSTextView? {
      return view as? CodeTextView ?? view.subviews.lazy.compactMap(find).first
    }
    return (window, try #require(find(host)))
  }

  private struct EditorView: View {
    let model: WorkbookModel
    let name: String
    @State private var draft = AssetDraft()

    var body: some View {
      if let entry = self.model.workbook.assets[self.name] {
        AssetEditor(model: self.model, draft: self.draft, entry: entry, isDocumentEditable: true) {}
      }
    }
  }

  private func text(_ name: String, _ model: WorkbookModel) throws -> String {
    return String(decoding: try model.assets.data(ofAsset: name), as: UTF8.self)
  }

  /// Waits until the document has the text.
  private func wait(for text: String, _ name: String, _ model: WorkbookModel) async throws {
    for _ in 0..<50 where try self.text(name, model) != text {
      try await Task.sleep(for: .milliseconds(100))
    }
    #expect(try self.text(name, model) == text)
  }

  @Test func lockedTextCanBeReadButNotChanged() async throws {
    let text = (1...200).map { "line \($0)\n" }.joined()
    let model = try self.makeModel("a.txt", text)
    let (window, view) = try await self.show("a.txt", model)
    #expect(view.string == text && !view.isEditable && view.isSelectable)
    let scrollView = try #require(view.enclosingScrollView)
    #expect(view.frame.height > scrollView.contentSize.height)
    view.scrollRangeToVisible(NSRange(location: (text as NSString).length, length: 0))
    #expect(scrollView.contentView.bounds.minY > 0)
    window.makeFirstResponder(view)
    view.selectAll(nil)
    view.deleteBackward(nil)
    #expect(view.string == text)
    try model.setAsset("a.txt", isLocked: false)
    for _ in 0..<50 where !view.isEditable {
      try await Task.sleep(for: .milliseconds(100))
    }
    #expect(view.isEditable && view.string == text)
    window.close()
  }

  @Test func newLinesEndLikeTheOthers() async throws {
    let model = try self.makeModel("a.tsv", "a\tb\r\n1\t2\r\n")
    try model.setAsset("a.tsv", isLocked: false)
    let (window, view) = try await self.show("a.tsv", model)
    window.makeFirstResponder(view)
    view.setSelectedRange(NSRange(location: (view.string as NSString).length, length: 0))
    view.insertText("3", replacementRange: view.selectedRange())
    view.insertTab(nil)
    view.insertText("4", replacementRange: view.selectedRange())
    view.insertNewline(nil)
    try await self.wait(for: "a\tb\r\n1\t2\r\n3\t4\r\n", "a.tsv", model)
    window.close()
  }
  #endif
}

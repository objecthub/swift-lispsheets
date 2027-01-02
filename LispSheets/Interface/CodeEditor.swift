//
//  CodeEditor.swift
//  LispSheets
//

#if os(macOS)
import LispKitCS
import SwiftUI

///
/// Analyzes code for the editors of all windows. It has an interpreter of its own, since those of
/// the workbooks may be busy in the background. It never runs code.
///
@Observable
final class CodeAnalyzer {
  static let shared = CodeAnalyzer()

  /// Longer code has no colors, since the analysis would make typing slow.
  static let maxLength = 200_000

  private var engine: SchemeEngine? = nil
  @ObservationIgnored private var isStarting = false

  var isReady: Bool {
    return self.engine != nil
  }

  /// Creates the interpreter in the background when the first editor appears.
  func start() async {
    guard self.engine == nil && !self.isStarting else {
      return
    }
    self.isStarting = true
    let result = EngineResult()
    await EvaluationJob().run { _ in
      result.engine = try? SchemeEngine()
    }
    self.engine = result.engine
    self.isStarting = false
  }

  /// Returns nil as long as there is no interpreter, and for long code.
  func analysis(of source: String, _ options: CSOptions) -> CSSourceAnalysis? {
    guard let engine = self.engine, source.utf16.count <= CodeAnalyzer.maxLength else {
      return nil
    }
    return CSSourceAnalysis(program: source, options: options, in: engine.cs)
  }

  private nonisolated final class EngineResult: @unchecked Sendable {
    var engine: SchemeEngine? = nil
  }
}

///
/// What the views around an editor need to know about it
///
@Observable
final class CodeEditorState {
  fileprivate(set) var diagnostics: [CSSourceAnalysis.Diagnostic] = []
  /// The line and the column of the cursor, counted from 1
  fileprivate(set) var cursor = (line: 1, column: 1)
  fileprivate(set) var lineCount = 1
  fileprivate(set) var lineEnding: LineEnding? = nil
  @ObservationIgnored fileprivate weak var view: CodeTextView? = nil

  /// Selects the code to which an error belongs.
  func select(_ diagnostic: CSSourceAnalysis.Diagnostic) {
    self.view?.select(diagnostic.range.nsRange)
  }
}

///
/// An editor for code with syntax colors, line numbers and matching brackets, or for other text, which
/// only has line numbers
///
struct CodeEditor: NSViewRepresentable {
  let text: String
  /// Nil for text that is not code
  let options: CSOptions?
  let isEditable: Bool
  /// Can the document be changed? Otherwise, there is no undo.
  var isDocumentEditable: Bool? = nil
  let state: CodeEditorState
  /// Can the code be analyzed? The analyzer needs a moment after the start of the app.
  let isReady: Bool
  /// The undo manager of the document. The editor has none of its own.
  let undoManager: UndoManager?
  var hasLineNumbers = true
  /// Called when the user has changed the text
  let change: (String) -> Void
  /// Puts the text into the document
  let commit: () -> Void
  /// Called when the editor gets the focus
  let focused: () -> Void

  func makeNSView(context: Context) -> NSScrollView {
    let view = CodeTextView(usingTextLayoutManager: false)
    view.setUp(hasLineNumbers: self.hasLineNumbers)
    let scrollView = NSScrollView()
    scrollView.hasVerticalScroller = true
    scrollView.autohidesScrollers = true
    scrollView.borderType = .noBorder
    scrollView.documentView = view
    self.update(view)
    view.setSelectedRange(NSRange(location: 0, length: 0))
    return scrollView
  }

  func updateNSView(_ scrollView: NSScrollView, context: Context) {
    if let view = scrollView.documentView as? CodeTextView {
      self.update(view)
    }
  }

  private func update(_ view: CodeTextView) {
    self.state.view = view
    view.state = self.state
    view.documentUndoManager = self.undoManager
    view.onChange = self.change
    view.onCommit = self.commit
    view.onFocus = self.focused
    view.isEditable = self.isEditable
    view.canUndo = self.isDocumentEditable ?? self.isEditable
    view.update(self.text, self.options, isReady: self.isReady)
  }
}

///
/// The text view of a code editor. It uses the older layout manager of AppKit, which can color text
/// without changing it.
///
final class CodeTextView: NSTextView {
  fileprivate weak var state: CodeEditorState? = nil
  fileprivate weak var documentUndoManager: UndoManager? = nil
  fileprivate var onChange: (String) -> Void = { _ in }
  fileprivate var onCommit: () -> Void = {}
  fileprivate var onFocus: () -> Void = {}
  fileprivate var canUndo = true

  /// Nil for text that is not code
  private var options: CSOptions? = CSOptions.program
  private var isReady = false
  private var lines = CodeLines("")

  /// The text as its code units, and as a string of Swift. Reading the characters of `string` one by
  /// one is very slow after an edit in the middle of a long text.
  private var units: [UInt16] = []
  private var text = ""

  /// The analysis of the current text; nil while the user is typing
  private var analysis: CSSourceAnalysis? = nil
  private var pendingAnalysis: Task<Void, Never>? = nil
  private var markedBrackets: [NSRange] = []

  private var isUpdatingState = false

  private var hasLineNumbers = true
  /// The width of the area with the line numbers
  private var gutterWidth: CGFloat = -1

  private static let codeFont = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
  private static let numberFont = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)

  private static let attributes: [NSAttributedString.Key: Any] =
    [.font: CodeTextView.codeFont, .foregroundColor: NSColor.textColor]

  fileprivate func setUp(hasLineNumbers: Bool) {
    self.hasLineNumbers = hasLineNumbers
    self.isRichText = false
    // With the focus, it would put its color into the color panel, which passes it on to the color
    // that the user is choosing in the inspector
    self.usesFontPanel = false
    // The document has the undo steps. Two histories of the same text would contradict each other.
    self.allowsUndo = false
    self.usesFindBar = true
    self.isIncrementalSearchingEnabled = true
    self.isAutomaticQuoteSubstitutionEnabled = false
    self.isAutomaticDashSubstitutionEnabled = false
    self.isAutomaticTextReplacementEnabled = false
    self.isAutomaticSpellingCorrectionEnabled = false
    self.isAutomaticTextCompletionEnabled = false
    self.isAutomaticLinkDetectionEnabled = false
    self.isAutomaticDataDetectionEnabled = false
    self.isContinuousSpellCheckingEnabled = false
    self.isGrammarCheckingEnabled = false
    self.smartInsertDeleteEnabled = false
    self.font = CodeTextView.codeFont
    self.typingAttributes = CodeTextView.attributes
    self.drawsBackground = true
    self.backgroundColor = .textBackgroundColor
    self.minSize = .zero
    self.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude,
                          height: CGFloat.greatestFiniteMagnitude)
    self.isVerticallyResizable = true
    self.isHorizontallyResizable = false
    self.autoresizingMask = [.width]
    self.textContainer?.widthTracksTextView = true
    self.updateGutter()
    // Only what is visible is laid out, which matters for long texts
    self.layoutManager?.allowsNonContiguousLayout = true
    self.setAccessibilityLabel(String(localized: "Code"))
  }

  // MARK: - Text

  /// Shows the text of the document, which is different from the visible one after undo.
  fileprivate func update(_ text: String, _ options: CSOptions?, isReady: Bool) {
    if self.options != options || self.isReady != isReady {
      self.options = options
      self.isReady = isReady
      self.setAccessibilityLabel(options == nil ? String(localized: "Text") :
                                   String(localized: "Code"))
      self.analyzeLater(after: .zero)
    }
    // While an input method composes characters, the text is not finished
    guard !self.hasMarkedText(), let storage = self.textStorage,
          text != self.text, let change = TextChange(from: self.units, to: text) else {
      return
    }
    storage.replaceCharacters(in: change.range,
                              with: NSAttributedString(string: change.replacement,
                                                       attributes: CodeTextView.attributes))
    self.textChanged(analyzesAfter: .zero)
    self.setSelectedRange(NSRange(location: change.range.location +
                                    (change.replacement as NSString).length, length: 0))
    if self.window != nil {
      self.scrollRangeToVisible(self.selectedRange())
    }
  }

  override func didChangeText() {
    super.didChangeText()
    self.textChanged(analyzesAfter: .milliseconds(150))
    self.onChange(self.text)
  }

  private func textChanged(analyzesAfter delay: Duration) {
    self.unmarkBrackets()
    self.analysis = nil
    let string = self.string as NSString
    self.units = [UInt16](unsafeUninitializedCapacity: string.length) { buffer, count in
      count = string.length
      if let address = buffer.baseAddress {
        string.getCharacters(address, range: NSRange(location: 0, length: count))
      }
    }
    self.text = String(decoding: self.units, as: UTF16.self)
    self.lines = CodeLines(self.units)
    self.updateGutter()
    self.updateState()
    self.analyzeLater(after: delay)
  }

  /// Tells the views around the editor where the cursor is. Not at once, since this can happen while
  /// they are being updated.
  private func updateState() {
    guard !self.isUpdatingState else {
      return
    }
    self.isUpdatingState = true
    Task { [weak self] in
      self?.isUpdatingState = false
      guard let self, let state = self.state else {
        return
      }
      let text = self.string as NSString
      let offset = min(self.selectedRange().location, text.length)
      let line = self.lines.line(at: offset)
      let start = self.lines.starts[line]
      // In a very long line, counting the characters would take too long
      let column = offset - start > 10_000 ? offset - start :
        text.substring(with: NSRange(location: start, length: offset - start)).count
      if state.cursor != (line + 1, column + 1) {
        state.cursor = (line + 1, column + 1)
      }
      if state.lineCount != self.lines.count {
        state.lineCount = self.lines.count
      }
      if state.lineEnding != self.lines.ending {
        state.lineEnding = self.lines.ending
      }
    }
  }

  fileprivate func select(_ range: NSRange) {
    let length = (self.string as NSString).length
    guard range.location <= length else {
      return
    }
    self.window?.makeFirstResponder(self)
    self.setSelectedRange(NSRange(location: range.location,
                                  length: min(range.length, length - range.location)))
    self.scrollRangeToVisible(self.selectedRange())
  }

  override func becomeFirstResponder() -> Bool {
    let result = super.becomeFirstResponder()
    if result {
      // Not while the focus is still changing
      Task {
        self.onFocus()
      }
    }
    return result
  }

  // MARK: - Undo

  /// The menu Edit sends this to the view with the focus.
  @objc func undo(_ sender: Any?) {
    // Otherwise, undo would change the text before the one that was typed last
    self.onCommit()
    self.documentUndoManager?.undo()
  }

  @objc func redo(_ sender: Any?) {
    self.onCommit()
    self.documentUndoManager?.redo()
  }

  override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
    switch item.action {
      case #selector(self.undo(_:)):
        self.onCommit()
        (item as? NSMenuItem)?.title = self.documentUndoManager?.undoMenuItemTitle ?? "Undo"
        return self.canUndo && self.documentUndoManager?.canUndo ?? false
      case #selector(self.redo(_:)):
        self.onCommit()
        (item as? NSMenuItem)?.title = self.documentUndoManager?.redoMenuItemTitle ?? "Redo"
        return self.canUndo && self.documentUndoManager?.canRedo ?? false
      default:
        return super.validateUserInterfaceItem(item)
    }
  }

  // MARK: - Typing

  /// The offset of the innermost bracket that is open at `offset`
  private func openBracket(at offset: Int) -> Int? {
    if self.analysis == nil {
      self.analyze()
    }
    return self.analysis?.bracketPairs.last {
      $0.open.utf16.lowerBound < offset && ($0.close.map { $0.utf16.lowerBound >= offset } ?? true)
    }?.open.utf16.lowerBound
  }

  override func insertNewline(_ sender: Any?) {
    let selection = self.selectedRange()
    let text = self.string as NSString
    let spaces = self.options.map { options in
      CodeIndentation.indentation(in: text, at: selection.location,
                                  bracket: self.openBracket(at: selection.location),
                                  syntax: options.syntax)
    } ?? ""
    // The new line ends like the others
    self.insertText((self.lines.ending ?? .lf).text + spaces, replacementRange: selection)
  }

  override func insertTab(_ sender: Any?) {
    guard self.options != nil else {
      super.insertTab(sender)
      return
    }
    self.insertText(String(repeating: " ", count: CodeIndentation.width),
                    replacementRange: self.selectedRange())
  }

  override func insertText(_ string: Any, replacementRange: NSRange) {
    let selection = self.selectedRange()
    if self.options?.syntax == .cs, let typed = string as? String, ["}", "]", ")"].contains(typed),
       selection.length == 0, !self.hasMarkedText() {
      // A closing bracket at the start of a line is aligned with the line of the opening one
      let text = self.string as NSString
      let start = CodeIndentation.lineStart(in: text, at: selection.location)
      let before = NSRange(location: start, length: selection.location - start)
      if before.length > 0, text.substring(with: before).allSatisfy(\.isWhitespace),
         let bracket = self.openBracket(at: selection.location) {
        let spaces = CodeIndentation.leadingSpaces(in: text, at: bracket)
        super.insertText(spaces + typed, replacementRange: before)
        return
      }
    }
    super.insertText(string, replacementRange: replacementRange)
  }

  /// Without this, the Escape key would show words of the dictionary.
  override func complete(_ sender: Any?) {}

  // MARK: - Analysis

  private func analyzeLater(after delay: Duration) {
    self.pendingAnalysis?.cancel()
    self.pendingAnalysis = Task { [weak self] in
      if delay > .zero {
        try? await Task.sleep(for: delay)
      }
      if !Task.isCancelled {
        self?.analyze()
      }
    }
  }

  private func analyze() {
    self.pendingAnalysis?.cancel()
    self.analysis = self.options.flatMap { CodeAnalyzer.shared.analysis(of: self.text, $0) }
    let diagnostics = self.analysis?.diagnostics ?? []
    self.color(diagnostics)
    self.markBrackets()
    if let state = self.state, state.diagnostics != diagnostics {
      state.diagnostics = diagnostics
    }
  }

  private func color(_ diagnostics: [CSSourceAnalysis.Diagnostic]) {
    guard let layout = self.layoutManager else {
      return
    }
    let all = NSRange(location: 0, length: (self.string as NSString).length)
    for key in [NSAttributedString.Key.foregroundColor, .underlineStyle, .underlineColor] {
      layout.removeTemporaryAttribute(key, forCharacterRange: all)
    }
    for highlight in self.analysis?.highlights ?? [] {
      if let color = CodeColors.color(of: highlight.syntaxClass) {
        layout.addTemporaryAttribute(.foregroundColor, value: color,
                                     forCharacterRange: highlight.range.nsRange)
      }
    }
    for diagnostic in diagnostics {
      var range = diagnostic.range.nsRange
      if range.length == 0 && range.location > 0 {
        // At the end of the text, there is nothing that could be underlined
        range = NSRange(location: range.location - 1, length: 1)
      }
      layout.addTemporaryAttributes([
        .underlineStyle: NSUnderlineStyle.thick.rawValue,
        .underlineColor: diagnostic.isError ? NSColor.systemRed : NSColor.systemOrange
      ], forCharacterRange: range)
    }
  }

  // MARK: - Brackets

  override func setSelectedRanges(_ ranges: [NSValue],
                                  affinity: NSSelectionAffinity,
                                  stillSelecting: Bool) {
    super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
    self.markBrackets()
    self.updateState()
  }

  /// Marks the bracket at the cursor and the one that belongs to it.
  private func markBrackets() {
    self.unmarkBrackets()
    let selection = self.selectedRange()
    guard selection.length == 0, let analysis = self.analysis,
          let other = analysis.matchingBracket(atUTF16Offset: selection.location),
          let own = analysis.matchingBracket(atUTF16Offset: other.utf16.lowerBound) else {
      return
    }
    self.markedBrackets = [own.nsRange, other.nsRange]
    for range in self.markedBrackets {
      self.layoutManager?.addTemporaryAttribute(.backgroundColor, value: CodeColors.bracket,
                                                forCharacterRange: range)
    }
  }

  private func unmarkBrackets() {
    let length = (self.string as NSString).length
    for range in self.markedBrackets where NSMaxRange(range) <= length {
      self.layoutManager?.removeTemporaryAttribute(.backgroundColor, forCharacterRange: range)
    }
    self.markedBrackets = []
  }

  // MARK: - Line numbers

  private func updateGutter() {
    let digits = max(2, String(self.lines.count).count)
    let digitWidth = ("0" as NSString).size(withAttributes: [.font: CodeTextView.numberFont]).width
    let width = self.hasLineNumbers ? (CGFloat(digits) * digitWidth + 24).rounded(.up) : 0
    if width != self.gutterWidth {
      self.gutterWidth = width
      // The inset is the same on both sides, but the text starts further to the right
      self.textContainerInset = NSSize(width: width / 2 + 4, height: 8)
      self.invalidateTextContainerOrigin()
    }
    // The numbers below an inserted line change
    self.needsDisplay = true
  }

  override var textContainerOrigin: NSPoint {
    return NSPoint(x: self.gutterWidth, y: self.textContainerInset.height)
  }

  override func drawBackground(in rect: NSRect) {
    super.drawBackground(in: rect)
    guard rect.minX < self.gutterWidth, let layout = self.layoutManager,
          let container = self.textContainer else {
      return
    }
    let origin = self.textContainerOrigin
    let area = NSRect(x: 0, y: rect.minY - origin.y, width: container.size.width,
                      height: rect.height)
    let glyphs = layout.glyphRange(forBoundingRect: area, in: container)
    let characters = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
    let length = (self.string as NSString).length
    let attributes: [NSAttributedString.Key: Any] =
      [.font: CodeTextView.numberFont, .foregroundColor: NSColor.secondaryLabelColor]
    for line in self.lines.line(at: characters.location)..<self.lines.count {
      let start = self.lines.starts[line]
      guard start <= NSMaxRange(characters) else {
        break
      }
      // The last line has no characters if the text ends with a line break
      let fragment = start < length ?
        layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: start),
                                effectiveRange: nil) : layout.extraLineFragmentRect
      let number = String(line + 1) as NSString
      let size = number.size(withAttributes: attributes)
      let baseline = fragment.minY + origin.y + layout.defaultBaselineOffset(for:
        CodeTextView.codeFont)
      number.draw(at: NSPoint(x: self.gutterWidth - 8 - size.width,
                              y: baseline - CodeTextView.numberFont.ascender),
                  withAttributes: attributes)
    }
  }
}

///
/// The colors of code in light and dark mode
///
private enum CodeColors {
  static let bracket = NSColor.systemYellow.withAlphaComponent(0.4)

  private static let keyword = CodeColors.color(0x9B2393, 0xFF7AB3)
  private static let name = CodeColors.color(0x0B5FA5, 0x6BC1FF)
  private static let parameter = CodeColors.color(0x2F7377, 0x78C2B3)
  private static let type = CodeColors.color(0x6C36A9, 0xD0A8FF)
  private static let number = CodeColors.color(0x1C00CF, 0xD9C97C)
  private static let string = CodeColors.color(0xB3261E, 0xFF8170)
  private static let reference = CodeColors.color(0xA85200, 0xFFA14F)
  private static let comment = CodeColors.color(0x5D6C79, 0x8C99A6)
  private static let symbol = CodeColors.color(0x7A5200, 0xD6B98C)

  private static func color(_ light: UInt32, _ dark: UInt32) -> NSColor {
    func make(_ rgb: UInt32) -> NSColor {
      return NSColor(srgbRed: CGFloat(rgb >> 16 & 0xFF) / 255,
                     green: CGFloat(rgb >> 8 & 0xFF) / 255,
                     blue: CGFloat(rgb & 0xFF) / 255,
                     alpha: 1)
    }
    let (lightColor, darkColor) = (make(light), make(dark))
    return NSColor(name: nil) { appearance in
      appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? darkColor : lightColor
    }
  }

  /// Returns nil for text in the standard color.
  static func color(of syntaxClass: CSSourceAnalysis.SyntaxClass) -> NSColor? {
    switch syntaxClass {
      case .keyword, .contextualKeyword, .boolean:
        return CodeColors.keyword
      case .definition:
        return CodeColors.name
      case .parameter:
        return CodeColors.parameter
      case .constructor:
        return CodeColors.type
      case .number, .date:
        return CodeColors.number
      case .string, .character:
        return CodeColors.string
      case .reference:
        return CodeColors.reference
      case .comment:
        return CodeColors.comment
      case .symbol:
        return CodeColors.symbol
      case .invalid:
        return .systemRed
      case .identifier, .operator, .punctuation:
        return nil
    }
  }
}

///
/// The bar above a program: its name, and the first error in its text
///
struct CodeBar: View {
  let title: String
  let state: CodeEditorState
  let needsRun: Bool
  /// Why the document could not take over the text
  let error: String?

  var body: some View {
    HStack(spacing: 10) {
      Label {
        Text(verbatim: self.title)
          .fontWeight(.semibold)
          .lineLimit(1)
      } icon: {
        Image(systemName: "ellipsis.curlybraces")
          .foregroundStyle(.tint)
      }
      .layoutPriority(1)
      Spacer(minLength: 0)
      Group {
        if let error = self.error {
          Text(verbatim: error)
            .foregroundStyle(.red)
        } else if let first = self.state.diagnostics.first(where: \.isError) ??
                    self.state.diagnostics.first {
          Button {
            self.state.select(first)
          } label: {
            Label {
              Text("Line \(first.range.start.line): \(first.message)")
            } icon: {
              Image(systemName: "exclamationmark.triangle")
            }
          }
          .buttonStyle(.plain)
          .foregroundStyle(first.isError ? .red : .orange)
          .help("Show this place in the code")
        } else if self.needsRun {
          Text("Changes take effect when the programs run again.")
            .foregroundStyle(.secondary)
        }
      }
      .font(.callout)
      .lineLimit(1)
    }
    .padding(.horizontal, 12)
    .frame(height: 36)
  }
}
#endif

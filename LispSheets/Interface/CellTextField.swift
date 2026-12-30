//
//  CellTextField.swift
//  LispSheets
//

#if os(macOS)
import AppKit
import SwiftUI

///
/// A text field for the content of a cell on macOS. There is one in the formula bar, and another
/// one on top of the cell while the user types there. Both show the same text (see `CellInput`).
///
struct CellTextField: NSViewRepresentable {

  /// How the text looks
  struct Look: Equatable {
    var font: NSFont
    var color: NSColor = .textColor
    /// The space at the left and right, and at the top
    var padding = CGSize(width: 6, height: 3)
    var alignment = NSTextAlignment.left
    /// Does the text continue in another line? Otherwise, it scrolls sideways.
    var wraps = false
    /// The additional space between letters
    var tracking: CGFloat = 0

    /// The look in the formula bar
    static var bar: Look {
      let font = NSFont.monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
      let padding = (FieldStyle.height - Look.lineHeight(of: font)) / 2
      return Look(font: font, padding: CGSize(width: 10, height: padding), wraps: true,
                  tracking: FieldStyle.tracking * font.pointSize)
    }

    static func lineHeight(of font: NSFont) -> CGFloat {
      return NSLayoutManager().defaultLineHeight(for: font)
    }
  }

  /// What happens when the user types
  struct Actions {
    /// Asks for the content of the cell, or for what the user is typing. It is also called between
    /// updates of the view.
    let text: () -> String
    let change: (String) -> Void
    /// Ends the input and moves by a number of columns and rows
    let commit: (Int, Int) -> Void
    let cancel: () -> Void
    /// Handles an arrow key, with true for the Shift key. Returns false if it moves the cursor.
    let arrow: (Int, Int, Bool) -> Bool
    /// Adds dollar signs to a reference, or removes them
    let toggleDollars: () -> Void
    /// Asks for the references in the text, which have colors
    let references: () -> [FormulaText.Reference]
    /// Called when the field got the focus
    let began: () -> Void
    /// Called when the field lost the focus
    let ended: () -> Void
  }

  let input: CellInput
  let place: CellInput.Place
  let isEditable: Bool
  let look: Look
  let actions: Actions

  /// The number of lines in the formula bar after which the text scrolls
  static let maxLines = 6

  /// Does this field have the focus, or should it have it?
  fileprivate var isActive: Bool {
    return self.input.isFormulaActive && self.input.place == self.place
  }

  func makeNSView(context: Context) -> NSScrollView {
    let view = CellTextView(frame: .zero)
    view.setUp(self)
    let scrollView = CellScrollView()
    scrollView.drawsBackground = false
    scrollView.borderType = .noBorder
    scrollView.hasVerticalScroller = self.place == .bar
    scrollView.autohidesScrollers = true
    scrollView.scrollerStyle = .overlay
    scrollView.hasHorizontalScroller = false
    scrollView.verticalScrollElasticity = .none
    scrollView.horizontalScrollElasticity = .none
    scrollView.documentView = view
    return scrollView
  }

  func updateNSView(_ scrollView: NSScrollView, context: Context) {
    (scrollView.documentView as? CellTextView)?.update(self)
  }

  func sizeThatFits(_ proposal: ProposedViewSize,
                    nsView: NSScrollView,
                    context: Context) -> CGSize? {
    guard self.place == .bar else {
      // It gets its size from the grid
      return proposal.replacingUnspecifiedDimensions()
    }
    let width = proposal.replacingUnspecifiedDimensions().width
    let lines = self.isActive ? self.lineCount(width: width - 2 * self.look.padding.width) : 1
    return CGSize(width: width, height: CGFloat(lines) * Look.lineHeight(of: self.look.font) +
                    2 * self.look.padding.height)
  }

  /// The number of visible lines if the text has the given width
  private func lineCount(width: CGFloat) -> Int {
    let charWidth = self.look.font.maximumAdvancement.width + self.look.tracking
    guard width > charWidth, charWidth > 0 else {
      return 1
    }
    // More characters do not fit into the visible lines anyway
    let maxLength = Int(width / charWidth + 1) * CellTextField.maxLines
    var text = String(self.actions.text().prefix(maxLength))
    if text.last?.isNewline ?? true {
      // The cursor is in the last line, although it is empty
      text += " "
    }
    let height = (text as NSString).boundingRect(
      with: CGSize(width: width, height: .greatestFiniteMagnitude),
      options: [.usesLineFragmentOrigin, .usesFontLeading],
      attributes: [.font: self.look.font, .kern: self.look.tracking]).height
    let lines = Int((height / Look.lineHeight(of: self.look.font)).rounded())
    return min(max(lines, 1), CellTextField.maxLines)
  }
}

///
/// Shows the first line again when the height has grown to that of the text
///
private final class CellScrollView: NSScrollView {
  override func setFrameSize(_ size: NSSize) {
    super.setFrameSize(size)
    guard let view = self.documentView else {
      return
    }
    let maxY = max(view.frame.minY, view.frame.maxY - self.contentSize.height)
    if self.contentView.bounds.minY > maxY {
      self.contentView.scroll(to: NSPoint(x: self.contentView.bounds.minX, y: maxY))
      self.reflectScrolledClipView(self.contentView)
    }
  }
}

///
/// The text view of a `CellTextField`
///
final class CellTextView: NSTextView {
  private var field: CellTextField? = nil

  /// The undo steps of what is being typed. The document only has one for the whole input.
  private let typingUndoManager = UndoManager()

  /// Is the text or the selection changed by the app rather than by the user?
  private var isUpdating = false

  private static let f2: UInt16 = 120
  private static let f4: UInt16 = 118

  fileprivate func setUp(_ field: CellTextField) {
    self.isRichText = false
    // With the focus, it would put its color into the color panel, which passes it on to the color
    // that the user is choosing in the inspector
    self.usesFontPanel = false
    self.importsGraphics = false
    self.allowsUndo = true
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
    self.drawsBackground = false
    self.textStorage?.delegate = self
    self.textContainer?.lineFragmentPadding = 0
    self.minSize = .zero
    self.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude,
                          height: CGFloat.greatestFiniteMagnitude)
    self.isVerticallyResizable = true
    self.isHorizontallyResizable = !field.look.wraps
    self.autoresizingMask = field.look.wraps ? [.width] : []
    self.textContainer?.widthTracksTextView = field.look.wraps
    if !field.look.wraps {
      self.textContainer?.size = NSSize(width: CGFloat.greatestFiniteMagnitude,
                                        height: CGFloat.greatestFiniteMagnitude)
    }
    self.setAccessibilityLabel(String(localized: "Content of the cell"))
    self.update(field)
  }

  // MARK: - Updates

  /// Should this field have the focus?
  private var isActive: Bool {
    return self.field?.isActive ?? false
  }

  private var hasFocus: Bool {
    return self.window?.firstResponder === self
  }

  fileprivate func update(_ field: CellTextField) {
    let oldLook = self.field?.look
    self.field = field
    if oldLook != field.look {
      self.font = field.look.font
      self.textColor = field.look.color
      self.insertionPointColor = field.look.color
      let paragraph = NSMutableParagraphStyle()
      paragraph.alignment = field.look.alignment
      self.defaultParagraphStyle = paragraph
      self.typingAttributes = [.font: field.look.font, .foregroundColor: field.look.color,
                               .paragraphStyle: paragraph, .kern: field.look.tracking]
      self.alignment = field.look.alignment
      self.textContainerInset = field.look.padding
    }
    // The document cannot be edited for a moment while it is saved, which must not take the focus
    // away
    self.isEditable = field.isEditable || self.isActive
    self.isSelectable = true
    self.updateLines()
    self.updateText()
    self.updateColors()
    self.updateFocus()
  }

  /// Without the focus, the formula bar has one line, with an ellipsis if there is more text.
  private func updateLines() {
    guard let field = self.field, field.place == .bar, let container = self.textContainer else {
      return
    }
    let maxLines = field.isActive ? 0 : 1
    if container.maximumNumberOfLines != maxLines {
      container.maximumNumberOfLines = maxLines
      container.lineBreakMode = maxLines == 1 ? .byTruncatingTail : .byWordWrapping
    }
  }

  private func updateText() {
    // While an input method composes characters, the text is not finished
    guard let text = self.field?.actions.text(), text != self.string,
          !self.hasMarkedText() else {
      return
    }
    self.isUpdating = true
    defer {
      self.isUpdating = false
    }
    let length = (text as NSString).length
    if !self.isActive || self.field?.input.draft == nil {
      self.typingUndoManager.removeAllActions()
      self.string = text
    } else if let change = TextChange(from: self.string, to: text) {
      // Undo also reverts references that were inserted. Each one is a step of its own, apart from
      // what was typed before and after it.
      self.breakUndoCoalescing()
      self.insertText(change.replacement, replacementRange: change.range)
      self.breakUndoCoalescing()
    }
    if self.isActive {
      self.showCursor()
    } else {
      self.setSelectedRange(NSRange(location: length, length: 0))
      self.scroll(.zero)
    }
  }

  /// Moves the cursor to where it was in the other text field, or behind a new reference.
  private func showCursor() {
    let length = (self.string as NSString).length
    if let cursor = self.field?.input.cursor, cursor.upperBound <= length {
      self.setSelectedRange(cursor)
    }
    self.scrollRangeToVisible(self.selectedRange())
  }

  private func updateColors() {
    guard let field = self.field, let layout = self.layoutManager, !self.hasMarkedText() else {
      return
    }
    let length = (self.string as NSString).length
    layout.removeTemporaryAttribute(.foregroundColor,
                                    forCharacterRange: NSRange(location: 0, length: length))
    for reference in field.actions.references() where reference.range.upperBound <= length {
      layout.addTemporaryAttribute(.foregroundColor,
                                   value: ReferenceColors.platformColor(reference.color),
                                   forCharacterRange: reference.range)
    }
  }

  private func updateFocus() {
    guard let window = self.window, self.isActive != self.hasFocus else {
      return
    }
    if self.isActive {
      if let field = self.field, field.place == .cell, let view = window.firstResponder as? NSView,
         !(view is NSText) {
        field.input.gridView = view
      }
      self.isUpdating = true
      window.makeFirstResponder(self)
      self.showCursor()
      self.isUpdating = false
    } else {
      window.makeFirstResponder(nil)
    }
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    self.updateFocus()
  }

  // MARK: - Focus

  override func becomeFirstResponder() -> Bool {
    let result = super.becomeFirstResponder()
    if result, let field = self.field, !self.isActive {
      // The user has clicked into the field. The next update of the views must know it already.
      field.input.place = field.place
      field.input.isFormulaActive = true
      field.actions.began()
    }
    return result
  }

  override func resignFirstResponder() -> Bool {
    let result = super.resignFirstResponder()
    if result {
      self.setSelectedRange(NSRange(location: self.selectedRange().location, length: 0))
      if self.isActive, let field = self.field {
        field.input.isFormulaActive = false
        field.actions.ended()
      }
      self.scroll(.zero)
    }
    return result
  }

  /// With a click, the user starts to edit the text itself.
  override func mouseDown(with event: NSEvent) {
    self.field?.input.beginMovingCursor()
    super.mouseDown(with: event)
  }

  // MARK: - Typing

  override var undoManager: UndoManager? {
    return self.typingUndoManager
  }

  /// The menu Edit sends these to the view with the focus. Otherwise, the window would undo changes
  /// of the document.
  @objc func undo(_ sender: Any?) {
    self.typingUndoManager.undo()
  }

  @objc func redo(_ sender: Any?) {
    self.typingUndoManager.redo()
  }

  override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
    switch item.action {
      case #selector(self.undo(_:)):
        return self.typingUndoManager.canUndo
      case #selector(self.redo(_:)):
        return self.typingUndoManager.canRedo
      default:
        return super.validateUserInterfaceItem(item)
    }
  }

  override func didChangeText() {
    super.didChangeText()
    guard !self.isUpdating, let field = self.field else {
      return
    }
    field.actions.change(self.string)
    field.input.moveCursor(to: self.selectedRange(), afterTyping: true)
    self.updateColors()
  }

  override func setSelectedRanges(_ ranges: [NSValue],
                                  affinity: NSSelectionAffinity,
                                  stillSelecting: Bool) {
    super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
    // While a key changes the text, the input still has the old one
    if !self.isUpdating, self.isActive, self.hasFocus, let field = self.field,
       field.actions.text() == self.string {
      field.input.moveCursor(to: self.selectedRange())
    }
  }

  override func insertText(_ string: Any, replacementRange: NSRange) {
    if !self.isUpdating, let typed = string as? String, FormulaText.needsSpaces(typed),
       let input = self.field?.input, let inserted = input.inserted,
       inserted.range.upperBound == self.selectedRange().location,
       input.draft?.hasPrefix("=") ?? false {
      // Without a space, an operator after a reference would be a part of a name
      super.insertText(" " + typed, replacementRange: replacementRange)
      return
    }
    super.insertText(string, replacementRange: replacementRange)
  }

  override func keyDown(with event: NSEvent) {
    guard self.isActive else {
      // The input has ended, but the views are not updated yet. The key is not for the old text.
      self.nextResponder?.keyDown(with: event)
      return
    }
    if event.keyCode == CellTextView.f2, let input = self.field?.input {
      input.toggleArrows()
      return
    } else if event.keyCode == CellTextView.f4 {
      self.field?.actions.toggleDollars()
      return
    }
    super.keyDown(with: event)
  }

  override func insertNewline(_ sender: Any?) {
    self.field?.actions.commit(0, 1)
  }

  override func insertTab(_ sender: Any?) {
    self.field?.actions.commit(1, 0)
  }

  override func insertBacktab(_ sender: Any?) {
    self.field?.actions.commit(-1, 0)
  }

  override func cancelOperation(_ sender: Any?) {
    self.field?.actions.cancel()
  }

  /// Without this, the Escape key would show words of the dictionary.
  override func complete(_ sender: Any?) {}

  override func moveLeft(_ sender: Any?) {
    if !self.handleArrow(-1, 0, false) {
      super.moveLeft(sender)
    }
  }

  override func moveLeftAndModifySelection(_ sender: Any?) {
    if !self.handleArrow(-1, 0, true) {
      super.moveLeftAndModifySelection(sender)
    }
  }

  override func moveRight(_ sender: Any?) {
    if !self.handleArrow(1, 0, false) {
      super.moveRight(sender)
    }
  }

  override func moveRightAndModifySelection(_ sender: Any?) {
    if !self.handleArrow(1, 0, true) {
      super.moveRightAndModifySelection(sender)
    }
  }

  override func moveUp(_ sender: Any?) {
    if !self.handleArrow(0, -1, false) {
      super.moveUp(sender)
    }
  }

  override func moveUpAndModifySelection(_ sender: Any?) {
    if !self.handleArrow(0, -1, true) {
      super.moveUpAndModifySelection(sender)
    }
  }

  override func moveDown(_ sender: Any?) {
    if !self.handleArrow(0, 1, false) {
      super.moveDown(sender)
    }
  }

  override func moveDownAndModifySelection(_ sender: Any?) {
    if !self.handleArrow(0, 1, true) {
      super.moveDownAndModifySelection(sender)
    }
  }

  private func handleArrow(_ columns: Int, _ rows: Int, _ extends: Bool) -> Bool {
    return self.field?.actions.arrow(columns, rows, extends) ?? false
  }
}

extension CellTextView: NSTextStorageDelegate {

  /// All text has the same space between its letters, no matter where it comes from
  func textStorage(_ textStorage: NSTextStorage,
                   willProcessEditing editedMask: NSTextStorageEditActions,
                   range editedRange: NSRange,
                   changeInLength delta: Int) {
    if let tracking = self.field?.look.tracking, tracking != 0 {
      textStorage.addAttribute(.kern, value: tracking, range: editedRange)
    }
  }
}
#endif

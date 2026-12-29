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

  func makeNSView(context: Context) -> NSScrollView {
    let view = CellTextView(frame: .zero)
    view.setUp(self)
    let scrollView = NSScrollView()
    scrollView.drawsBackground = false
    scrollView.borderType = .noBorder
    scrollView.hasVerticalScroller = false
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
    let line = NSLayoutManager().defaultLineHeight(for: self.look.font)
    return CGSize(width: proposal.replacingUnspecifiedDimensions().width,
                  height: line.rounded(.up) + 2 * self.look.padding.height)
  }
}

///
/// The text view of a `CellTextField`
///
final class CellTextView: NSTextView {
  private var field: CellTextField? = nil

  /// The undo steps of what is being typed. The document only has one for the whole input.
  private let typingUndoManager = UndoManager()

  private static let f2: UInt16 = 120

  fileprivate func setUp(_ field: CellTextField) {
    self.isRichText = false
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
    return self.field.map { $0.input.isFormulaActive && $0.input.place == $0.place } ?? false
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
                               .paragraphStyle: paragraph]
      self.alignment = field.look.alignment
      self.textContainerInset = field.look.padding
    }
    // The document cannot be edited for a moment while it is saved, which must not take the focus
    // away
    self.isEditable = field.isEditable || self.isActive
    self.isSelectable = true
    self.updateText()
    self.updateFocus()
  }

  private func updateText() {
    // While an input method composes characters, the text is not finished
    guard let text = self.field?.actions.text(), text != self.string,
          !self.hasMarkedText() else {
      return
    }
    let selection = self.selectedRange()
    let length = (text as NSString).length
    // Typographic quotes were replaced where the user is typing. Any other text is a new one.
    let keepsCursor = self.hasFocus && length == (self.string as NSString).length
    self.string = text
    if !keepsCursor {
      self.typingUndoManager.removeAllActions()
    }
    self.setSelectedRange(keepsCursor ? selection : NSRange(location: length, length: 0))
    if self.isActive {
      self.scrollRangeToVisible(self.selectedRange())
    } else {
      self.scroll(.zero)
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
      window.makeFirstResponder(self)
      self.setSelectedRange(NSRange(location: (self.string as NSString).length, length: 0))
      self.scrollRangeToVisible(self.selectedRange())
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
    self.field?.input.isReplacing = false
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
    // The text is only the next one of the cell when an input method has finished it
    self.field?.actions.change(self.string)
  }

  override func keyDown(with event: NSEvent) {
    guard self.isActive else {
      // The input has ended, but the views are not updated yet. The key is not for the old text.
      self.nextResponder?.keyDown(with: event)
      return
    }
    if event.keyCode == CellTextView.f2, let input = self.field?.input {
      input.isReplacing.toggle()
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
    if !self.endInput(-1, 0) {
      super.moveLeft(sender)
    }
  }

  override func moveRight(_ sender: Any?) {
    if !self.endInput(1, 0) {
      super.moveRight(sender)
    }
  }

  override func moveUp(_ sender: Any?) {
    if !self.endInput(0, -1) {
      super.moveUp(sender)
    }
  }

  override func moveDown(_ sender: Any?) {
    if !self.endInput(0, 1) {
      super.moveDown(sender)
    }
  }

  /// Handles an arrow key that moves to another cell. Returns false if it moves the cursor.
  private func endInput(_ columns: Int, _ rows: Int) -> Bool {
    guard let field = self.field, field.input.arrowsEndInput else {
      return false
    }
    field.actions.commit(columns, rows)
    return true
  }
}
#endif

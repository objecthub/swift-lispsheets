//
//  FormulaTextView.swift
//  LispSheets
//

#if os(iOS)
import SwiftUI
import UIKit

///
/// The text field of the formula bar on iOS. In contrast to a `TextField`, it keeps the focus
/// when Return is typed, and at once shows the content of the next cell. No key gets lost, and
/// the keyboard stays, when numbers are typed quickly into the cells of a column.
///
struct FormulaTextView: UIViewRepresentable {

  /// Asks for the content of the selected cell, or for what the user is typing. It is also
  /// called between updates of the view.
  let text: () -> String

  /// Does the field have the focus?
  @Binding var isActive: Bool

  let isEditable: Bool

  /// Can the field be higher than one line?
  let isExpanded: Bool

  /// Do the arrow keys move to other cells rather than within the text?
  let isBrowsing: () -> Bool

  /// Do the arrow keys end the input and move to other cells?
  let arrowsEndInput: () -> Bool

  /// Do the arrow keys choose the cells of a reference?
  let arrowsChooseCells: () -> Bool

  /// Where the cursor is, or has to be after the text was changed
  let cursor: () -> NSRange
  /// Called with true if the cursor has moved because of typing
  let cursorMoved: (NSRange, Bool) -> Void

  /// Was a reference inserted before the cursor, so that an operator needs a space?
  let isAfterReference: () -> Bool
  let references: () -> [FormulaText.Reference]

  /// Handles an arrow key that chooses cells, with true for the Shift key
  let choose: (Int, Int, Bool) -> Void
  let toggleDollars: () -> Void
  let toggleArrows: () -> Void

  let change: (String) -> Void

  /// Ends the input and moves by a number of columns and rows. Returns false if the input is not
  /// valid.
  let commit: (Int, Int) -> Bool
  let move: (Int, Int) -> Void
  let cancel: () -> Void

  /// The number of lines after which the text scrolls
  private static let maxLines: CGFloat = 6

  /// The space above and below the text
  static let padding: CGFloat = 6

  func makeCoordinator() -> Coordinator {
    return Coordinator(self)
  }

  func makeUIView(context: Context) -> KeyTextView {
    let view = KeyTextView()
    view.delegate = context.coordinator
    view.coordinator = context.coordinator
    view.backgroundColor = .clear
    // 17 points is the size of the text style `body` at the default text size
    view.font = UIFontMetrics(forTextStyle: .body)
      .scaledFont(for: .monospacedSystemFont(ofSize: 17, weight: .regular))
    view.adjustsFontForContentSizeCategory = true
    view.textContainerInset = UIEdgeInsets(top: FormulaTextView.padding, left: 6,
                                           bottom: FormulaTextView.padding, right: 6)
    view.autocorrectionType = .no
    view.autocapitalizationType = .none
    view.spellCheckingType = .no
    view.smartQuotesType = .no
    view.smartDashesType = .no
    view.smartInsertDeleteType = .no
    view.accessibilityLabel = String(localized: "Content of the cell")
    view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    return view
  }

  func updateUIView(_ view: KeyTextView, context: Context) {
    context.coordinator.parent = self
    // The document cannot be edited for a moment while it is saved, which must not take the
    // focus away
    view.isEditable = self.isEditable || self.isActive
    // With one line, there is an ellipsis if there is more text
    let maxLines = self.isExpanded ? 0 : 1
    if view.textContainer.maximumNumberOfLines != maxLines {
      view.textContainer.maximumNumberOfLines = maxLines
      view.textContainer.lineBreakMode = self.isExpanded ? .byWordWrapping : .byTruncatingTail
    }
    context.coordinator.updateText(of: view)
    context.coordinator.updateColors(of: view)
    if self.isActive && !view.isFirstResponder {
      view.becomeFirstResponder()
    } else if !self.isActive && view.isFirstResponder {
      view.resignFirstResponder()
    }
  }

  func sizeThatFits(_ proposal: ProposedViewSize,
                    uiView: KeyTextView,
                    context: Context) -> CGSize? {
    guard let width = proposal.width, width.isFinite, width > 0 else {
      return nil
    }
    let lines = self.isExpanded ? FormulaTextView.maxLines : 1
    let maxHeight = (uiView.font?.lineHeight ?? 20) * lines + 2 * FormulaTextView.padding
    let height = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
    return CGSize(width: width, height: min(height, maxHeight))
  }

  final class Coordinator: NSObject, UITextViewDelegate {
    var parent: FormulaTextView
    /// Is the text or the selection changed by the app rather than by the user?
    private var isUpdating = false

    init(_ parent: FormulaTextView) {
      self.parent = parent
    }

    /// Shows the current text. When the arrow keys move to other cells, the text is selected, so
    /// that typing replaces it. Otherwise, the cursor is at the end.
    func updateText(of view: UITextView) {
      let text = self.parent.text()
      guard view.text != text && view.markedTextRange == nil else {
        return
      }
      self.isUpdating = true
      view.text = text
      self.isUpdating = false
      self.updateSelection(of: view)
    }

    /// Updates the colors of references, and the space between letters
    func updateColors(of view: UITextView) {
      guard view.markedTextRange == nil else {
        return
      }
      let storage = view.textStorage
      let tracking = FieldStyle.tracking * (view.font?.pointSize ?? 17)
      let all = NSRange(location: 0, length: storage.length)
      storage.beginEditing()
      storage.addAttributes([.foregroundColor: UIColor.label, .kern: tracking], range: all)
      for reference in self.parent.references() where reference.range.upperBound <= all.length {
        storage.addAttribute(.foregroundColor,
                             value: ReferenceColors.platformColor(reference.color),
                             range: reference.range)
      }
      storage.endEditing()
      view.typingAttributes[.foregroundColor] = UIColor.label
      view.typingAttributes[.kern] = tracking
    }

    private func updateSelection(of view: UITextView) {
      let length = (view.text as NSString).length
      let cursor = self.parent.cursor()
      self.isUpdating = true
      if self.parent.isBrowsing() {
        view.selectedRange = NSRange(location: 0, length: length)
      } else if self.parent.isActive && cursor.upperBound <= length {
        view.selectedRange = cursor
      } else {
        view.selectedRange = NSRange(location: length, length: 0)
      }
      self.isUpdating = false
    }

    func commit(_ view: UITextView, _ columns: Int, _ rows: Int) {
      if self.parent.commit(columns, rows) {
        self.updateText(of: view)
        self.updateSelection(of: view)
      }
    }

    func move(_ view: UITextView, _ columns: Int, _ rows: Int, _ extends: Bool) {
      if self.parent.arrowsChooseCells() {
        self.parent.choose(columns, rows, extends)
        self.updateText(of: view)
        return
      }
      if self.parent.arrowsEndInput() {
        self.commit(view, columns, rows)
        return
      }
      self.parent.move(columns, rows)
      self.updateText(of: view)
      self.updateSelection(of: view)
    }

    func textView(_ view: UITextView,
                  shouldChangeTextIn range: NSRange,
                  replacementText text: String) -> Bool {
      if text == "\n" {
        self.commit(view, 0, 1)
        return false
      }
      if FormulaText.needsSpaces(text) && self.parent.isAfterReference() {
        // Without a space, an operator after a reference would be a part of a name
        view.insertText(" " + text)
        return false
      }
      return true
    }

    func textViewDidChange(_ view: UITextView) {
      self.parent.change(view.text)
      self.parent.cursorMoved(view.selectedRange, true)
      self.updateColors(of: view)
    }

    func textViewDidChangeSelection(_ view: UITextView) {
      // While a key changes the text, the input still has the old one
      if !self.isUpdating && view.isFirstResponder && !self.parent.isBrowsing() &&
          view.text == self.parent.text() {
        self.parent.cursorMoved(view.selectedRange, false)
      }
    }

    func textViewDidBeginEditing(_ view: UITextView) {
      if !self.parent.isActive {
        self.parent.isActive = true
      }
    }

    func textViewDidEndEditing(_ view: UITextView) {
      if self.parent.isActive {
        self.parent.isActive = false
      }
    }
  }

  ///
  /// Handles the keys of a hardware keyboard that do not change the text
  ///
  final class KeyTextView: UITextView {
    weak var coordinator: Coordinator? = nil

    override var keyCommands: [UIKeyCommand]? {
      var keys: [(String, UIKeyModifierFlags)] = [
        (UIKeyCommand.inputEscape, []), ("\t", []), ("\t", .shift), (UIKeyCommand.f2, []),
        (UIKeyCommand.f4, []),
      ]
      let arrows = [UIKeyCommand.inputUpArrow, UIKeyCommand.inputDownArrow,
                    UIKeyCommand.inputLeftArrow, UIKeyCommand.inputRightArrow]
      if let parent = self.coordinator?.parent {
        if parent.arrowsChooseCells() {
          keys += arrows.map { ($0, []) } + arrows.map { ($0, .shift) }
        } else if parent.isBrowsing() || parent.arrowsEndInput() {
          keys += arrows.map { ($0, []) }
        }
      }
      return keys.map { input, modifiers in
        let command = UIKeyCommand(input: input, modifierFlags: modifiers,
                                   action: #selector(self.handleKey(_:)))
        command.wantsPriorityOverSystemBehavior = true
        return command
      }
    }

    @objc private func handleKey(_ command: UIKeyCommand) {
      guard let coordinator = self.coordinator else {
        return
      }
      let extends = command.modifierFlags.contains(.shift)
      switch command.input {
        case UIKeyCommand.inputEscape:
          coordinator.parent.cancel()
        case "\t":
          coordinator.commit(self, command.modifierFlags.contains(.shift) ? -1 : 1, 0)
        case UIKeyCommand.f2:
          coordinator.parent.toggleArrows()
        case UIKeyCommand.f4:
          coordinator.parent.toggleDollars()
          coordinator.updateText(of: self)
        case UIKeyCommand.inputUpArrow:
          coordinator.move(self, 0, -1, extends)
        case UIKeyCommand.inputDownArrow:
          coordinator.move(self, 0, 1, extends)
        case UIKeyCommand.inputLeftArrow:
          coordinator.move(self, -1, 0, extends)
        case UIKeyCommand.inputRightArrow:
          coordinator.move(self, 1, 0, extends)
        default:
          break
      }
    }
  }
}
#endif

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

  /// Do the arrow keys move to other cells rather than within the text?
  let isBrowsing: () -> Bool

  /// Do the arrow keys end the input and move to other cells?
  let arrowsEndInput: () -> Bool

  let change: (String) -> Void

  /// Ends the input and moves by a number of columns and rows. Returns false if the input is not
  /// valid.
  let commit: (Int, Int) -> Bool
  let move: (Int, Int) -> Void
  let cancel: () -> Void

  /// The number of lines after which the text scrolls
  private static let maxLines: CGFloat = 4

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
    view.textContainerInset = UIEdgeInsets(top: 6, left: 4, bottom: 6, right: 4)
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
    context.coordinator.updateText(of: view)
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
    let insets = uiView.textContainerInset.top + uiView.textContainerInset.bottom
    let maxHeight = (uiView.font?.lineHeight ?? 20) * FormulaTextView.maxLines + insets
    let height = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
    return CGSize(width: width, height: min(height, maxHeight))
  }

  final class Coordinator: NSObject, UITextViewDelegate {
    var parent: FormulaTextView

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
      view.text = text
      self.updateSelection(of: view)
    }

    private func updateSelection(of view: UITextView) {
      let length = (view.text as NSString).length
      view.selectedRange = self.parent.isBrowsing() ? NSRange(location: 0, length: length)
                                                    : NSRange(location: length, length: 0)
    }

    func commit(_ view: UITextView, _ columns: Int, _ rows: Int) {
      if self.parent.commit(columns, rows) {
        self.updateText(of: view)
        self.updateSelection(of: view)
      }
    }

    func move(_ view: UITextView, _ columns: Int, _ rows: Int) {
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
      return true
    }

    func textViewDidChange(_ view: UITextView) {
      self.parent.change(view.text)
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
        (UIKeyCommand.inputEscape, []), ("\t", []), ("\t", .shift),
      ]
      if let parent = self.coordinator?.parent, parent.isBrowsing() || parent.arrowsEndInput() {
        keys += [UIKeyCommand.inputUpArrow, UIKeyCommand.inputDownArrow,
                 UIKeyCommand.inputLeftArrow, UIKeyCommand.inputRightArrow].map { ($0, []) }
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
      switch command.input {
        case UIKeyCommand.inputEscape:
          coordinator.parent.cancel()
        case "\t":
          coordinator.commit(self, command.modifierFlags.contains(.shift) ? -1 : 1, 0)
        case UIKeyCommand.inputUpArrow:
          coordinator.move(self, 0, -1)
        case UIKeyCommand.inputDownArrow:
          coordinator.move(self, 0, 1)
        case UIKeyCommand.inputLeftArrow:
          coordinator.move(self, -1, 0)
        case UIKeyCommand.inputRightArrow:
          coordinator.move(self, 1, 0)
        default:
          break
      }
    }
  }
}
#endif

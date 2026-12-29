//
//  CellEditing.swift
//  LispSheets
//

import SwiftUI
#if os(macOS)
import AppKit
#endif

///
/// The selected cells, and what the user is typing. In contrast to `@State` variables, an object
/// has its new values at once, also while SwiftUI updates the views. The text fields need this
/// when keys arrive during an update.
///
@Observable
final class CellInput {

  /// A cell of any sheet
  struct Target: Equatable {
    let sheet: SheetID
    let position: CellPosition
  }

  /// The two text fields for the content of a cell, which show the same text
  enum Place {
    case bar
    /// The field in the grid, on top of the cell. Only macOS has it.
    case cell
  }

  var selections: [SheetID: GridSelection] = [:]

  /// What the user is typing into `target`; nil if the content of the cell was not changed
  private(set) var draft: String? = nil

  /// The cell to which the draft belongs. This is not always the selected one, since a draft that
  /// is not valid stays when another sheet is shown.
  private(set) var target: Target? = nil

  /// Why the draft cannot be the content of the cell
  var error: String? = nil

  /// Was the selected cell reached with Return from the formula bar? Arrow keys then move to
  /// other cells rather than within the text. Only used on iOS.
  var isBrowsing = false

  /// Does one of the text fields have the focus? They are views of AppKit and UIKit, whose focus
  /// SwiftUI does not know.
  var isFormulaActive = false

  /// The text field that has the focus, or that had it last
  var place = Place.bar

  #if os(macOS)
  /// The view of SwiftUI that has the focus while the grid gets the keys. The field in the cell
  /// takes the focus from it.
  @ObservationIgnored weak var gridView: NSView? = nil
  #endif

  /// Did the user start to type without opening the cell first? Arrow keys then end the input,
  /// until the user moves the cursor in the text.
  var isReplacing = false

  /// Do arrow keys end the input and move to another cell? In a formula, they move the cursor.
  var arrowsEndInput: Bool {
    return self.isReplacing && self.draft.map { !$0.hasPrefix("=") && !$0.hasPrefix("@") } ?? false
  }

  /// Changes what is typed. A new draft belongs to `target`.
  func type(_ text: String, into target: Target) {
    if self.draft == nil {
      self.target = target
    }
    self.draft = CellContent.straightened(text)
    self.error = nil
  }

  /// Forgets what was typed.
  func reset() {
    self.draft = nil
    self.target = nil
    self.error = nil
    self.isReplacing = false
  }
}

///
/// The place of the text that is typed into a cell. It covers the cell and grows with the text:
/// first away from the side where the text is aligned, and at the edge of the grid downwards.
///
nonisolated struct CellEditorLayout: Equatable {
  let size: CGSize
  /// How far the start is moved from that of the cell; negative if the text grows to the left
  let offset: CGFloat
  /// The space above the text
  let inset: CGFloat

  /// Room for the cursor, and for small differences to what the text field measures
  static let slack: CGFloat = 6

  /// `room` is the size of the grid to the right of the start of the cell and below it,
  /// `roomBefore` is the width of what is visible to the left of the cell, and
  /// `measure` returns the size of the text in lines of the given width.
  init(cell: CGSize,
       room: CGSize,
       roomBefore: CGFloat = 0,
       wraps: Bool = false,
       horizontal: HorizontalAlignment = .leading,
       alignment: CellStyle.VerticalAlignment? = nil,
       measure: (CGFloat) -> CGSize) {
    let padding = 2 * CellText.padding
    let before = max(0, roomBefore)
    var width = cell.width
    var offset: CGFloat = 0
    if !wraps {
      let line = measure(.greatestFiniteMagnitude).width.rounded(.up) + padding +
        CellEditorLayout.slack
      switch horizontal {
        case .trailing:
          width = max(cell.width, min(line, cell.width + before))
          offset = cell.width - width
        case .center:
          width = max(cell.width, min(line, room.width + before))
          if width > cell.width {
            // It grows to both sides, but not over the edges of the grid
            offset = max(-before, min((cell.width - width) / 2, room.width - width))
          }
        default:
          width = max(cell.width, min(line, room.width))
      }
    }
    let text = measure(max(1, width - padding)).height.rounded(.up)
    let height = max(cell.height, min(text, room.height))
    self.size = CGSize(width: width, height: height)
    self.offset = offset
    let space = max(0, height - text)
    switch alignment {
      case .top:
        self.inset = 0
      case .bottom:
        self.inset = space
      case .middle, nil:
        self.inset = (space / 2).rounded(.down)
    }
  }
}

///
/// What the grid needs for showing the text that the user types into a cell
///
struct CellEditor {
  let position: CellPosition
  let text: String

  #if os(macOS)
  /// The text field for the cell; nil if the user types into the formula bar, so that the cell only
  /// shows the text
  let field: ((CellTextField.Look) -> CellTextField)?
  #endif
}

///
/// Shows in a cell what the user types into the formula bar
///
struct CellMirror: View {
  let text: String
  let style: CellStyle
  let inset: CGFloat
  let alignment: HorizontalAlignment

  var body: some View {
    Text(verbatim: self.text)
      .font(Font(CellText.font(for: self.style)))
      .foregroundStyle(self.style.color.map { AnyShapeStyle(Color($0)) } ??
                         AnyShapeStyle(.primary))
      .multilineTextAlignment(self.alignment == .center ? .center :
                                self.alignment == .trailing ? .trailing : .leading)
      .padding(.horizontal, CellText.padding)
      .padding(.top, self.inset)
      .frame(maxWidth: .infinity, maxHeight: .infinity,
             alignment: Alignment(horizontal: self.alignment, vertical: .top))
      // The formula bar has the same text
      .accessibilityHidden(true)
      .allowsHitTesting(false)
  }
}

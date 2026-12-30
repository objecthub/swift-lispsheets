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

  /// A reference that was inserted by choosing cells, until the user goes on typing. Choosing
  /// others replaces it.
  struct Inserted: Equatable {
    /// Where it is in the draft, in UTF-16 code units
    var range: NSRange
    let sheet: SheetID
    let selection: GridSelection
  }

  var selections: [SheetID: GridSelection] = [:]

  /// What the user is typing into `target`; nil if the content of the cell was not changed
  private(set) var draft: String? = nil

  /// Is the user typing a formula or a LispKit expression? Everything that would have to finish it
  /// first is disabled until then, also if it is complete right now. Other inputs are always
  /// complete.
  var isTypingFormula: Bool {
    return self.draft.map { CellContent.isExpression($0) } ?? false
  }

  /// The cell to which the draft belongs. This is not always the selected one, since a draft that
  /// is not valid stays when another sheet is shown.
  private(set) var target: Target? = nil

  /// The cursor or the selected text in the text fields, in UTF-16 code units
  private(set) var cursor = NSRange(location: 0, length: 0)

  private(set) var inserted: Inserted? = nil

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

  /// Do arrow keys choose cells where a reference fits into a formula? This is so while the user is
  /// typing. After moving the cursor, they move it further.
  private(set) var choosesCells = false

  /// Switches between moving the cursor with the arrow keys and what they do otherwise.
  func toggleArrows() {
    if self.draft?.hasPrefix("=") ?? true || self.draft?.hasPrefix("@") ?? false {
      self.choosesCells.toggle()
    } else {
      self.isReplacing.toggle()
    }
  }

  /// The user has clicked into the text, and arrow keys then move the cursor.
  func beginMovingCursor() {
    self.isReplacing = false
    self.choosesCells = false
  }

  /// Do arrow keys end the input and move to another cell? In a formula, they choose cells or move
  /// the cursor.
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
    self.inserted = nil
    self.cursor = NSRange(location: text.utf16.count, length: 0)
    self.choosesCells = true
  }

  /// Makes the opened content of a cell a draft, so that it stays when another sheet is shown.
  func keep(_ text: String, of target: Target) {
    if self.draft == nil {
      let (cursor, choosesCells) = (self.cursor, self.choosesCells)
      self.type(text, into: target)
      self.cursor = cursor
      self.choosesCells = choosesCells
    }
  }

  /// Notes where the cursor is, either after typing or because the user has moved it.
  func moveCursor(to range: NSRange, afterTyping: Bool = false) {
    if range != self.cursor {
      self.cursor = range
      self.inserted = nil
      self.choosesCells = afterTyping
    }
  }

  /// Can a reference be inserted into `formula`, which is what the text fields show?
  func acceptsReference(_ formula: FormulaText) -> Bool {
    return self.inserted != nil ||
      self.cursor.length == 0 && formula.insertion(at: self.cursor.location) != nil
  }

  /// Inserts the reference `name` to the cells of `selection`, or replaces the one that was
  /// inserted last. Returns false if there is no place for it.
  func insert(_ name: String,
              to selection: GridSelection,
              of sheet: SheetID,
              into formula: FormulaText,
              for target: Target) -> Bool {
    let range: NSRange
    var prefix = ""
    if let inserted = self.inserted {
      range = inserted.range
    } else if self.cursor.length == 0,
              let insertion = formula.insertion(at: self.cursor.location) {
      range = insertion.range
      prefix = insertion.prefix
    } else {
      return false
    }
    let text = (formula.text as NSString).replacingCharacters(in: range, with: prefix + name)
    let new = NSRange(location: range.location + prefix.utf16.count, length: name.utf16.count)
    self.type(text, into: target)
    self.cursor = NSRange(location: new.upperBound, length: 0)
    self.inserted = Inserted(range: new, sheet: sheet, selection: selection)
    return true
  }

  /// Adds dollar signs to the reference at the cursor, or removes them.
  func toggleDollars(in formula: FormulaText, for target: Target) {
    guard let (range, name) = formula.togglingDollars(at: self.cursor.upperBound) else {
      return
    }
    var inserted = self.inserted
    inserted?.range.length += name.utf16.count - range.length
    self.type((formula.text as NSString).replacingCharacters(in: range, with: name), into: target)
    self.cursor = NSRange(location: range.location + name.utf16.count, length: 0)
    self.inserted = inserted
  }

  /// Forgets what was typed.
  func reset() {
    self.draft = nil
    self.target = nil
    self.error = nil
    self.inserted = nil
    self.isReplacing = false
    self.choosesCells = false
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
    // With the margin, the text does not move when the row gets the height of its content
    let height = max(cell.height, min(text + CellText.rowMargin, room.height))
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
  /// The references in the text, which have colors
  let references: [FormulaText.Reference]

  #if os(macOS)
  /// The text field for the cell; nil if the user types into the formula bar, so that the cell only
  /// shows the text
  let field: ((CellTextField.Look) -> CellTextField)?
  /// Continues the input after a click on the text, e.g. when the user comes back from the console;
  /// nil if a text field has the focus
  let resume: (() -> Void)?
  #endif

  /// Returns the look of the text in a cell with the style `style`. The format of a cell is about
  /// its value, so a formula has none.
  static func style(for text: String, in style: CellStyle) -> CellStyle {
    return CellContent.isFormula(text) ? CellStyle() : style
  }
}

///
/// What the grid shows of a formula that the user is typing, which can belong to another sheet
///
struct FormulaSelection: Equatable {

  struct Area: Hashable {
    let area: StyleArea
    let color: Int
  }

  /// The cells of this sheet to which the formula refers
  let areas: [Area]

  /// Does choosing cells insert a reference?
  let isInserting: Bool

  /// The cells of this sheet that the user has chosen last
  let inserted: GridSelection?
}

///
/// The colors of references in formulas and of the frames around their cells
///
enum ReferenceColors {
  #if os(macOS)
  typealias PlatformColor = NSColor
  #else
  typealias PlatformColor = UIColor
  #endif

  private static let colors: [PlatformColor] =
    [.systemOrange, .systemPurple, .systemGreen, .systemPink, .systemTeal, .systemBrown]

  static func platformColor(_ index: Int) -> PlatformColor {
    return self.colors[index % self.colors.count]
  }

  static func color(_ index: Int) -> Color {
    return Color(self.platformColor(index))
  }

  /// Returns the text with the colors of its references.
  static func text(_ text: String, _ references: [FormulaText.Reference]) -> AttributedString {
    var result = AttributedString(text)
    for reference in references {
      if let range = Range(reference.range, in: result) {
        result[range].foregroundColor = self.color(reference.color)
      }
    }
    return result
  }
}

///
/// Shows in a cell what the user types into the formula bar
///
struct CellMirror: View {
  let text: String
  let references: [FormulaText.Reference]
  let style: CellStyle
  let inset: CGFloat
  let alignment: HorizontalAlignment

  var body: some View {
    Text(ReferenceColors.text(self.text, self.references))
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

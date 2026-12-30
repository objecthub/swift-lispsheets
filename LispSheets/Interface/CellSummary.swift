//
//  CellSummary.swift
//  LispSheets
//

import SwiftUI

///
/// What the selected cells contain: the number of cells that are not empty, and the sum of their
/// numbers. Dates and errors only count.
///
nonisolated struct CellSummary: Equatable {
  private(set) var count = 0
  private(set) var numberCount = 0
  private(set) var sum = 0.0

  /// Nil if there are no numbers
  var average: Double? {
    return self.numberCount == 0 ? nil : self.sum / Double(self.numberCount)
  }

  mutating func add(_ state: CellState) {
    if !state.text.isEmpty || state.value != nil || state.image != nil || state.error != nil ||
        state.isPending {
      self.count += 1
    }
    guard state.error == nil else {
      return
    }
    switch state.value {
      case .integer(let number):
        self.numberCount += 1
        self.sum += Double(number)
      case .number(let number):
        self.numberCount += 1
        self.sum += number
      case .date, .otherNumber, .none:
        break
    }
  }
}

#if os(macOS)
///
/// A bubble above the cells with the name, the sum, the average and the number of the selected
/// cells, if there are several
///
struct SelectionSummary: View {
  let model: WorkbookModel
  let sheet: SheetID
  let selection: GridSelection

  var body: some View {
    if !self.selection.isSingleCell {
      let summary = self.model.summary(of: self.selection, sheet: self.sheet)
      let sum = summary.average == nil ? nil : summary.sum
      // The metrics are below each other if the grid is narrow
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 16) {
          self.title
          Divider()
          self.metric("Sum", self.text(sum))
          self.metric("Average", self.text(summary.average))
          self.metric("Count", summary.count.formatted())
        }
        VStack(alignment: .leading, spacing: 6) {
          self.title
          self.metric("Sum", self.text(sum))
          self.metric("Average", self.text(summary.average))
          self.metric("Count", summary.count.formatted())
        }
      }
      .lineLimit(1)
      .fixedSize(horizontal: false, vertical: true)
      .padding(.horizontal, 16)
      .padding(.vertical, 8)
      .glassEffect(.regular, in: .rect(cornerRadius: 16))
      // Next to the scroll bars
      .padding(18)
      .accessibilityElement(children: .combine)
      // The user can still select the cells below it
      .allowsHitTesting(false)
    }
  }

  private var title: some View {
    let name = self.selection.name
    return Text(verbatim: name.isEmpty ? String(localized: "All Cells") : name)
      .font(.callout.weight(.semibold))
  }

  private func metric(_ title: LocalizedStringKey, _ value: String) -> some View {
    VStack(alignment: .leading, spacing: 1) {
      Text(title)
        .font(.caption)
        .foregroundStyle(.secondary)
      Text(verbatim: value)
        .font(.callout.monospacedDigit())
    }
    .frame(minWidth: 48, alignment: .leading)
    // The stack would make long numbers shorter, even if there is enough space
    .fixedSize()
  }

  /// Shows a number in the format of the first selected cell. The length is limited.
  private func text(_ number: Double?) -> String {
    guard let number else {
      return "–"
    }
    let settings = self.model.workbook.settings
    let format = self.model.workbook[sheet: self.sheet]?
      .effectiveStyle(at: self.selection.first, workbookStyle: settings.style).format
    // Formats that are not for numbers
    let isOther = format?.kind == .date || format?.kind == .checkbox
    return ValueFormatter.shared.shortText(number, isOther ? nil : format, locale: settings.locale)
  }
}

///
/// The names of the selected cells in the formula bar. The user can type others to jump there.
///
struct PositionField: View {
  let name: String
  @FocusState.Binding var focus: WorkbookView.Field?
  /// Returns false if there are no such cells
  let jump: (String) -> Bool
  let cancel: () -> Void

  /// What the user is typing
  @State private var draft: String? = nil
  @State private var isInvalid = false

  /// The letters are as close as in the field for the content. The font has a smaller width for
  /// this, since a `TextField` ignores `tracking`.
  static let font: NSFont = {
    let look = CellTextField.Look.bar
    let width = look.font.maximumAdvancement.width + look.tracking
    let descriptor = look.font.fontDescriptor.addingAttributes([.fixedAdvance: width])
    return NSFont(descriptor: descriptor, size: look.font.pointSize) ?? look.font
  }()

  var body: some View {
    TextField("Selected Cells", text: Binding { self.draft ?? self.name } set: { text in
      if self.focus == .position && text != self.draft ?? self.name {
        self.draft = text
        self.isInvalid = false
      }
    })
    .labelsHidden()
    .textFieldStyle(.plain)
    // As in the field for the content, so that both have the same base line
    .font(Font(PositionField.font as CTFont))
    .foregroundStyle(self.isInvalid ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
    .autocorrectionDisabled()
    .focused(self.$focus, equals: .position)
    .padding(.horizontal, 10)
    .frame(width: 110, height: FieldStyle.height)
    .modifier(FieldStyle(isFocused: self.focus == .position))
    .help("Type a cell such as B3, or a range such as B2:C9, B:D or 3:5, to jump there")
    .onSubmit {
      if self.jump(self.draft ?? self.name) {
        self.draft = nil
      } else {
        self.isInvalid = true
        NSSound.beep()
      }
    }
    .onKeyPress(.escape) {
      self.draft = nil
      self.isInvalid = false
      self.cancel()
      return .handled
    }
    .onChange(of: self.focus) {
      if self.focus != .position {
        self.draft = nil
        self.isInvalid = false
      }
    }
  }
}
#endif

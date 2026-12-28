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
/// The sum, the average and the number of the selected cells, if there are several
///
struct SelectionSummary: View {
  let model: WorkbookModel
  let sheet: SheetID
  let selection: GridSelection
  /// Is there only space for one number?
  let isShort: Bool

  var body: some View {
    let summary = self.selection.isSingleCell ? CellSummary() :
      self.model.summary(of: self.selection, sheet: self.sheet)
    if summary.count > 0 {
      HStack(spacing: 16) {
        if let average = summary.average {
          Text("Sum \(self.text(summary.sum))")
          if !self.isShort {
            Text("Average \(self.text(average))")
          }
        }
        if !self.isShort || summary.average == nil {
          Text("Count \(summary.count.formatted())")
        }
      }
      .font(.callout.monospacedDigit())
      .foregroundStyle(.secondary)
      .lineLimit(1)
      .textSelection(.enabled)
    }
  }

  /// Shows a number in the format of the first selected cell.
  private func text(_ number: Double) -> String {
    let settings = self.model.workbook.settings
    let format = self.model.workbook[sheet: self.sheet]?
      .effectiveStyle(at: self.selection.first, workbookStyle: settings.style).format
    let value = PlainValue.number(number)
    return format.flatMap {
      ValueFormatter.shared.text(value, $0, locale: settings.locale)
    } ?? ValueFormatter.shared.text(value, ValueFormat(.number), locale: settings.locale) ??
      number.formatted()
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

  var body: some View {
    TextField("Selected Cells", text: Binding { self.draft ?? self.name } set: { text in
      if self.focus == .position && text != self.draft ?? self.name {
        self.draft = text
        self.isInvalid = false
      }
    })
    .labelsHidden()
    .textFieldStyle(.roundedBorder)
    .font(.callout.monospaced())
    .foregroundStyle(self.isInvalid ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
    .autocorrectionDisabled()
    .frame(width: 96)
    .focused(self.$focus, equals: .position)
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

//
//  SheetSizeView.swift
//  LispSheets
//

import SwiftUI

///
/// Asks how many columns or rows to add at the end of a sheet
///
struct SheetSizeView: View {

  /// What the user wants to add
  struct Addition: Identifiable {
    let sheet: SheetID
    let isColumns: Bool

    var id: String {
      return "\(self.sheet) \(self.isColumns)"
    }
  }

  let isColumns: Bool

  /// The number of columns or rows that the sheet has now
  let count: Int
  let add: (Int) -> Void

  @State private var text: String
  @FocusState private var isFocused: Bool
  @Environment(\.dismiss) private var dismiss

  init(isColumns: Bool, count: Int, add: @escaping (Int) -> Void) {
    self.isColumns = isColumns
    self.count = count
    self.add = add
    self._text = State(initialValue: isColumns ? "5" : "100")
  }

  private var limit: Int {
    return self.isColumns ? SheetLayout.maxColumnCount : SheetLayout.maxRowCount
  }

  /// The number that the user has typed if so many can be added
  private var number: Int? {
    guard let number = Int(self.text.trimmingCharacters(in: .whitespaces)),
          number >= 1, number <= self.limit - self.count else {
      return nil
    }
    return number
  }

  private var note: LocalizedStringKey {
    if let number = self.number {
      return self.isColumns ?
        "The last column will be \(CellPosition.columnName(self.count + number - 1))." :
        "The sheet will have \(self.count + number) rows."
    } else if self.count >= self.limit {
      return self.isColumns ? "The sheet has as many columns as possible." :
        "The sheet has as many rows as possible."
    }
    return "Enter a number from 1 to \(self.limit - self.count)."
  }

  private func submit() {
    if let number = self.number {
      self.add(number)
      self.dismiss()
    }
  }

  var body: some View {
    NavigationStack {
      Form {
        Section {
          TextField(self.isColumns ? "Number of Columns" : "Number of Rows", text: self.$text)
            .focused(self.$isFocused)
            .onSubmit {
              self.submit()
            }
            #if os(iOS)
            .keyboardType(.numberPad)
            #endif
        } footer: {
          Text(self.note)
            .foregroundStyle(self.number == nil ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
        }
      }
      .formStyle(.grouped)
      .navigationTitle(self.isColumns ? "Add Columns" : "Add Rows")
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel") {
            self.dismiss()
          }
        }
        ToolbarItem(placement: .confirmationAction) {
          Button("Add") {
            self.submit()
          }
          .disabled(self.number == nil)
        }
      }
      .onAppear {
        self.isFocused = true
      }
    }
    #if os(macOS)
    .frame(width: 340, height: 170)
    #else
    .presentationDetents([.medium])
    #endif
  }
}

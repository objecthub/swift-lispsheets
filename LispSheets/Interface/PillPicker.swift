//
//  PillPicker.swift
//  LispSheets
//

import SwiftUI

///
/// Symbols beside each other in the capsule of a toolbar. The highlight of the selected one slides
/// to another when the user clicks it.
///
struct PillPicker<Value: Hashable>: View {

  struct Option: Identifiable {
    let value: Value
    let title: LocalizedStringKey
    let systemImage: String

    var id: Value {
      return self.value
    }
  }

  let options: [Option]
  /// Nil if none is selected
  let selected: Value?
  /// Called for each click, also on the selected option
  let select: (Value) -> Void

  @Namespace private var namespace

  var body: some View {
    HStack(spacing: 0) {
      ForEach(self.options) { option in
        let isSelected = option.value == self.selected
        Button {
          self.select(option.value)
        } label: {
          Label(option.title, systemImage: option.systemImage)
            .labelStyle(.iconOnly)
            // As large as the symbols of the other buttons in a toolbar
            .imageScale(.large)
            .padding(.horizontal, 10)
            .frame(minHeight: 28)
            .background {
              if isSelected {
                Capsule()
                  .fill(.gray.opacity(0.25))
                  .matchedGeometryEffect(id: "selection", in: self.namespace)
              }
            }
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .help(option.title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
      }
    }
    // The highlight is as far away from the ends of the capsule as from its top
    .padding(.horizontal, 4)
    .animation(.snappy(duration: 0.25), value: self.selected)
  }
}

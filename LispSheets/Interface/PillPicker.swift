//
//  PillPicker.swift
//  LispSheets
//

import SwiftUI

///
/// Options beside each other in a capsule. The highlight of the selected one slides to another when
/// the user clicks it.
///
struct PillPicker<Value: Hashable>: View {

  struct Option: Identifiable {
    let value: Value
    let title: LocalizedStringKey
    /// If there is a symbol, the title is only visible as a help text.
    var systemImage: String? = nil

    var id: Value {
      return self.value
    }
  }

  let options: [Option]
  /// Nil if none is selected
  let selected: Value?
  /// Does the picker use the whole width, on a background of its own? In a toolbar, the background
  /// is that of the toolbar.
  var isWide = true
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
          self.label(of: option)
            .foregroundStyle(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
            .padding(.horizontal, 10)
            .frame(maxWidth: self.isWide ? .infinity : nil, minHeight: 24)
            .background {
              if isSelected {
                Capsule()
                  .fill(.tint.opacity(0.2))
                  .matchedGeometryEffect(id: "selection", in: self.namespace)
              }
            }
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
      }
    }
    .padding(self.isWide ? 2 : 0)
    .background {
      if self.isWide {
        Capsule()
          .fill(.quaternary)
      }
    }
    .animation(.snappy(duration: 0.25), value: self.selected)
  }

  @ViewBuilder
  private func label(of option: Option) -> some View {
    if let systemImage = option.systemImage {
      Label(option.title, systemImage: systemImage)
        .labelStyle(.iconOnly)
        .help(option.title)
    } else {
      Text(option.title)
        .lineLimit(1)
    }
  }
}

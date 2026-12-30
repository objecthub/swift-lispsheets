//
//  FieldStyle.swift
//  LispSheets
//

import SwiftUI

///
/// The look of the text fields in the find bar and in the formula bar: a pill, also with the focus
///
struct FieldStyle: ViewModifier {

  /// The height of a field with one line on macOS. On iOS, it depends on the size of the text.
  static let height: CGFloat = 26

  let isFocused: Bool
  /// By default, the ends are round
  var cornerRadius: CGFloat = 1000
  /// Is the field on top of cells?
  var isCovering = false

  func body(content: Content) -> some View {
    let shape = RoundedRectangle(cornerRadius: self.cornerRadius, style: .circular)
    content
      .background {
        // This is not transparent, so that the text is easy to read on top of cells
        shape
          .fill(.background)
          .shadow(color: .black.opacity(self.isCovering ? 0.3 : 0), radius: 6, y: 3)
      }
      .overlay {
        shape
          .inset(by: 0.5)
          .stroke(.separator)
          .allowsHitTesting(false)
      }
      .overlay {
        if self.isFocused {
          shape
            .stroke(.tint.opacity(0.5), lineWidth: 3)
            .allowsHitTesting(false)
        }
      }
  }
}

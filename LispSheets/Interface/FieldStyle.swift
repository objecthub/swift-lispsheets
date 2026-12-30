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

  /// The additional space between the letters of the content in the formula bar, relative to the size
  /// of the font. The letters of the monospaced font are far apart. With less than -0.04, some of
  /// them touch.
  static let tracking: CGFloat = -0.03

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

///
/// A round glass button beside a text field, which is as high as the field with one line
///
struct FieldButton: View {
  let title: LocalizedStringKey
  let systemImage: String
  let isProminent: Bool
  let action: () -> Void

  #if os(macOS)
  private let size = FieldStyle.height
  #else
  /// The height of a line of text, which depends on the text size of the user
  @ScaledMetric(relativeTo: .body) private var lineHeight: CGFloat = 20

  private var size: CGFloat {
    return self.lineHeight + 2 * FormulaTextView.padding
  }
  #endif

  init(_ title: LocalizedStringKey,
       systemImage: String,
       isProminent: Bool = false,
       action: @escaping () -> Void) {
    self.title = title
    self.systemImage = systemImage
    self.isProminent = isProminent
    self.action = action
  }

  var body: some View {
    Button(action: self.action) {
      Image(systemName: self.systemImage)
        .imageScale(.small)
        .fontWeight(.semibold)
        .foregroundStyle(self.isProminent ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
        .frame(width: self.size, height: self.size)
        .background {
          if self.isProminent {
            Circle()
              .fill(.tint)
          }
        }
        .contentShape(.circle)
    }
    .buttonStyle(.plain)
    .glassEffect(.regular.interactive(), in: .circle)
    .accessibilityLabel(self.title)
  }
}

///
/// A place with the height of one line for a text field that can be higher. The field then covers
/// what is below it, so that nothing moves.
///
struct ExpandingField<Field: View>: View {
  let isFocused: Bool
  @ViewBuilder let field: Field

  @State private var lineHeight = FieldStyle.height
  @State private var fieldHeight = FieldStyle.height

  var body: some View {
    self.line
      .frame(maxWidth: .infinity)
      .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
        self.lineHeight = $0
      }
      .overlay(alignment: .top) {
        self.field
          .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
            self.fieldHeight = $0
          }
          .modifier(FieldStyle(isFocused: self.isFocused, cornerRadius: self.lineHeight / 2,
                               isCovering: self.fieldHeight > self.lineHeight + 1))
      }
  }

  private var line: some View {
    #if os(macOS)
    Color.clear
      .frame(height: FieldStyle.height)
    #else
    Text(verbatim: "0")
      .font(.body.monospaced())
      .padding(.vertical, FormulaTextView.padding)
      .hidden()
    #endif
  }
}

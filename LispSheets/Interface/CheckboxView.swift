//
//  CheckboxView.swift
//  LispSheets
//

import SwiftUI

///
/// How a cell draws a checkbox. The grid handles the clicks, since frozen cells do not get any
/// themselves.
///
struct CheckboxFace: View {

  /// The space around the box, so that it does not cover the borders
  static let padding = CGSize(width: CellText.padding, height: 2)

  /// How far around the box a click still changes it
  #if os(macOS)
  private static let touchMargin: CGFloat = 2
  #else
  private static let touchMargin: CGFloat = 12
  #endif

  let isOn: Bool
  let size: CGFloat
  let isEnabled: Bool

  /// The width and height of the box, which follow the size of the font
  static func size(for style: CellStyle) -> CGFloat {
    return max(8, (style.size.map { CGFloat($0) } ?? CellText.defaultFontSize) + 1)
  }

  /// Returns where a click changes the checkbox of a cell with the given frame.
  static func touchArea(in frame: CGRect, style: CellStyle) -> CGRect {
    let size = CheckboxFace.size(for: style)
    let x: CGFloat
    switch style.align {
      case .left:
        x = frame.minX + CheckboxFace.padding.width
      case .right:
        x = frame.maxX - CheckboxFace.padding.width - size
      case .center, nil:
        x = frame.midX - size / 2
    }
    let y: CGFloat
    switch style.valign {
      case .top:
        y = frame.minY + CheckboxFace.padding.height
      case .bottom:
        y = frame.maxY - CheckboxFace.padding.height - size
      case .middle, nil:
        y = frame.midY - size / 2
    }
    return CGRect(x: x, y: y, width: size, height: size)
      .insetBy(dx: -CheckboxFace.touchMargin, dy: -CheckboxFace.touchMargin)
      .intersection(frame)
  }

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: self.size / 4)
    ZStack {
      if self.isOn {
        // The color of the text
        shape.fill(.foreground)
        Checkmark()
          .stroke(.background, style: StrokeStyle(lineWidth: max(1.5, self.size / 8),
                                                  lineCap: .round, lineJoin: .round))
      } else {
        shape.fill(.background)
        shape.strokeBorder(.foreground.opacity(0.6), lineWidth: max(1, self.size / 14))
      }
    }
    .frame(width: self.size, height: self.size)
    .padding(.horizontal, CheckboxFace.padding.width)
    .padding(.vertical, CheckboxFace.padding.height)
    .opacity(self.isEnabled ? 1 : 0.4)
  }
}

private struct Checkmark: Shape {
  func path(in rect: CGRect) -> Path {
    return Path { path in
      path.move(to: CGPoint(x: rect.minX + 0.25 * rect.width, y: rect.minY + 0.53 * rect.height))
      path.addLine(to: CGPoint(x: rect.minX + 0.43 * rect.width, y: rect.minY + 0.71 * rect.height))
      path.addLine(to: CGPoint(x: rect.minX + 0.75 * rect.width, y: rect.minY + 0.31 * rect.height))
    }
  }
}

///
/// A small triangle in the corner of a cell whose text looks like a number, boolean or date
///
struct TextMarker: View {
  private static let size: CGFloat = 6

  var body: some View {
    Path { path in
      path.move(to: .zero)
      path.addLine(to: CGPoint(x: TextMarker.size, y: 0))
      path.addLine(to: CGPoint(x: 0, y: TextMarker.size))
      path.closeSubpath()
    }
    .fill(.orange)
    .frame(width: TextMarker.size, height: TextMarker.size)
    .accessibilityHidden(true)
  }
}

//
//  ButtonView.swift
//  LispSheets
//

import SwiftUI

///
/// How a cell draws a button. The grid handles the clicks, since frozen cells do not get any
/// themselves.
///
struct ButtonFace: View {

  /// The space around the button, so that it does not cover the borders
  static let margin: CGFloat = 2

  /// The space at the left and right of the title inside of the button
  static let padding: CGFloat = 6

  let title: Text
  let alignment: Alignment
  /// Without a color, the button is gray.
  let color: Color?
  let isEnabled: Bool
  let isPressed: Bool

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: 5)
    self.title
      .padding(.horizontal, ButtonFace.padding)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: self.alignment)
      .background {
        if let color = self.color {
          shape.fill(color)
        } else {
          // The gray is translucent, and the background of the cell should not change it
          shape.fill(.background)
          shape.fill(.fill)
        }
      }
      .overlay {
        if self.isPressed {
          shape.fill(.primary.opacity(0.2))
        }
      }
      .clipShape(shape)
      .overlay {
        // The color of the title
        shape.strokeBorder(.foreground)
      }
      .padding(ButtonFace.margin)
      .opacity(self.isEnabled ? 1 : 0.4)
      // Most programs end at once, and the buttons should not flicker then
      .animation(self.isEnabled ? nil : .easeIn(duration: 0.1).delay(0.3), value: self.isEnabled)
  }
}

///
/// Asks for the title and the command of a new button
///
struct NewButtonView: View {

  /// The names of the commands from which the user can choose
  let commands: [String]
  let insert: (_ title: String, _ command: String) -> Void

  @State private var title = ""
  @State private var command: String
  @Environment(\.dismiss) private var dismiss

  init(commands: [String], insert: @escaping (_ title: String, _ command: String) -> Void) {
    self.commands = commands
    self.insert = insert
    self._command = State(initialValue: commands.first ?? "")
  }

  var body: some View {
    NavigationStack {
      Form {
        if self.commands.isEmpty {
          Text("""
            The programs of this workbook have not defined any commands for this sheet yet. An \
            initializer can do this with add-command!.
            """)
            .foregroundStyle(.secondary)
        } else {
          Picker("Command", selection: self.$command) {
            ForEach(self.commands, id: \.self) { name in
              Text(verbatim: name)
            }
          }
          TextField("Title", text: self.$title, prompt: Text(verbatim: self.command))
        }
      }
      .formStyle(.grouped)
      .navigationTitle("New Button")
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel") {
            self.dismiss()
          }
        }
        ToolbarItem(placement: .confirmationAction) {
          Button("Insert") {
            let isBlank = self.title.allSatisfy(\.isWhitespace)
            self.insert(isBlank ? "" : self.title, self.command)
            self.dismiss()
          }
          .disabled(self.commands.isEmpty)
        }
      }
    }
    #if os(macOS)
    .frame(width: 380, height: 200)
    #else
    .presentationDetents([.medium])
    #endif
  }
}

#if os(iOS)
///
/// Reports where the user holds a finger. In contrast to `LongPressGesture`, it knows the location
/// and lets the grid scroll.
///
struct HoldGesture: UIGestureRecognizerRepresentable {

  final class Coordinator: NSObject, UIGestureRecognizerDelegate {
    func gestureRecognizer(
      _ recognizer: UIGestureRecognizer,
      shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
    ) -> Bool {
      return true
    }
  }

  /// Called when the finger has been held long enough
  let began: (CGPoint) -> Void
  /// Called when the finger is lifted afterwards
  let ended: () -> Void

  func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
    return Coordinator()
  }

  func makeUIGestureRecognizer(context: Context) -> UILongPressGestureRecognizer {
    let recognizer = UILongPressGestureRecognizer()
    recognizer.delegate = context.coordinator
    return recognizer
  }

  func handleUIGestureRecognizerAction(_ recognizer: UILongPressGestureRecognizer,
                                       context: Context) {
    switch recognizer.state {
      case .began:
        self.began(context.converter.localLocation)
      case .ended, .cancelled, .failed:
        self.ended()
      default:
        break
    }
  }
}
#endif

//
//  StatusBar.swift
//  LispSheets
//

import SwiftUI

///
/// Something that the user should know about a table or a file
///
struct StatusNote: Identifiable {

  enum Kind {
    case error
    case warning
    case info
    case progress
    /// Nothing that needs attention; without a symbol
    case plain
  }

  let kind: Kind
  let text: String
  /// The title of a button, and what it does
  var action: (title: LocalizedStringKey, perform: () -> Void)? = nil

  var id: String {
    return self.text
  }

  var symbol: String {
    switch self.kind {
      case .error:
        return "exclamationmark.circle"
      case .warning:
        return "exclamationmark.triangle.fill"
      case .info, .progress, .plain:
        return "info.circle"
    }
  }

  var style: AnyShapeStyle {
    switch self.kind {
      case .error:
        return AnyShapeStyle(.red)
      case .warning:
        return AnyShapeStyle(.orange)
      case .info, .progress, .plain:
        return AnyShapeStyle(.secondary)
    }
  }
}

///
/// The bar below a table or the text of a file. The first line says what it is. The second one has
/// the most important message, and something else at its end.
///
struct StatusBar<FirstLine: View, Trailing: View>: View {
  let notes: [StatusNote]
  @ViewBuilder let firstLine: FirstLine
  @ViewBuilder let trailing: Trailing

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      self.firstLine
        .frame(minHeight: 22)
      HStack(spacing: 12) {
        StatusMessage(notes: self.notes)
        Spacer(minLength: 0)
        self.trailing
      }
      .frame(minHeight: 20)
    }
    .font(.callout)
    .lineLimit(1)
  }
}

///
/// The first of some messages, and the number of the others. A click shows all of them.
///
private struct StatusMessage: View {
  let notes: [StatusNote]

  @State private var showsNotes = false

  var body: some View {
    if let note = self.notes.first {
      HStack(spacing: 8) {
        Button {
          self.showsNotes = true
        } label: {
          HStack(spacing: 5) {
            self.label(note)
            if self.notes.count > 1 {
              Text(verbatim: "+\(self.notes.count - 1)")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 5)
                .background(.quaternary, in: .capsule)
                .fixedSize()
                .accessibilityLabel("\(self.notes.count - 1) more messages")
            }
          }
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(note.text)
        .popover(isPresented: self.$showsNotes, arrowEdge: .top) {
          self.allNotes
        }
        self.button(note)
      }
    }
  }

  private func label(_ note: StatusNote) -> some View {
    Group {
      if note.kind == .plain {
        Text(verbatim: note.text)
      } else {
        Label {
          Text(verbatim: note.text)
        } icon: {
          if note.kind == .progress {
            ProgressView()
              .controlSize(.mini)
          } else {
            Image(systemName: note.symbol)
          }
        }
      }
    }
    .foregroundStyle(note.style)
  }

  @ViewBuilder
  private func button(_ note: StatusNote) -> some View {
    if let action = note.action {
      Button(action.title) {
        self.showsNotes = false
        action.perform()
      }
      .controlSize(.small)
      .fixedSize()
    }
  }

  /// All messages without leaving anything out
  private var allNotes: some View {
    VStack(alignment: .leading, spacing: 10) {
      ForEach(self.notes) { note in
        HStack(alignment: .firstTextBaseline, spacing: 8) {
          self.label(note)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
          self.button(note)
        }
      }
    }
    .font(.callout)
    .lineLimit(nil)
    .fixedSize(horizontal: false, vertical: true)
    .frame(width: 320)
    .padding()
    .presentationCompactAdaptation(.popover)
  }
}

///
/// A text that a click copies
///
struct CopyButton: View {
  let text: String
  let help: LocalizedStringKey

  @State private var hasCopied = false

  var body: some View {
    Button {
      CellClipboard.write(text: self.text)
      self.hasCopied = true
    } label: {
      Text(verbatim: self.hasCopied ? String(localized: "Copied") : self.text)
        .truncationMode(.middle)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .help(self.help)
    .accessibilityLabel("Copy \(self.text)")
    .task(id: self.hasCopied) {
      if self.hasCopied, (try? await Task.sleep(for: .seconds(1))) != nil {
        self.hasCopied = false
      }
    }
  }
}

///
/// Shows whether a file is locked. A click changes this.
///
struct LockButton: View {
  let isLocked: Bool
  let toggle: () -> Void

  var body: some View {
    Button(action: self.toggle) {
      Image(systemName: self.isLocked ? "lock.fill" : "lock.open")
        .frame(width: 16, height: 16)
        .contentShape(Rectangle())
    }
    .buttonStyle(.borderless)
    .accessibilityLabel(self.isLocked ? "Unlock File" : "Lock File")
  }
}

//
//  ConsoleView.swift
//  LispSheets
//

#if os(macOS)
import SwiftUI

///
/// What the user is typing into the console. It stays when the console is hidden.
///
@Observable
final class ConsoleInput {
  var text = ""
  var history = InputHistory()
}

///
/// The console below the main view. It shows the errors of the workbook, what programs have
/// printed, and the values of the expressions that the user types.
///
struct ConsoleView: View {
  let model: WorkbookModel
  let input: ConsoleInput
  /// The name of the sheet in which expressions run; nil if there is none
  let sheetName: String?
  let isEditable: Bool
  @FocusState.Binding var focus: WorkbookView.Field?
  let open: (WorkbookProblems.Source) -> Void
  /// Returns false if the expression cannot run now. It then stays in its field.
  let run: (String) -> Bool

  /// Changes when the user wants to see the errors
  @State private var showsErrors = 0

  var body: some View {
    VStack(spacing: 0) {
      self.header
      Divider()
      ConsoleText(problems: self.model.problems, log: self.model.log,
                  showsErrors: self.showsErrors, open: self.open)
      self.inputField
    }
    .background(Color(nsColor: .textBackgroundColor))
    .onAppear {
      self.model.findsProblems = true
    }
    .onDisappear {
      self.model.findsProblems = false
    }
  }

  private var header: some View {
    let count = self.model.problems.count
    return HStack(spacing: 10) {
      Text("Console")
        .fontWeight(.semibold)
      if let sheetName = self.sheetName {
        Text(verbatim: sheetName)
          .foregroundStyle(.secondary)
          .lineLimit(1)
          .help("Expressions run in this sheet")
      }
      Spacer()
      if count > 0 {
        Button {
          self.showsErrors += 1
        } label: {
          Label(count == 1 ? "1 error" : "\(count) errors", systemImage: "exclamationmark.triangle")
        }
        .foregroundStyle(.red)
        .help("Show the errors of the workbook")
      }
      Button("Clear") {
        self.model.clearLog()
      }
      .disabled(self.model.log.entries.isEmpty)
      .help("Remove everything except for the errors of the workbook")
    }
    .buttonStyle(.borderless)
    .font(.callout)
    .padding(.horizontal, 12)
    .frame(height: 30)
    .background(.bar)
  }

  private var inputField: some View {
    HStack(spacing: 6) {
      Text(verbatim: ">")
        .foregroundStyle(.secondary)
        .accessibilityHidden(true)
      TextField("Expression", text: Bindable(self.input).text,
                prompt: Text("Expression in LispKit, or = for CS"))
        .labelsHidden()
        .textFieldStyle(.plain)
        .autocorrectionDisabled()
        .focused(self.$focus, equals: .console)
        .onSubmit {
          self.submit()
        }
        .onKeyPress(.upArrow) {
          if let text = self.input.history.previous(self.input.text) {
            self.input.text = text
          }
          return .handled
        }
        .onKeyPress(.downArrow) {
          if let text = self.input.history.next() {
            self.input.text = text
          }
          return .handled
        }
    }
    .font(.system(size: 12, design: .monospaced))
    .padding(.horizontal, 12)
    .padding(.vertical, 7)
    .disabled(!self.isEditable || self.sheetName == nil)
  }

  private func submit() {
    let text = self.input.text
    if !text.allSatisfy(\.isWhitespace) && self.run(text) {
      self.input.history.add(text)
      self.input.text = ""
    }
  }
}

///
/// The border above the console, with which the user changes its height
///
struct ConsoleBorder: View {
  @Binding var height: Double
  let visibleHeight: Double

  /// The height when the user started to drag
  @State private var start: Double? = nil

  static let heights = 100.0...1000.0

  var body: some View {
    Divider()
      .overlay {
        Color.clear
          .frame(height: 9)
          .contentShape(Rectangle())
          .pointerStyle(.rowResize)
          .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global).onChanged { drag in
            let start = self.start ?? self.visibleHeight
            self.start = start
            let height = (start - drag.translation.height).rounded()
            self.height = min(max(height, ConsoleBorder.heights.lowerBound),
                              ConsoleBorder.heights.upperBound)
          }.onEnded { _ in
            self.start = nil
          })
      }
      // The area for dragging covers a bit of the views above and below
      .zIndex(1)
      .accessibilityHidden(true)
  }
}

///
/// The text of the console: the errors, followed by the log. It is a text view of AppKit, in which
/// the user can select several lines, and which only has to add new text.
///
private struct ConsoleText: NSViewRepresentable {
  let problems: WorkbookProblems
  let log: ConsoleLog
  let showsErrors: Int
  let open: (WorkbookProblems.Source) -> Void

  func makeNSView(context: Context) -> NSScrollView {
    let scrollView = NSTextView.scrollableTextView()
    if let view = scrollView.documentView as? NSTextView {
      view.isEditable = false
      view.isSelectable = true
      view.usesFindBar = true
      view.drawsBackground = false
      view.textContainerInset = NSSize(width: 7, height: 6)
      view.linkTextAttributes = [.foregroundColor: NSColor.systemRed,
                                 .underlineStyle: NSUnderlineStyle.single.rawValue,
                                 .cursor: NSCursor.pointingHand]
      view.delegate = context.coordinator
      view.setAccessibilityLabel(String(localized: "Console"))
      self.update(view, context.coordinator)
    }
    scrollView.drawsBackground = false
    return scrollView
  }

  func updateNSView(_ scrollView: NSScrollView, context: Context) {
    if let view = scrollView.documentView as? NSTextView {
      self.update(view, context.coordinator)
    }
  }

  private func update(_ view: NSTextView, _ coordinator: Coordinator) {
    coordinator.open = self.open
    coordinator.update(view, self.problems, self.log)
    if coordinator.showsErrors != self.showsErrors {
      coordinator.showsErrors = self.showsErrors
      view.scrollToBeginningOfDocument(nil)
    }
  }

  func makeCoordinator() -> Coordinator {
    return Coordinator()
  }

  final class Coordinator: NSObject, NSTextViewDelegate {
    var open: (WorkbookProblems.Source) -> Void = { _ in }
    var showsErrors = 0

    private var problems = WorkbookProblems()
    /// The length of the errors at the start of the text
    private var problemsLength = 0
    /// The visible entries of the log, with their lengths
    private var entries: [(id: Int, length: Int)] = []

    private static let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)

    func update(_ view: NSTextView, _ problems: WorkbookProblems, _ log: ConsoleLog) {
      guard let storage = view.textStorage,
            problems != self.problems || self.entries.last?.id != log.entries.last?.id ||
              self.entries.count != log.entries.count else {
        return
      }
      var scrolls = view.visibleRect.maxY >= view.bounds.maxY - 20
      storage.beginEditing()
      if problems != self.problems {
        let text = Coordinator.text(of: problems)
        storage.replaceCharacters(in: NSRange(location: 0, length: self.problemsLength), with: text)
        self.problems = problems
        self.problemsLength = text.length
      }
      // Entries are only dropped at the start and added at the end
      let first = log.entries.first?.id
      let dropped = self.entries.firstIndex { $0.id == first } ?? self.entries.count
      let length = self.entries[..<dropped].reduce(0) { $0 + $1.length }
      storage.deleteCharacters(in: NSRange(location: self.problemsLength, length: length))
      self.entries.removeFirst(dropped)
      for entry in log.entries.dropFirst(self.entries.count) {
        let text = NSAttributedString(string: entry.text, attributes: [
          .font: Coordinator.font, .foregroundColor: Coordinator.color(of: entry.kind)
        ])
        storage.append(text)
        self.entries.append((entry.id, text.length))
        // The user wants to see the value
        scrolls = scrolls || entry.kind == .input
      }
      storage.endEditing()
      if scrolls {
        // The height is only an estimate for text without a layout
        if let layout = view.textLayoutManager {
          layout.ensureLayout(for: NSTextRange(location: layout.documentRange.endLocation))
        }
        view.scrollToEndOfDocument(nil)
      }
    }

    private static func color(of kind: ConsoleLog.Kind) -> NSColor {
      switch kind {
        case .input, .output:
          return .labelColor
        case .value, .note:
          return .secondaryLabelColor
        case .error:
          return .systemRed
      }
    }

    private static func text(of problems: WorkbookProblems) -> NSAttributedString {
      let result = NSMutableAttributedString()
      let attributes: [NSAttributedString.Key: Any] =
        [.font: Coordinator.font, .foregroundColor: NSColor.systemRed]
      for (index, problem) in problems.problems.enumerated() {
        var link = attributes
        // Links are strings or URLs
        link[.link] = String(index)
        result.append(NSAttributedString(string: problem.title, attributes: link))
        result.append(NSAttributedString(string: "  " + problem.message + "\n",
                                         attributes: attributes))
      }
      if problems.count > problems.problems.count {
        let more = String(localized: "\(problems.count - problems.problems.count) more errors")
        result.append(NSAttributedString(string: more + "\n", attributes: attributes))
      }
      return result
    }

    func textView(_ textView: NSTextView, clickedOnLink link: Any, at index: Int) -> Bool {
      guard let index = (link as? String).flatMap({ Int($0) }),
            self.problems.problems.indices.contains(index) else {
        return false
      }
      self.open(self.problems.problems[index].source)
      return true
    }
  }
}
#endif

//
//  ConsoleView.swift
//  LispSheets
//

#if os(macOS)
import LispKitCS
import SwiftUI

///
/// What the user has chosen and typed in the console. It stays when the console is hidden.
///
@Observable
final class ConsoleInput {

  enum Page {
    /// What programs have printed and expressions have returned, in the order of time
    case output
    /// The errors that the workbook has now
    case errors
  }

  var page = Page.output

  /// The sheet that the user has chosen for the expressions, until the main view shows another one
  var sheet: SheetID? = nil

  var text = ""
  var history = InputHistory()
}

///
/// The console of a workbook, below the main view. One page shows what programs have printed, and
/// the values of the expressions that the user types, the other one the errors of the workbook.
///
struct ConsoleView: View {
  let model: WorkbookModel
  let input: ConsoleInput
  let sheets: [SheetTab]
  /// The sheet in which expressions run; nil if there is none
  let sheet: SheetID?
  let isEditable: Bool
  /// Is the user typing a formula? Expressions can run, but showing the place of an error would
  /// have to finish it first.
  let isTypingFormula: Bool
  @FocusState.Binding var focus: WorkbookView.Field?
  let open: (WorkbookProblems.Source) -> Void
  /// Returns false if the expression cannot run now. It then stays in its field.
  let run: (ConsoleExpression) -> Bool
  let hide: () -> Void

  /// The language that the user has chosen last, also in other windows
  @AppStorage("ConsoleUsesCS") private var usesCS = false

  private var syntax: CSSyntax {
    return self.usesCS ? .cs : .lispkit
  }

  var body: some View {
    VStack(spacing: 0) {
      self.header
      Divider()
      switch self.input.page {
        case .output:
          ConsoleText(log: self.model.log)
          self.inputField
        case .errors:
          ProblemList(problems: self.model.problems, open: self.open)
            .disabled(self.isTypingFormula)
      }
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
    return HStack(spacing: 12) {
      Text("Console")
        .fontWeight(.semibold)
      HStack(spacing: 0) {
        self.button("Output", .output)
        self.button(count == 0 ? "Errors" : "Errors (\(count))", .errors, isRed: count > 0)
      }
      .padding(2)
      .background(Color.primary.opacity(0.07), in: .capsule)
      .accessibilityElement(children: .contain)
      .accessibilityLabel("Page")
      Spacer()
      if self.input.page == .output {
        Button("Clear") {
          self.model.clearLog()
        }
        .buttonStyle(.borderless)
        .disabled(self.model.log.entries.isEmpty)
        .help("Remove the output")
      }
      Button("Hide", action: self.hide)
        .buttonStyle(.borderless)
        .help("Hide the console")
    }
    .font(.callout)
    .padding(.horizontal, 12)
    .frame(height: 32)
    // A light gray, and in dark mode a gray that is lighter than the text below
    .background(Color.primary.opacity(0.06))
  }

  /// A segment of the switch between the pages. The segmented control of the system has only one
  /// color for its labels.
  private func button(_ title: LocalizedStringKey,
                      _ page: ConsoleInput.Page,
                      isRed: Bool = false) -> some View {
    let isSelected = self.input.page == page
    return Button {
      self.input.page = page
    } label: {
      Text(title)
        .foregroundStyle(isRed ? AnyShapeStyle(.red) : AnyShapeStyle(.primary))
        .padding(.horizontal, 10)
        .padding(.vertical, 2)
        .background {
          if isSelected {
            Capsule()
              .fill(Color(nsColor: .controlColor))
              .shadow(color: .black.opacity(0.15), radius: 1, y: 0.5)
          }
        }
        .contentShape(.capsule)
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(isSelected ? .isSelected : [])
  }

  /// The sheets in which expressions can run
  private var sheetMenu: some View {
    WidthLimit(maxWidth: 160) {
      Picker("Sheet", selection: Binding { self.sheet } set: { self.input.sheet = $0 }) {
        ForEach(self.sheets) { sheet in
          Text(verbatim: sheet.name).tag(Optional(sheet.id))
        }
      }
      .pickerStyle(.menu)
      .buttonStyle(.borderless)
      .labelsHidden()
      .controlSize(.small)
    }
    .help("The sheet in which expressions run")
  }

  private var languageMenu: some View {
    Picker("Language", selection: self.$usesCS) {
      Text(verbatim: "LispKit").tag(false)
      Text(verbatim: "CS").tag(true)
    }
    .pickerStyle(.menu)
    .buttonStyle(.borderless)
    .labelsHidden()
    .controlSize(.small)
    .fixedSize()
    .help("The language of the expression")
  }

  private var inputField: some View {
    HStack(spacing: 6) {
      if !self.sheets.isEmpty {
        self.sheetMenu
      }
      Text(verbatim: ">")
        .foregroundStyle(.secondary)
        .accessibilityHidden(true)
      TextField("Expression", text: Bindable(self.input).text,
                prompt: Text(self.usesCS ? "Expression in CS" : "Expression in LispKit"))
        .labelsHidden()
        .textFieldStyle(.plain)
        .autocorrectionDisabled()
        .focused(self.$focus, equals: .console)
        .onSubmit {
          self.submit()
        }
        .onKeyPress(.upArrow) {
          self.show(self.input.history.previous(self.expression))
          return .handled
        }
        .onKeyPress(.downArrow) {
          self.show(self.input.history.next())
          return .handled
        }
      self.languageMenu
    }
    .font(.system(size: 12, design: .monospaced))
    .padding(.horizontal, 12)
    .padding(.vertical, 7)
    .disabled(!self.isEditable || self.sheet == nil)
  }

  private var expression: ConsoleExpression {
    return ConsoleExpression(input: self.input.text, syntax: self.syntax)
  }

  /// Shows an expression of the history, together with its language.
  private func show(_ expression: ConsoleExpression?) {
    if let expression {
      self.input.text = expression.input
      self.usesCS = expression.syntax == .cs
    }
  }

  private func submit() {
    let expression = self.expression
    if !expression.isEmpty && self.run(expression) {
      self.input.history.add(expression)
      self.input.text = ""
    }
  }
}

///
/// Gives a view its ideal width, but not more than `maxWidth`. A frame would always be that wide.
///
private struct WidthLimit: Layout {
  let maxWidth: CGFloat

  func sizeThatFits(proposal: ProposedViewSize,
                    subviews: Subviews,
                    cache: inout ()) -> CGSize {
    guard let view = subviews.first else {
      return .zero
    }
    let size = view.sizeThatFits(.unspecified)
    return CGSize(width: min(size.width, self.maxWidth), height: size.height)
  }

  func placeSubviews(in bounds: CGRect,
                     proposal: ProposedViewSize,
                     subviews: Subviews,
                     cache: inout ()) {
    subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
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
/// The errors of a workbook, by sheet. A click shows where an error comes from.
///
private struct ProblemList: View {
  let problems: WorkbookProblems
  let open: (WorkbookProblems.Source) -> Void

  var body: some View {
    if self.problems.groups.isEmpty {
      Text("No Errors")
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    } else {
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 2) {
          ForEach(self.problems.groups) { group in
            Text(verbatim: group.name)
              .font(.callout.weight(.semibold))
              .foregroundStyle(.secondary)
              .padding(.horizontal, 12)
              .padding(.top, 8)
              .accessibilityAddTraits(.isHeader)
            ForEach(group.problems) { problem in
              ProblemRow(problem: problem) {
                self.open(problem.source)
              }
            }
            if group.count > group.problems.count {
              Text("\(group.count - group.problems.count) more errors")
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)
            }
          }
        }
        .padding(.bottom, 8)
      }
    }
  }
}

///
/// An error, after a pill with the name of its cell, table or code
///
private struct ProblemRow: View {
  let problem: WorkbookProblems.Problem
  let open: () -> Void

  @State private var isHovered = false

  var body: some View {
    Button(action: self.open) {
      HStack(alignment: .firstTextBaseline, spacing: 8) {
        Text(verbatim: self.problem.origin)
          .font(.callout)
          .foregroundStyle(.secondary)
          .lineLimit(1)
          .padding(.horizontal, 8)
          .padding(.vertical, 2)
          .background(Color.primary.opacity(0.08), in: .capsule)
        Text(verbatim: self.problem.message)
          .font(.system(size: 12, design: .monospaced))
          .foregroundStyle(.red)
          .multilineTextAlignment(.leading)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.horizontal, 6)
      .padding(.vertical, 3)
      .background(Color.primary.opacity(self.isHovered ? 0.06 : 0), in: .rect(cornerRadius: 5))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .padding(.horizontal, 6)
    .onHover { isHovered in
      self.isHovered = isHovered
    }
    .help("Show where this error comes from")
    .contextMenu {
      Button("Copy Message") {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(self.problem.message, forType: .string)
      }
    }
  }
}

///
/// The output in the order of time. It is a text view of AppKit, in which the user can select
/// several lines, and which only has to add new text.
///
private struct ConsoleText: NSViewRepresentable {
  let log: ConsoleLog

  func makeNSView(context: Context) -> NSScrollView {
    let scrollView = NSTextView.scrollableTextView()
    if let view = scrollView.documentView as? NSTextView {
      view.isEditable = false
      view.isSelectable = true
      view.usesFindBar = true
      view.drawsBackground = false
      // The margins belong to the paragraphs, since the lines between runs have none
      view.textContainerInset = NSSize(width: 0, height: 6)
      view.textContainer?.lineFragmentPadding = 0
      view.setAccessibilityLabel(String(localized: "Output"))
      context.coordinator.update(view, self.log)
    }
    scrollView.drawsBackground = false
    return scrollView
  }

  func updateNSView(_ scrollView: NSScrollView, context: Context) {
    if let view = scrollView.documentView as? NSTextView {
      context.coordinator.update(view, self.log)
    }
  }

  func makeCoordinator() -> Coordinator {
    return Coordinator()
  }

  final class Coordinator {
    /// The visible entries of the log, with their lengths
    private var entries: [(id: Int, length: Int)] = []

    private static let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)

    private static let margins: NSParagraphStyle = {
      let style = NSMutableParagraphStyle()
      style.firstLineHeadIndent = 12
      style.headIndent = 12
      style.tailIndent = -12
      return style
    }()

    func update(_ view: NSTextView, _ log: ConsoleLog) {
      guard let storage = view.textStorage,
            self.entries.last?.id != log.entries.last?.id ||
              self.entries.count != log.entries.count else {
        return
      }
      var scrolls = view.visibleRect.maxY >= view.bounds.maxY - 20
      storage.beginEditing()
      // Entries are only dropped at the start and added at the end
      let first = log.entries.first?.id
      let dropped = self.entries.firstIndex { $0.id == first } ?? self.entries.count
      let length = self.entries[..<dropped].reduce(0) { $0 + $1.length }
      storage.deleteCharacters(in: NSRange(location: 0, length: length))
      self.entries.removeFirst(dropped)
      for entry in log.entries.dropFirst(self.entries.count) {
        let text = NSMutableAttributedString(string: entry.text, attributes: [
          .font: Coordinator.font, .foregroundColor: Coordinator.color(of: entry.kind),
          .paragraphStyle: entry.kind == .separator ? NSParagraphStyle.default : Coordinator.margins
        ])
        if entry.kind == .separator {
          // Before the line break at the end
          text.insert(NSAttributedString(attachment: SeparatorAttachment()), at: text.length - 1)
        }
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
        case .value, .note, .separator:
          return .secondaryLabelColor
        case .error:
          return .systemRed
      }
    }
  }
}

///
/// A light gray line with the width of the text view
///
nonisolated private final class SeparatorAttachment: NSTextAttachment {
  private static let height: CGFloat = 11

  init() {
    super.init(data: nil, ofType: nil)
    self.allowsTextAttachmentView = false
    // TextKit 2 draws nothing without an image. It stretches this one to the bounds, and draws it
    // anew when the appearance changes.
    let size = NSSize(width: 1, height: SeparatorAttachment.height)
    self.image = NSImage(size: size, flipped: false) { rect in
      NSColor.separatorColor.setFill()
      NSRect(x: rect.minX, y: rect.midY.rounded(.down), width: rect.width, height: 1).fill()
      return true
    }
  }

  required init?(coder: NSCoder) {
    super.init(coder: coder)
  }

  override func attachmentBounds(for attributes: [NSAttributedString.Key: Any],
                                 location: any NSTextLocation,
                                 textContainer: NSTextContainer?,
                                 proposedLineFragment: CGRect,
                                 position: CGPoint) -> CGRect {
    let width = textContainer?.size.width ?? proposedLineFragment.width
    return CGRect(x: 0, y: 0, width: max(0, width), height: SeparatorAttachment.height)
  }
}
#endif

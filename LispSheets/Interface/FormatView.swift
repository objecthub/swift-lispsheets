//
//  FormatView.swift
//  LispSheets
//

import SwiftUI

///
/// What some cells have in common
///
nonisolated enum SharedValue<Value: Hashable>: Hashable {
  case same(Value)
  case mixed

  init(_ styles: Set<CellStyle>, _ value: (CellStyle) -> Value) {
    let values = Set(styles.map(value))
    if let value = values.first, values.count == 1 {
      self = .same(value)
    } else {
      self = .mixed
    }
  }

  var value: Value? {
    if case .same(let value) = self {
      return value
    }
    return nil
  }
}

///
/// Shows and changes how the selected cells look
///
struct FormatView: View {
  let model: WorkbookModel
  let sheet: SheetSnapshot
  let selection: GridSelection
  @FocusState.Binding var focus: WorkbookView.Field?
  let isEditable: Bool
  /// Puts what was typed into the cell. Returns false if it is not valid.
  let commit: () -> Bool
  let close: () -> Void
  #if os(iOS)
  /// Is there a title above the format on an iPhone?
  var hasTitle = true
  #endif

  /// Identifies a color, which the user may change many times while trying out colors
  private struct ColorID: Hashable {
    let property: WritableKeyPath<CellStyle, StyleColor?>
    let area: StyleArea
  }

  private static let fontSizes: [Double] = [
    8, 9, 10, 11, 12, 13, 14, 16, 18, 20, 24, 28, 36, 48, 72
  ]

  #if os(iOS)
  @Environment(\.horizontalSizeClass) private var sizeClass
  @State private var keyboardHeight: CGFloat = 0
  #endif
  /// The width of new borders; nil removes them
  @State private var borderWidth: Double? = 1
  @State private var borderColor: StyleColor? = nil
  @State private var error: String? = nil
  /// Cells that are merged if the user confirms it
  @State private var merge: WorkbookModel.Merge? = nil

  var body: some View {
    let area = self.selection.styleArea
    let styles = self.selection.isSingleCell ? [self.activeStyle] :
      self.model.styles(in: area, ofSheet: self.sheet.id)
    ScrollViewReader { proxy in
      Form {
        self.textSection(styles)
        self.cellSection(styles)
        self.borderSection
        self.valueSection(styles)
        Section {
          Button("Clear Format") {
            self.perform {
              try self.model.clearStyles(in: area, ofSheet: self.sheet.id)
            }
          }
        }
      }
      .formStyle(.grouped)
      .disabled(!self.isEditable)
      #if os(iOS)
      .safeAreaInset(edge: .top, spacing: 0) {
        // On an iPhone, the panel covers the toolbar
        if self.sizeClass == .compact && self.hasTitle {
          HStack {
            Text("Format")
              .font(.headline)
            Spacer()
            Button("Done", action: self.close)
          }
          .padding()
          .background(.bar)
        }
      }
      // The form does not make room for the keyboard in a sheet that can have half the height
      .contentMargins(.bottom, self.keyboardHeight, for: .scrollContent)
      .onReceive(NotificationCenter.default.publisher(
        for: UIResponder.keyboardWillChangeFrameNotification)) { notification in
        let frame = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect
        self.keyboardHeight = self.sizeClass == .compact ? frame?.height ?? 0 : 0
      }
      .onReceive(NotificationCenter.default.publisher(
        for: UIResponder.keyboardWillHideNotification)) { _ in
        self.keyboardHeight = 0
      }
      .task(id: self.keyboardHeight) {
        // The keyboard also makes the sheet larger, which takes a moment
        if self.keyboardHeight > 0 && self.focus == .format,
           (try? await Task.sleep(for: .seconds(0.4))) != nil {
          withAnimation {
            proxy.scrollTo(FormatField.id, anchor: .center)
          }
        }
      }
      #endif
    }
    .alert("The format could not be changed.",
           isPresented: Binding(get: { self.error != nil }, set: { _ in self.error = nil })) {
      Button("OK") {}
    } message: {
      Text(self.error ?? "")
    }
    // On an iPhone, this view is a sheet, and nothing else could show the question
    .confirmsMerging(self.$merge) { merge in
      self.mergeCells(in: merge.area, merge.direction, ofSheet: merge.sheet)
    }
  }

  // MARK: - Changing styles

  private func perform(_ action: () throws -> Void) {
    do {
      try action()
    } catch {
      self.error = error.localizedDescription
    }
  }

  private func change(id: AnyHashable? = nil, _ change: @escaping (inout CellStyle) -> Void) {
    self.perform {
      try self.model.changeStyles(in: self.selection.styleArea, ofSheet: self.sheet.id, id: id,
                                  change)
    }
  }

  /// Sets a property, or makes it automatic if `value` is nil.
  private func set<Value>(_ path: WritableKeyPath<CellStyle, Value?>,
                          _ property: StyleProperties,
                          _ value: Value?,
                          id: AnyHashable? = nil) {
    if let value {
      self.change(id: id) { $0[keyPath: path] = value }
    } else {
      self.perform {
        try self.model.resetStyles(property, in: self.selection.styleArea, ofSheet: self.sheet.id)
      }
    }
  }

  // MARK: - Text

  private func textSection(_ styles: Set<CellStyle>) -> some View {
    let font = SharedValue(styles, \.font)
    let size = SharedValue(styles, \.size)
    return Section("Text") {
      self.picker("Font", font, options: self.fontOptions(font.value ?? nil)) { font in
        self.set(\.font, .font, font)
      }
      HStack(spacing: 8) {
        self.picker("Size", size, options: self.sizeOptions(size.value ?? nil)) { size in
          self.set(\.size, .size, size)
        }
        Stepper("Size") {
          self.changeSize(by: 1)
        } onDecrement: {
          self.changeSize(by: -1)
        }
        .labelsHidden()
      }
      HStack {
        self.toggle("Bold", systemImage: "bold", \.bold, styles)
        self.toggle("Italic", systemImage: "italic", \.italic, styles)
        self.toggle("Underline", systemImage: "underline", \.underline, styles)
        self.toggle("Strikethrough", systemImage: "strikethrough", \.strikethrough, styles)
      }
      self.colorPicker("Color", \.color, .color, styles)
    }
  }

  private func fontOptions(_ font: String?) -> [(value: String?, title: String)] {
    var names = CellText.fontFamilies
    if let font, !names.contains(font) {
      // This device does not have it
      names.insert(font, at: 0)
    }
    return [(nil, String(localized: "Default"))] + names.map { ($0, $0) }
  }

  private func sizeOptions(_ size: Double?) -> [(value: Double?, title: String)] {
    var sizes = FormatView.fontSizes
    if let size, !sizes.contains(size) {
      sizes.append(size)
      sizes.sort()
    }
    return [(nil, String(localized: "Default"))] + sizes.map { ($0, $0.formatted()) }
  }

  /// Changes the size of all cells to a size next to that of the active one.
  private func changeSize(by difference: Double) {
    let size = max(1, (self.activeStyle.size ?? CellText.defaultFontSize) + difference)
    self.change { $0.size = size }
  }

  private var activeStyle: CellStyle {
    return self.sheet.value.effectiveStyle(at: self.selection.active,
                                           workbookStyle: self.model.workbook.settings.style)
  }

  // MARK: - Cell

  private func cellSection(_ styles: Set<CellStyle>) -> some View {
    Section("Cell") {
      self.colorPicker("Background", \.background, .background, styles)
      self.picker("Horizontal", SharedValue(styles, \.align), options: [
        (nil, String(localized: "Automatic")), (.left, String(localized: "Left")),
        (.center, String(localized: "Center")), (.right, String(localized: "Right"))
      ]) { align in
        self.set(\.align, .align, align)
      }
      self.picker("Vertical", SharedValue(styles) { $0.valign ?? .middle }, options: [
        (.top, String(localized: "Top")), (.middle, String(localized: "Middle")),
        (.bottom, String(localized: "Bottom"))
      ]) { valign in
        self.change { $0.valign = valign }
      }
      self.picker("Wrap Text", SharedValue(styles) { $0.wrap ?? false }, options: [
        (true, String(localized: "Yes")), (false, String(localized: "No"))
      ]) { wrap in
        self.change { $0.wrap = wrap }
      }
      if self.selection.canUnmerge(self.sheet.layout.mergedAreas) {
        Button("Unmerge Cells") {
          self.perform {
            if self.commit() {
              try self.model.unmergeCells(in: self.selection.styleArea, ofSheet: self.sheet.id)
            }
          }
        }
      }
      let directions = self.selection.mergeDirections
      if !directions.isEmpty || !self.selection.canUnmerge(self.sheet.layout.mergedAreas) {
        Menu("Merge Cells") {
          ForEach(MergeDirection.allCases, id: \.self) { direction in
            Button(direction.title, systemImage: direction.systemImage) {
              self.mergeSelection(direction)
            }
            .disabled(!directions.contains(direction))
          }
        }
        .disabled(directions.isEmpty)
      }
    }
  }

  /// Merges the selected cells, or asks first if contents would be deleted.
  private func mergeSelection(_ direction: MergeDirection) {
    if self.commit() {
      let (area, id) = (self.selection.styleArea, self.sheet.id)
      self.merge = self.model.lossOfMerging(area, direction, ofSheet: id)
      if self.merge == nil {
        self.mergeCells(in: area, direction, ofSheet: id)
      }
    }
  }

  private func mergeCells(in area: StyleArea, _ direction: MergeDirection, ofSheet id: SheetID) {
    Task {
      do {
        try await self.model.mergeCells(in: area, direction, ofSheet: id)
      } catch {
        self.error = error.localizedDescription
      }
    }
  }

  // MARK: - Borders

  private var borderSection: some View {
    Section {
      Picker("Line", selection: self.$borderWidth) {
        Text("None").tag(Double?.none)
        ForEach([0.5, 1, 2, 3], id: \.self) { width in
          Text("\(width.formatted()) pt").tag(Double?.some(width))
        }
      }
      if self.borderWidth != nil {
        ColorRow(title: "Color", color: self.borderColor, isMixed: false) { color in
          self.borderColor = color
        }
      }
      HStack(spacing: 2) {
        self.borderButton("All Borders", .all)
        self.borderButton("Outside Borders", .outside)
        self.borderButton("Inside Borders", .inside)
          .disabled(self.selection.isSingleCell)
        self.borderButton("Top Border", .top)
        self.borderButton("Left Border", .left)
        self.borderButton("Bottom Border", .bottom)
        self.borderButton("Right Border", .right)
        self.borderButton("Clear Borders", []) {
          self.setBorders(.all, nil)
        }
      }
    } header: {
      Text("Borders")
    } footer: {
      Text(self.borderWidth == nil ? "Choose the borders to remove." :
             "Choose the borders to set.")
    }
  }

  private func setBorders(_ edges: BorderEdges, _ edge: CellBorders.Edge?) {
    self.perform {
      try self.model.setBorders(edges, edge, in: self.selection.styleArea, ofSheet: self.sheet.id)
    }
  }

  private func borderButton(_ title: LocalizedStringKey, _ edges: BorderEdges) -> some View {
    return self.borderButton(title, edges) {
      self.setBorders(edges, self.borderWidth.map {
        CellBorders.Edge(color: self.borderColor, width: $0)
      })
    }
  }

  /// A button whose icon shows `edges`
  private func borderButton(_ title: LocalizedStringKey,
                            _ edges: BorderEdges,
                            action: @escaping () -> Void) -> some View {
    Button(action: action) {
      BorderIcon(edges: edges)
        .frame(width: 18, height: 18)
        .padding(4)
        .contentShape(Rectangle())
    }
    .buttonStyle(.borderless)
    .help(title)
    .accessibilityLabel(title)
  }

  // MARK: - Value

  private func valueSection(_ styles: Set<CellStyle>) -> some View {
    let format = SharedValue(styles, \.format)
    let kind = SharedValue(styles) { $0.format?.kind }
    return Section("Value") {
      self.picker("Format", kind, options: [
        (nil, String(localized: "Default")), (.number, String(localized: "Number")),
        (.percent, String(localized: "Percent")), (.scientific, String(localized: "Scientific")),
        (.currency, String(localized: "Currency")), (.date, String(localized: "Date")),
        (.checkbox, String(localized: "Checkbox"))
      ]) { kind in
        self.changeKind(kind)
      }
      // The details of different formats cannot be shown, but changing the kind sets all of them
      if case .same(.some(let format)) = format {
        if format.kind == .date {
          FormatField(title: "Pattern", text: format.pattern ?? "", prompt: "dd.MM.yyyy",
                      focus: self.$focus) { pattern in
            self.setFormat(format) { $0.pattern = pattern.isEmpty ? nil : pattern }
          }
        } else if format.kind != .checkbox {
          self.numberDetails(format)
        }
        if let state = self.model.state(of: self.selection.active, sheet: self.sheet.id),
           state.value != nil {
          LabeledContent("Preview") {
            Text(verbatim: CellText(state, style: self.activeStyle,
                                    locale: self.model.workbook.settings.locale).text)
          }
        }
      }
    }
  }

  @ViewBuilder
  private func numberDetails(_ format: ValueFormat) -> some View {
    Stepper {
      LabeledContent("Decimals") {
        Text(format.decimals.map { "\($0)" } ?? String(localized: "Automatic"))
      }
    } onIncrement: {
      let decimals = min((format.decimals ?? -1) + 1, ValueFormat.maxDecimals)
      self.setFormat(format) { $0.decimals = decimals }
    } onDecrement: {
      // Below 0, their number is automatic
      let decimals = format.decimals.flatMap { $0 > 0 ? $0 - 1 : nil }
      self.setFormat(format) { $0.decimals = decimals }
    }
    if format.kind != .scientific {
      Toggle("Separate Thousands", isOn: Binding {
        format.grouping ?? (format.kind == .currency)
      } set: { grouping in
        self.setFormat(format) { $0.grouping = grouping }
      })
    }
    if format.kind == .currency {
      FormatField(title: "Currency", text: format.currency ?? "",
                  prompt: Locale.current.currency?.identifier ?? "CHF",
                  focus: self.$focus) { currency in
        let currency = currency.filter { !$0.isWhitespace }.uppercased()
        self.setFormat(format) { $0.currency = currency.isEmpty ? nil : currency }
      }
    }
  }

  private func setFormat(_ format: ValueFormat, _ change: (inout ValueFormat) -> Void) {
    var format = format
    change(&format)
    self.change { $0.format = format }
  }

  private func changeKind(_ kind: ValueFormat.Kind?) {
    let old = self.activeStyle.format
    let format = kind.map { kind in
      var format = ValueFormat(kind)
      if kind != .date && kind != .checkbox {
        format.decimals = old?.decimals
        format.grouping = kind == .scientific ? nil : old?.grouping
      }
      return format
    }
    self.set(\.format, .format, format)
  }

  // MARK: - Controls

  /// A menu that shows "Mixed" if the cells differ
  private func picker<Value: Hashable>(_ title: LocalizedStringKey,
                                       _ value: SharedValue<Value>,
                                       options: [(value: Value, title: String)],
                                       set: @escaping (Value) -> Void) -> some View {
    Picker(title, selection: Binding { value } set: { new in
      if new != value, let value = new.value {
        set(value)
      }
    }) {
      if value == .mixed {
        Text("Mixed").tag(SharedValue<Value>.mixed)
      }
      ForEach(options, id: \.value) { option in
        Text(verbatim: option.title).tag(SharedValue.same(option.value))
      }
    }
    .pickerStyle(.menu)
  }

  private func toggle(_ title: LocalizedStringKey,
                      systemImage: String,
                      _ property: WritableKeyPath<CellStyle, Bool?>,
                      _ styles: Set<CellStyle>) -> some View {
    let value = SharedValue(styles) { $0[keyPath: property] ?? false }
    return Toggle(title, systemImage: systemImage, isOn: Binding {
      value.value ?? false
    } set: { _ in
      self.perform {
        try self.model.toggleStyle(property, in: self.selection.styleArea, ofSheet: self.sheet.id)
      }
    })
    .toggleStyle(.button)
    .labelStyle(.iconOnly)
    .overlay {
      if value == .mixed {
        RoundedRectangle(cornerRadius: 6)
          .strokeBorder(.secondary, style: StrokeStyle(lineWidth: 1, dash: [3]))
          .allowsHitTesting(false)
      }
    }
    .help(title)
    .accessibilityValue(value == .mixed ? Text("Mixed") : Text(value.value ?? false ? "On" : "Off"))
  }

  private func colorPicker(_ title: LocalizedStringKey,
                           _ path: WritableKeyPath<CellStyle, StyleColor?>,
                           _ property: StyleProperties,
                           _ styles: Set<CellStyle>) -> some View {
    let value = SharedValue(styles) { $0[keyPath: path] }
    return ColorRow(title: title, color: value.value ?? nil, isMixed: value == .mixed,
                    isBackground: property == .background) { color in
      // Going back to the default is a step of its own
      let id = color.map { _ in ColorID(property: path, area: self.selection.styleArea) }
      self.set(path, property, color, id: id)
    }
  }
}

///
/// Shows a color, lets the user choose another one or go back to the default
///
private struct ColorRow: View {
  let title: LocalizedStringKey
  let color: StyleColor?
  let isMixed: Bool
  var isBackground = false
  let set: (StyleColor?) -> Void

  @Environment(\.self) private var environment

  /// The color with which the user starts. It must not be transparent, since most of the ways to
  /// choose another color keep the opacity.
  private var defaultColor: Color {
    return (self.environment.colorScheme == .dark) == self.isBackground ? .black : .white
  }

  var body: some View {
    HStack(spacing: 8) {
      // As the label of the color picker, the value would not be at the right on macOS
      LabeledContent(self.title) {
        if self.isMixed {
          Text("Mixed")
        } else if self.color == nil {
          Text("Default")
        }
      }
      .accessibilityHidden(true)
      ColorPicker(self.title, selection: Binding {
        self.color.map { Color($0) } ?? self.defaultColor
      } set: { color in
        let color = StyleColor(color.resolve(in: self.environment))
        if color != self.color {
          self.set(color)
        }
      })
      .labelsHidden()
      .accessibilityValue(self.isMixed ? Text("Mixed") :
                            self.color == nil ? Text("Default") : Text(verbatim: ""))
      if self.isMixed || self.color != nil {
        Button("Use Default", systemImage: "xmark.circle") {
          self.set(nil)
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .help("Use the default color")
      }
    }
  }
}

///
/// A text of the format, which is applied when the user presses Return or leaves the field
///
private struct FormatField: View {

  /// What the user has typed, and what to do with it. The selection can already be a different one
  /// when the field loses the focus.
  private struct Draft {
    var text: String
    let commit: (String) -> Void
  }

  /// Only one is visible at a time
  static let id = "FormatField"

  let title: LocalizedStringKey
  let text: String
  let prompt: String
  @FocusState.Binding var focus: WorkbookView.Field?
  let commit: (String) -> Void

  @State private var draft: Draft? = nil

  var body: some View {
    LabeledContent(self.title) {
      TextField(self.title, text: Binding { self.draft?.text ?? self.text } set: { text in
        if self.draft != nil {
          self.draft?.text = text
        } else if text != self.text {
          self.draft = Draft(text: text, commit: self.commit)
        }
      }, prompt: Text(verbatim: self.prompt))
        .labelsHidden()
        .multilineTextAlignment(.trailing)
        .autocorrectionDisabled()
        #if os(iOS)
        // Capital letters have another meaning in patterns
        .textInputAutocapitalization(.never)
        #endif
        .focused(self.$focus, equals: .format)
        .onSubmit {
          self.finish()
        }
    }
    .id(FormatField.id)
    .onChange(of: self.focus) {
      if self.focus != .format {
        self.finish()
      }
    }
    .onDisappear {
      self.finish()
    }
  }

  private func finish() {
    if let draft = self.draft {
      self.draft = nil
      draft.commit(draft.text)
    }
  }
}

///
/// Four cells with the chosen edges
///
private struct BorderIcon: View {
  let edges: BorderEdges

  var body: some View {
    Canvas { context, size in
      let rect = CGRect(origin: .zero, size: size).insetBy(dx: 1, dy: 1)
      func draw(_ start: CGPoint, _ end: CGPoint, _ edge: BorderEdges) {
        let isChosen = self.edges.contains(edge)
        let path = Path { path in
          path.move(to: start)
          path.addLine(to: end)
        }
        context.stroke(path, with: isChosen ? .foreground : .color(.secondary.opacity(0.4)),
                       lineWidth: isChosen ? 2 : 0.5)
      }
      func drawAll(_ edges: [(CGPoint, CGPoint, BorderEdges)]) {
        // The chosen edges are above the others
        for (start, end, edge) in edges.filter({ !self.edges.contains($0.2) }) +
            edges.filter({ self.edges.contains($0.2) }) {
          draw(start, end, edge)
        }
      }
      let (left, top, right, bottom) = (rect.minX, rect.minY, rect.maxX, rect.maxY)
      drawAll([
        (CGPoint(x: left, y: top), CGPoint(x: right, y: top), .top),
        (CGPoint(x: left, y: top), CGPoint(x: left, y: bottom), .left),
        (CGPoint(x: left, y: bottom), CGPoint(x: right, y: bottom), .bottom),
        (CGPoint(x: right, y: top), CGPoint(x: right, y: bottom), .right),
        (CGPoint(x: left, y: rect.midY), CGPoint(x: right, y: rect.midY), .horizontal),
        (CGPoint(x: rect.midX, y: top), CGPoint(x: rect.midX, y: bottom), .vertical)
      ])
    }
  }
}

extension StyleColor {
  init(_ color: Color.Resolved) {
    func byte(_ component: Float) -> UInt8 {
      return UInt8((max(0, min(component, 1)) * 255).rounded())
    }
    self.init(red: byte(color.red), green: byte(color.green), blue: byte(color.blue),
              alpha: byte(color.opacity))
  }
}

///
/// The menu for formatting the selected cells. The window in front provides the action.
///
struct FormatCommands: Commands {
  @FocusedValue(\.toggleStyle) private var toggleStyle
  @FocusedValue(\.mergeMenu) private var mergeMenu

  var body: some Commands {
    CommandMenu("Format") {
      self.button("Bold", \.bold, "b")
      self.button("Italic", \.italic, "i")
      self.button("Underline", \.underline, "u")
      Divider()
      ForEach(MergeDirection.allCases, id: \.self) { direction in
        Button(direction.title) {
          self.mergeMenu?.perform(.merge(direction))
        }
        .disabled(!(self.mergeMenu?.directions.contains(direction) ?? false))
      }
      Button("Unmerge Cells") {
        self.mergeMenu?.perform(.unmerge)
      }
      .disabled(!(self.mergeMenu?.canUnmerge ?? false))
    }
  }

  private func button(_ title: LocalizedStringKey,
                      _ property: WritableKeyPath<CellStyle, Bool?>,
                      _ key: KeyEquivalent) -> some View {
    Button(title) {
      self.toggleStyle?(property)
    }
    .keyboardShortcut(key)
    .disabled(self.toggleStyle == nil)
  }
}

///
/// What the menu Format can do with merged cells
///
struct MergeMenu {
  let directions: [MergeDirection]
  let canUnmerge: Bool
  let perform: (CellAction) -> Void
}

extension View {

  /// Asks whether to merge cells although some of them lose their content.
  func confirmsMerging(_ merge: Binding<WorkbookModel.Merge?>,
                       perform: @escaping (WorkbookModel.Merge) -> Void) -> some View {
    return self.alert("Merge these cells?", isPresented: Binding {
      merge.wrappedValue != nil
    } set: { _ in
      merge.wrappedValue = nil
    }, presenting: merge.wrappedValue) { merge in
      Button("Cancel", role: .cancel) {}
      Button("Merge", role: .destructive) {
        perform(merge)
      }
    } message: { merge in
      let count = merge.clearedCount
      if let kept = merge.kept {
        Text("""
          Only the content of \(kept.description) stays. Number of other cells whose content is \
          deleted: \(count).
          """)
      } else if merge.direction == .horizontal {
        Text("""
          In each row, only the first content stays. Number of other cells whose content is \
          deleted: \(count).
          """)
      } else {
        Text("""
          In each column, only the first content stays. Number of other cells whose content is \
          deleted: \(count).
          """)
      }
    }
  }
}

extension FocusedValues {
  private struct MergeMenuKey: FocusedValueKey {
    typealias Value = MergeMenu
  }

  /// Merges and splits the selected cells
  var mergeMenu: MergeMenu? {
    get { self[MergeMenuKey.self] }
    set { self[MergeMenuKey.self] = newValue }
  }

  private struct ToggleStyleKey: FocusedValueKey {
    typealias Value = (WritableKeyPath<CellStyle, Bool?>) -> Void
  }

  /// Toggles a property of the selected cells
  var toggleStyle: ((WritableKeyPath<CellStyle, Bool?>) -> Void)? {
    get { self[ToggleStyleKey.self] }
    set { self[ToggleStyleKey.self] = newValue }
  }
}

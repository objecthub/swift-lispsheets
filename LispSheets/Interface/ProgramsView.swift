//
//  ProgramsView.swift
//  LispSheets
//

import LispKitCS
import SwiftUI

///
/// What the user has typed into a program and the document does not have yet
///
@Observable
final class ProgramDraft {
  private(set) var part: WorkbookBundle.Part? = nil
  private(set) var source = ""

  func source(of part: WorkbookBundle.Part) -> String? {
    return self.part == part ? self.source : nil
  }

  func set(_ source: String, of part: WorkbookBundle.Part) {
    self.part = part
    self.source = source
  }

  /// Puts the draft into the document.
  func commit(to model: WorkbookModel) throws {
    if let part = self.part {
      try model.setSource(self.source, of: part)
      self.part = nil
    }
  }
}

#if os(iOS)
///
/// Edits the programs and libraries of a workbook and shows the outcome of the last run
///
struct ProgramsView: View {
  let model: WorkbookModel
  let draft: ProgramDraft
  @FocusState.Binding var focus: WorkbookView.Field?
  let isEditable: Bool
  let close: () -> Void

  @Environment(\.horizontalSizeClass) private var sizeClass
  @State private var part: WorkbookBundle.Part? = nil
  @State private var namesProgram = false
  @State private var programName = ""

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      // On an iPhone, the programs cover the workbook and its toolbar
      if self.sizeClass == .compact {
        HStack {
          Text("Programs")
            .font(.headline)
          Spacer()
          Button("Done", action: self.close)
        }
      }
      HStack {
        Picker("Program", selection: Binding { self.selected } set: { part in
          // The draft can only be left in a damaged program, which cannot be changed
          try? self.draft.commit(to: self.model)
          self.part = part
        }) {
          ForEach(self.model.workbook.programParts, id: \.self) { part in
            Text(verbatim: self.model.workbook.title(of: part)).tag(part)
          }
        }
        .labelsHidden()
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
        Menu("Add or Delete", systemImage: "ellipsis.circle") {
          Button("New Program…") {
            self.programName = ""
            self.namesProgram = true
          }
          Button("New Library") {
            self.part = self.model.addNewLibrary()
          }
          switch self.selected {
            case .program(let id) where id != self.model.workbook.initializer.id:
              Button("Delete Program", role: .destructive) {
                self.model.removeProgram(id)
              }
            case .library(let id):
              Button("Delete Library", role: .destructive) {
                self.model.removeLibrary(id)
              }
            default:
              EmptyView()
          }
        }
        .labelStyle(.iconOnly)
        .fixedSize()
        .disabled(!self.isEditable)
      }
      ProgramEditor(model: self.model, draft: self.draft, part: self.selected,
                    focus: self.$focus, isEditable: self.isEditable)
        .id(self.selected)
      ProgramOutcome(model: self.model)
    }
    .padding()
    .alert("New Program", isPresented: self.$namesProgram) {
      TextField("Name", text: self.$programName)
      Button("Cancel", role: .cancel) {}
      Button("Add") {
        let program = WorkbookProgram(name: self.programName)
        self.model.addProgram(program)
        self.part = .program(program.id)
      }
      .disabled(self.programName.allSatisfy(\.isWhitespace) ||
                self.model.workbook.programs.contains { $0.name == self.programName })
    } message: {
      Text("Other code can run it with (load \"name\").")
    }
  }

  /// The selected program may have been deleted
  private var selected: WorkbookBundle.Part {
    if let part = self.part, self.model.workbook.programParts.contains(part) {
      return part
    }
    return .program(self.model.workbook.initializer.id)
  }
}
///
/// The errors, the output and the result of the last run of the programs
///
struct ProgramOutcome: View {
  let model: WorkbookModel

  var body: some View {
    let errors = self.model.programErrors
    let value = self.model.evaluation?.value
    VStack(alignment: .leading, spacing: 8) {
      if self.model.needsRun {
        Label("Changes take effect when the programs run again.", systemImage: "info.circle")
          .font(.caption)
          .foregroundStyle(.secondary)
      }
      if !errors.isEmpty || !self.model.output.isEmpty || value != nil {
        Divider()
        ScrollView {
          VStack(alignment: .leading, spacing: 6) {
            ForEach(errors, id: \.self) { error in
              Text(verbatim: error)
                .foregroundStyle(.red)
            }
            if !self.model.output.isEmpty {
              Text(verbatim: self.model.output)
            }
            if let value {
              Text(verbatim: "⇒ " + value)
                .foregroundStyle(.secondary)
            }
          }
          .font(.callout.monospaced())
          .textSelection(.enabled)
          .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxHeight: 180)
        .fixedSize(horizontal: false, vertical: true)
      }
    }
  }
}
#endif

extension WorkbookModel {
  private static let newLibrary = """
    (define-library (my library)
      (export hello)
      (import (lispkit base))
      (begin
        (define (hello) "Hello!")))
    """

  /// Adds a library that the user can change.
  func addNewLibrary() -> WorkbookBundle.Part {
    let library = WorkbookLibrary(source: WorkbookModel.newLibrary)
    self.addLibrary(library)
    return .library(library.id)
  }

  /// The error of the last run of an initializer, or the one of a library
  func error(of part: WorkbookBundle.Part) -> String? {
    switch part {
      case .program(self.workbook.initializer.id):
        return self.outcome.initializer?.error
      case .sheetInitializer(let id):
        return self.outcome.sheets[id]?.error
      case .library(let id):
        return self.outcome.libraries[id]
      default:
        return nil
    }
  }

  /// All of these errors, with the names of the programs
  var programErrors: [String] {
    return self.workbook.programParts.compactMap { part in
      self.error(of: part).map { error in
        part == .program(self.workbook.initializer.id) ? error :
          self.workbook.title(of: part) + ": " + error
      }
    }
  }
}

///
/// Edits the source of a program. The document gets the changes when the user pauses typing.
///
struct ProgramEditor: View {
  let model: WorkbookModel
  let draft: ProgramDraft
  let part: WorkbookBundle.Part
  #if os(iOS)
  @FocusState.Binding var focus: WorkbookView.Field?
  #endif
  let isEditable: Bool
  #if os(macOS)
  /// Called when the editor gets the focus
  let focused: () -> Void

  @State private var editorState = CodeEditorState()
  #endif

  @State private var error: String? = nil

  var body: some View {
    let program = self.model.workbook.code(of: self.part)
    self.editor(self.draft.source(of: self.part) ?? program.source, program.syntax)
      .task(id: self.draft.source(of: self.part)) {
        guard self.draft.source(of: self.part) != nil,
              (try? await Task.sleep(for: .milliseconds(500))) != nil else {
          return
        }
        self.commit()
      }
      .onDisappear {
        self.commit()
      }
  }

  #if os(macOS)
  /// The syntax is in the inspector.
  private func editor(_ source: String, _ syntax: CSSyntax?) -> some View {
    VStack(spacing: 0) {
      CodeBar(title: self.model.workbook.title(of: self.part), state: self.editorState,
              needsRun: self.model.needsRun, error: self.error)
      Divider()
      // Libraries, which have no other syntax, cannot refer to cells
      CodeEditor(text: source, options: syntax.map { SchemeEngine.options($0) } ??
                   CSOptions(syntax: .lispkit, referencesEnabled: false),
                 isEditable: self.isEditable, state: self.editorState,
                 isReady: CodeAnalyzer.shared.isReady, undoManager: self.model.undoManager,
                 change: { self.draft.set($0, of: self.part) }, commit: { self.commit() },
                 focused: self.focused)
    }
    .task {
      await CodeAnalyzer.shared.start()
    }
  }
  #else
  private func editor(_ source: String, _ syntax: CSSyntax?) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      if let syntax {
        Picker("Syntax", selection: Binding { syntax } set: { self.commit(syntax: $0) }) {
          Text(verbatim: "CS").tag(CSSyntax.cs)
          Text(verbatim: "LispKit").tag(CSSyntax.lispkit)
        }
        .pickerStyle(.segmented)
        .disabled(!self.isEditable)
      }
      TextEditor(text: Binding {
        self.draft.source(of: self.part) ?? source
      } set: { text in
        if text != self.draft.source(of: self.part) ?? source {
          self.draft.set(text, of: self.part)
        }
      })
      .font(.body.monospaced())
      .autocorrectionDisabled()
      .textInputAutocapitalization(.never)
      // This keyboard types no typographic quotes
      .keyboardType(.asciiCapable)
      .focused(self.$focus, equals: .program)
      .disabled(!self.isEditable)
      .frame(minHeight: 120)
      .border(.separator)
      if let error = self.error {
        Text(verbatim: error)
          .font(.caption)
          .foregroundStyle(.red)
      }
    }
  }
  #endif

  private func commit(syntax: CSSyntax? = nil) {
    do {
      try self.draft.commit(to: self.model)
      if let syntax {
        try self.model.setSource(self.model.workbook.code(of: self.part).source, syntax: syntax,
                                 of: self.part)
      }
      self.error = nil
    } catch {
      self.error = error.localizedDescription
    }
  }
}

extension Workbook {

  /// The programs and libraries, starting with the initializers
  var programParts: [WorkbookBundle.Part] {
    return [.program(self.initializer.id)] + self.sheets.map { .sheetInitializer($0.id) } +
      self.programs.map { .program($0.id) } + self.libraries.map { .library($0.id) }
  }

  /// The source, and the syntax if it can be chosen
  func code(of part: WorkbookBundle.Part) -> (source: String, syntax: CSSyntax?) {
    switch part {
      case .program(let id):
        let program = ([self.initializer] + self.programs).first { $0.id == id }
        return (program?.source ?? "", program?.syntax ?? .cs)
      case .sheetInitializer(let id):
        let program = self[sheet: id]?.initializer
        return (program?.source ?? "", program?.syntax ?? .cs)
      case .library(let id):
        // Libraries are always in the syntax of LispKit
        return (self.libraries.first { $0.id == id }?.source ?? "", nil)
      default:
        return ("", nil)
    }
  }

  /// The name of a program for the user
  func title(of part: WorkbookBundle.Part) -> String {
    switch part {
      case .program(self.initializer.id):
        return String(localized: "Workbook Initializer")
      case .program(let id):
        return self.programs.first { $0.id == id }?.name ?? ""
      case .sheetInitializer(let id):
        return String(localized: "Initializer of \(self[sheet: id]?.name ?? "")")
      case .library(let id):
        // The name is part of the source: (define-library (my library) …
        let source = self.libraries.first { $0.id == id }?.source ?? ""
        let name = source.split(separator: "(", maxSplits: 2).dropFirst().first?
          .prefix { $0 != ")" }
        return String(localized: "Library (\(name.map { String($0) } ?? ""))")
      default:
        return part.title
    }
  }
}

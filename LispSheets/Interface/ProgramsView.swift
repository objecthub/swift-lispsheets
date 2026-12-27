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

///
/// Edits the programs and libraries of a workbook and shows the outcome of the last run
///
struct ProgramsView: View {
  let model: WorkbookModel
  let draft: ProgramDraft
  @FocusState.Binding var focus: WorkbookView.Field?
  let isEditable: Bool
  let close: () -> Void

  #if os(iOS)
  @Environment(\.horizontalSizeClass) private var sizeClass
  #endif
  @State private var part: WorkbookBundle.Part? = nil
  @State private var namesProgram = false
  @State private var programName = ""

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      #if os(iOS)
      // On an iPhone, the programs cover the workbook and its toolbar
      if self.sizeClass == .compact {
        HStack {
          Text("Programs")
            .font(.headline)
          Spacer()
          Button("Done", action: self.close)
        }
      }
      #endif
      HStack {
        Picker("Program", selection: Binding { self.selected } set: { part in
          // The draft can only be left in a damaged program, which cannot be changed
          try? self.draft.commit(to: self.model)
          self.part = part
        }) {
          ForEach(self.parts, id: \.self) { part in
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
            let library = WorkbookLibrary(source: ProgramsView.newLibrary)
            self.model.addLibrary(library)
            self.part = .library(library.id)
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
      if self.model.needsRun {
        Label("Changes take effect when the programs run again.", systemImage: "info.circle")
          .font(.caption)
          .foregroundStyle(.secondary)
      }
      self.outcome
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

  private static let newLibrary = """
    (define-library (my library)
      (export hello)
      (import (lispkit base))
      (begin
        (define (hello) "Hello!")))
    """

  private var parts: [WorkbookBundle.Part] {
    let workbook = self.model.workbook
    return [.program(workbook.initializer.id)] + workbook.sheets.map { .sheetInitializer($0.id) } +
      workbook.programs.map { .program($0.id) } + workbook.libraries.map { .library($0.id) }
  }

  /// The selected program may have been deleted
  private var selected: WorkbookBundle.Part {
    if let part = self.part, self.parts.contains(part) {
      return part
    }
    return .program(self.model.workbook.initializer.id)
  }

  // MARK: - Outcome

  /// Errors with the name of the program
  private var errors: [String] {
    let outcome = self.model.outcome
    var errors: [String] = []
    if let error = outcome.initializer?.error {
      errors.append(error)
    }
    for part in self.parts {
      switch part {
        case .sheetInitializer(let id):
          if let error = outcome.sheets[id]?.error {
            errors.append(self.model.workbook.title(of: part) + ": " + error)
          }
        case .library(let id):
          if let error = outcome.libraries[id] {
            errors.append(self.model.workbook.title(of: part) + ": " + error)
          }
        default:
          break
      }
    }
    return errors
  }

  @ViewBuilder
  private var outcome: some View {
    let errors = self.errors
    let value = self.model.evaluation?.value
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

///
/// Edits the source of a program. The document gets the changes when the user pauses typing.
///
private struct ProgramEditor: View {
  let model: WorkbookModel
  let draft: ProgramDraft
  let part: WorkbookBundle.Part
  @FocusState.Binding var focus: WorkbookView.Field?
  let isEditable: Bool

  @State private var error: String? = nil

  var body: some View {
    let program = self.program
    VStack(alignment: .leading, spacing: 8) {
      if let syntax = program.syntax {
        Picker("Syntax", selection: Binding { syntax } set: { self.commit(syntax: $0) }) {
          Text(verbatim: "CS").tag(CSSyntax.cs)
          Text(verbatim: "LispKit").tag(CSSyntax.lispkit)
        }
        .pickerStyle(.segmented)
        .disabled(!self.isEditable)
      }
      TextEditor(text: Binding { self.draft.source(of: self.part) ?? program.source } set: { text in
        if text != self.draft.source(of: self.part) ?? program.source {
          self.draft.set(text, of: self.part)
        }
      })
      .font(.body.monospaced())
      .autocorrectionDisabled()
      #if os(iOS)
      .textInputAutocapitalization(.never)
      // This keyboard types no typographic quotes
      .keyboardType(.asciiCapable)
      #endif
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

  /// The source, and the syntax if it can be chosen
  private var program: (source: String, syntax: CSSyntax?) {
    let workbook = self.model.workbook
    switch self.part {
      case .program(let id):
        let program = ([workbook.initializer] + workbook.programs).first { $0.id == id }
        return (program?.source ?? "", program?.syntax ?? .cs)
      case .sheetInitializer(let id):
        let program = workbook[sheet: id]?.initializer
        return (program?.source ?? "", program?.syntax ?? .cs)
      case .library(let id):
        // Libraries are always in the syntax of LispKit
        return (workbook.libraries.first { $0.id == id }?.source ?? "", nil)
      default:
        return ("", nil)
    }
  }

  private func commit(syntax: CSSyntax? = nil) {
    do {
      try self.draft.commit(to: self.model)
      if let syntax {
        try self.model.setSource(self.program.source, syntax: syntax, of: self.part)
      }
      self.error = nil
    } catch {
      self.error = error.localizedDescription
    }
  }
}

extension Workbook {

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
        let name = source.split(separator: "(", maxSplits: 2).last?.prefix { $0 != ")" }
        return String(localized: "Library (\(name.map { String($0) } ?? ""))")
      default:
        return part.title
    }
  }
}

//
//  TableDialogs.swift
//  LispSheets
//

import SwiftUI

///
/// Asks the user what happens to the unsaved changes of tables before an action that would lose them
/// or make it impossible to save them. Saving a table also asks if its file is newer than the changes.
///
/// `WorkbookModel.tableDialogs` is the only one of a workbook. The modifier `tableDialogs` shows the
/// questions.
///
@Observable
final class TableDialogs {

  /// An action that waits for an answer of the user
  struct Question {
    /// The modified tables
    let tables: [TableID]
    /// What the user wants to do, as the title of the dialog, e.g. “Lock the file?”
    let title: LocalizedStringKey
    /// Performed after the tables were saved or their changes were discarded
    let action: () throws -> Void
  }

  /// Should the changes of tables be saved or discarded?
  private(set) var question: Question? = nil

  /// Should a table replace the newer content of its file? `tables` starts with this table.
  private(set) var conflict: Question? = nil

  var error: String? = nil

  /// Performs an action right away, or after the user has decided about the unsaved changes of
  /// `tables`.
  func perform(_ title: LocalizedStringKey,
               _ tables: [TableID],
               _ action: @escaping () throws -> Void) {
    if tables.isEmpty {
      self.attempt(action)
    } else {
      self.question = Question(tables: tables, title: title, action: action)
    }
  }

  /// Saves a table, or asks first if its file has newer content.
  func save(_ id: TableID, _ model: WorkbookModel) {
    self.save(Question(tables: [id], title: "", action: {}), model)
  }

  func save(_ question: Question, _ model: WorkbookModel, replacesNewer: Bool = false) {
    var question = question
    var replacesNewer = replacesNewer
    while let id = question.tables.first {
      do {
        try model.saveTable(id, replacesNewer: replacesNewer)
      } catch WorkbookModel.ModelError.newerFile {
        self.conflict = question
        return
      } catch {
        self.error = error.localizedDescription
        return
      }
      replacesNewer = false
      question = Question(tables: Array(question.tables.dropFirst()), title: question.title,
                          action: question.action)
    }
    self.attempt(question.action)
  }

  func discard(_ question: Question, _ model: WorkbookModel) {
    for id in question.tables {
      model.discardChanges(ofTable: id)
    }
    self.attempt(question.action)
  }

  /// Discards the changes of the first table only, whose file is newer, and goes on with the others.
  func discardFirst(_ question: Question, _ model: WorkbookModel) {
    if let id = question.tables.first {
      model.discardChanges(ofTable: id)
    }
    self.save(Question(tables: Array(question.tables.dropFirst()), title: question.title,
                       action: question.action), model)
  }

  fileprivate func close() {
    self.question = nil
  }

  fileprivate func closeConflict() {
    self.conflict = nil
  }

  private func attempt(_ action: () throws -> Void) {
    do {
      try action()
    } catch {
      self.error = error.localizedDescription
    }
  }
}

private struct TableDialogsModifier: ViewModifier {
  let model: WorkbookModel
  /// False if another view shows the dialogs now, e.g. a panel in front of this one
  let isActive: Bool

  private var dialogs: TableDialogs {
    return self.model.tableDialogs
  }

  func body(content: Content) -> some View {
    content
      .background {
        // A view can only have one alert
        Color.clear
          .alert(self.dialogs.question?.title ?? "", isPresented: Binding {
            self.isActive && self.dialogs.question != nil
          } set: { _ in
            self.dialogs.close()
          }, presenting: self.dialogs.question) { question in
            Button("Save Changes") {
              self.later { $0.save(question, self.model) }
            }
            .keyboardShortcut(.defaultAction)
            Button("Discard Changes", role: .destructive) {
              self.later { $0.discard(question, self.model) }
            }
            Button("Cancel", role: .cancel) {}
          } message: { question in
            let names = question.tables.map { self.model.fullName(ofTable: $0) }
            if names.count == 1 {
              Text("The table \(names[0]) has changes that are not saved in its file.")
            } else {
              Text("""
                These tables have changes that are not saved in their files: \
                \(names.formatted(.list(type: .and))).
                """)
            }
          }
      }
      .background {
        Color.clear
          .alert("Replace the newer file?", isPresented: Binding {
            self.isActive && self.dialogs.conflict != nil
          } set: { _ in
            self.dialogs.closeConflict()
          }, presenting: self.dialogs.conflict) { question in
            Button("Replace File", role: .destructive) {
              self.later { $0.save(question, self.model, replacesNewer: true) }
            }
            Button("Discard My Changes", role: .destructive) {
              self.later { $0.discardFirst(question, self.model) }
            }
            Button("Cancel", role: .cancel) {}
          } message: { question in
            let name = question.tables.first.map { self.model.fullName(ofTable: $0) } ?? ""
            Text("""
              The file of the table \(name) was changed or deleted after you have started to edit the \
              table, for example by a program. If you replace the file, it gets the rows that you see, \
              and its newer content is lost.
              """)
          }
      }
      .background {
        Color.clear
          .alert("The table could not be changed.", isPresented: Binding {
            self.isActive && self.dialogs.error != nil
          } set: { _ in
            self.dialogs.error = nil
          }) {
            Button("OK") {}
          } message: {
            Text(verbatim: self.dialogs.error ?? "")
          }
      }
  }

  /// Performs an answer after the dialog was closed, since it can open another one.
  private func later(_ action: @escaping (TableDialogs) -> Void) {
    Task {
      action(self.dialogs)
    }
  }
}

extension View {
  func tableDialogs(_ model: WorkbookModel, isActive: Bool = true) -> some View {
    return self.modifier(TableDialogsModifier(model: model, isActive: isActive))
  }
}

//
//  ContentView.swift
//  LispSheets
//

import SwiftUI

///
/// A placeholder for the workbook view: evaluates Scheme expressions, which shows that the
/// interpreter runs on every platform.
///
struct ContentView: View {
  @State private var model: WorkbookModel? = nil
  @State private var source = "(map (lambda (x) (* x x)) '(1 2 3))"
  @State private var loadError: String? = nil

  var body: some View {
    NavigationStack {
      Form {
        Section("Scheme") {
          TextField("Expression", text: self.$source, axis: .vertical)
            .font(.body.monospaced())
            .autocorrectionDisabled()
            #if os(iOS)
            .textInputAutocapitalization(.never)
            #endif
          Button("Evaluate") {
            self.evaluate()
          }
          .keyboardShortcut(.return, modifiers: .command)
          .disabled(self.model == nil || self.isEvaluating)
          if self.isEvaluating {
            Button("Stop", role: .destructive) {
              self.model?.stop()
            }
            .keyboardShortcut(".", modifiers: .command)
            .disabled(self.model?.isStopping == true)
          }
        }
        if let error = self.loadError ?? self.model?.evaluation?.error {
          Section("Error") {
            Text(error)
              .foregroundStyle(.red)
          }
        }
        if let output = self.model?.console, !output.isEmpty {
          Section("Output") {
            Text(output)
              .font(.body.monospaced())
          }
        }
        if let value = self.model?.evaluation?.value {
          Section("Value") {
            Text(value)
              .font(.body.monospaced())
              .textSelection(.enabled)
          }
        }
      }
      .formStyle(.grouped)
      .navigationTitle("LispSheets")
    }
    .task {
      guard self.model == nil else {
        return
      }
      do {
        self.model = WorkbookModel(engine: try SchemeEngine())
        self.evaluate()
      } catch {
        self.loadError = "\(error)"
      }
    }
  }

  private var isEvaluating: Bool {
    return self.model.map { $0.activity != .idle } ?? false
  }

  private func evaluate() {
    guard let model = self.model else {
      return
    }
    model.script = self.source
    Task {
      do {
        try await model.runScript()
      } catch {
        self.loadError = error.localizedDescription
      }
    }
  }
}

#Preview {
  ContentView()
}

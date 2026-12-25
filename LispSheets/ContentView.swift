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
  @State private var engine: SchemeEngine? = nil
  @State private var source = "(map (lambda (x) (* x x)) '(1 2 3))"
  @State private var evaluation: SchemeEngine.Evaluation? = nil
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
            self.evaluation = self.engine?.evaluate(self.source)
          }
          .keyboardShortcut(.return, modifiers: .command)
          .disabled(self.engine == nil)
        }
        if let error = self.loadError ?? self.evaluation?.error {
          Section("Error") {
            Text(error)
              .foregroundStyle(.red)
          }
        }
        if let output = self.evaluation?.output, !output.isEmpty {
          Section("Output") {
            Text(output)
              .font(.body.monospaced())
          }
        }
        if let value = self.evaluation?.value {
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
      guard self.engine == nil else {
        return
      }
      do {
        let engine = try SchemeEngine()
        self.engine = engine
        self.evaluation = engine.evaluate(self.source)
      } catch {
        self.loadError = "\(error)"
      }
    }
  }
}

#Preview {
  ContentView()
}

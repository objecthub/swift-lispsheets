//
//  LispSheetsApp.swift
//  LispSheets
//

import SwiftUI

@main
struct LispSheetsApp: App {

  init() {
    #if os(macOS)
    // Typographic quotes and dashes would break programs and formulas
    for key in ["NSAutomaticQuoteSubstitutionEnabled", "NSAutomaticDashSubstitutionEnabled",
                "NSAutomaticPeriodSubstitutionEnabled", "NSAutomaticTextReplacementEnabled"] {
      UserDefaults.standard.set(false, forKey: key)
    }
    #endif
  }

  var body: some Scene {
    DocumentGroup { document in
      DocumentView(document: document)
    } makeDocument: { _, _ in
      WorkbookDocument()
    }
    #if os(macOS)
    .defaultSize(width: 1280, height: 760)
    #endif
    .commands {
      ClipboardCommands()
      FindCommands()
      InsertCommands()
      FormatCommands()
      #if os(macOS)
      WorkbookCommands()
      #endif
    }
  }
}

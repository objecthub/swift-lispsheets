//
//  LispSheetsApp.swift
//  LispSheets
//

import SwiftUI

@main
struct LispSheetsApp: App {
  var body: some Scene {
    WindowGroup {
      ContentView()
    }
    #if os(macOS)
    .defaultSize(width: 900, height: 600)
    #endif
  }
}

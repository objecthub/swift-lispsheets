//
//  CellEditingTests.swift
//  LispSheetsTests
//

import CoreGraphics
import Foundation
import Testing
@testable import LispSheets

/// Tests of the state while the user types into a cell
@MainActor
struct CellEditingTests {
  private let first = CellInput.Target(sheet: SheetID(), position: CellPosition(column: 1, row: 2))
  private let second = CellInput.Target(sheet: SheetID(), position: CellPosition(column: 0, row: 0))

  @Test func draftStaysWithItsCell() {
    let input = CellInput()
    input.type("1", into: self.first)
    input.error = "Wrong"
    input.type("12", into: self.second)
    #expect(input.draft == "12")
    #expect(input.target == self.first)
    #expect(input.error == nil)
    input.reset()
    #expect(input.draft == nil)
    #expect(input.target == nil)
    input.type("2", into: self.second)
    #expect(input.target == self.second)
  }

  @Test func straightensQuotesInFormulas() {
    let input = CellInput()
    input.type("=f(\u{201C}a\u{201D})", into: self.first)
    #expect(input.draft == "=f(\"a\")")
  }

  @Test(arguments: [("12", true), ("Text", true), ("", true), ("=A1", false), ("@=A1", false),
                    ("@(1 2)", false)])
  func arrowsEndInputThatReplaces(_ text: String, _ expected: Bool) {
    let input = CellInput()
    input.type(text, into: self.first)
    #expect(!input.arrowsEndInput)
    input.isReplacing = true
    #expect(input.arrowsEndInput == expected)
    input.reset()
    #expect(!input.arrowsEndInput)
  }
}

/// Tests of the size of the text field on top of a cell
struct CellEditorLayoutTests {
  private let cell = CGSize(width: 80, height: 24)

  /// Measures a text in one line of the given length and the height 16. It can break anywhere.
  private func layout(_ length: CGFloat,
                      room: CGSize = CGSize(width: 300, height: 200),
                      wraps: Bool = false,
                      _ alignment: CellStyle.VerticalAlignment? = nil) -> CellEditorLayout {
    return CellEditorLayout(cell: self.cell, room: room, wraps: wraps,
                            alignment: alignment) { width in
      let lines = max(1, (length / width).rounded(.up))
      return CGSize(width: min(length, width), height: 16 * lines)
    }
  }

  @Test func shortTextFitsIntoCell() {
    #expect(self.layout(20).size == self.cell)
  }

  @Test func growsToTheRight() {
    let layout = self.layout(150)
    #expect(layout.size == CGSize(width: 150 + 2 * CellText.padding + CellEditorLayout.slack,
                                  height: 24))
  }

  @Test func growsDownwardsAtTheEdge() {
    let layout = self.layout(700)
    #expect(layout.size == CGSize(width: 300, height: 48))
    #expect(layout.inset == 0)
  }

  @Test func growsDownwardsWithWrapping() {
    #expect(self.layout(150, wraps: true).size == CGSize(width: 80, height: 48))
  }

  @Test func isNotSmallerThanTheCell() {
    // The cell is only partly visible
    #expect(self.layout(500, room: CGSize(width: 30, height: 10)).size == self.cell)
  }

  @Test func alignsVertically() {
    #expect(self.layout(20).inset == 4)
    #expect(self.layout(20, .top).inset == 0)
    #expect(self.layout(20, .bottom).inset == 8)
  }
}

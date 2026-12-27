//
//  SheetSnapshotTests.swift
//  LispSheetsTests
//

import Foundation
import Testing
@testable import LispSheets

/// Tests of what the views get of a sheet
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct SheetSnapshotTests {

  @Test func snapshotsDifferAfterChanges() async throws {
    var workbook = Workbook()
    workbook.sheets = [WorkbookSheet(name: "A"), WorkbookSheet(name: "B")]
    let id = workbook.sheets[0].id
    let defaults = try #require(UserDefaults(suiteName: "test." + UUID().uuidString))
    let trust = CodeTrust(defaults: defaults)
    let model = WorkbookModel(workbook, codeTrust: trust)
    await model.waitUntilIdle()
    let first = try #require(model.snapshot(ofSheet: id))
    #expect(first == model.snapshot(ofSheet: id))
    #expect(first != model.snapshot(ofSheet: workbook.sheets[1].id))
    #expect(first.name == "A" && first.cells.isEmpty)

    let pos = CellPosition(column: 0, row: 0)
    try model.setCell("1", at: pos, sheet: id)
    let edited = try #require(model.snapshot(ofSheet: id))
    #expect(edited != first && edited.cells[pos] != nil)
    try model.setColumnWidths([0: 50], ofSheet: id)
    #expect(model.snapshot(ofSheet: id) != edited)

    // A file that was read again has the same sheets
    let other = WorkbookModel(workbook, codeTrust: trust)
    await other.waitUntilIdle()
    #expect(other.version == first.version)
    #expect(other.snapshot(ofSheet: id) != first)
    #expect(model.snapshot(ofSheet: SheetID()) == nil)
  }
}

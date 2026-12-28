//
//  WorkbookNavigationTests.swift
//  LispSheetsTests
//

import LispKitCS
import Testing
@testable import LispSheets

struct WorkbookNavigationTests {

  private let first = WorkbookSheet(name: "First")
  private let second = WorkbookSheet(name: "Second")
  private let program = WorkbookProgram(name: "program")

  private var workbook: Workbook {
    var workbook = Workbook()
    workbook.sheets = [self.first, self.second]
    workbook.programs = [self.program]
    return workbook
  }

  @Test func goesBackAndForward() {
    let workbook = self.workbook
    let sheet = WorkbookItem.sheet(self.first.id)
    let program = WorkbookItem.code(.program(self.program.id))
    var navigation = WorkbookNavigation()
    #expect(!navigation.canGoBack(from: sheet, in: workbook))
    navigation.open(program, from: sheet)
    #expect(navigation.item == program && navigation.sheet == nil)
    navigation.open(.sheet(self.second.id), from: program)
    #expect(navigation.sheet == self.second.id)
    navigation.goBack(from: navigation.item, in: workbook)
    #expect(navigation.item == program && navigation.sheet == self.second.id)
    navigation.goBack(from: navigation.item, in: workbook)
    #expect(navigation.item == sheet && navigation.sheet == self.first.id)
    #expect(!navigation.canGoBack(from: navigation.item, in: workbook))
    navigation.goForward(from: navigation.item, in: workbook)
    #expect(navigation.item == program)
    #expect(navigation.canGoForward(from: navigation.item, in: workbook))
    // Something new replaces what was ahead
    navigation.open(.code(.sheetInitializer(self.first.id)), from: navigation.item)
    #expect(!navigation.canGoForward(from: navigation.item, in: workbook))
  }

  /// Commands and expressions run in the sheet whose initializer or table is visible.
  @Test func followsTheSheetOfTheItem() {
    var navigation = WorkbookNavigation()
    navigation.open(.code(.sheetInitializer(self.second.id)), from: .sheet(self.first.id))
    #expect(navigation.sheet == self.second.id)
    navigation.open(.table(TableID(), self.first.id), from: navigation.item)
    #expect(navigation.sheet == self.first.id)
    navigation.open(.code(.program(self.program.id)), from: navigation.item)
    #expect(navigation.sheet == self.first.id)
  }

  @Test func openingTheVisibleItemIsNotRemembered() {
    let sheet = WorkbookItem.sheet(self.first.id)
    var navigation = WorkbookNavigation()
    navigation.open(sheet, from: sheet)
    #expect(navigation.item == sheet)
    #expect(!navigation.canGoBack(from: sheet, in: self.workbook))
  }

  @Test func leavesOutDeletedItems() {
    var workbook = self.workbook
    let sheet = WorkbookItem.sheet(self.first.id)
    let program = WorkbookItem.code(.program(self.program.id))
    var navigation = WorkbookNavigation()
    navigation.open(program, from: sheet)
    navigation.open(.sheet(self.second.id), from: program)
    workbook.programs = []
    #expect(!workbook.contains(program))
    navigation.goBack(from: navigation.item, in: workbook)
    #expect(navigation.item == sheet)
    workbook.sheets = [self.first]
    #expect(!navigation.canGoForward(from: navigation.item, in: workbook))
  }

  @Test func knowsWhatAWorkbookContains() {
    var workbook = self.workbook
    let table = TableDefinition(name: "Table", source: .program("", syntax: .cs))
    workbook.sheets[0].tables = [table]
    #expect(workbook.contains(.table(table.id, self.first.id)))
    #expect(!workbook.contains(.table(table.id, self.second.id)))
    #expect(workbook.contains(.code(.program(workbook.initializer.id))))
    #expect(workbook.contains(.code(.sheetInitializer(self.second.id))))
    #expect(!workbook.contains(.code(.manifest)))
    workbook.assets.set(AssetCatalog.Entry(name: "Data/Notes.txt"))
    #expect(workbook.contains(.asset(AssetCatalog.key("Data/Notes.txt"))))
    #expect(!workbook.contains(.asset(AssetCatalog.key("Data"))))
  }
}

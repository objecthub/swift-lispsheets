//
//  ImageTests.swift
//  LispSheetsTests
//

import CoreGraphics
import Foundation
import ImageIO
import LispKitCS
import Testing
import UniformTypeIdentifiers
@testable import LispSheets

/// Tests of cells that show images, and of copying and pasting images
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct ImageTests {

  private let undoManager = UndoManager()

  private func position(_ name: String) throws -> CellPosition {
    return try #require(CellPosition(name))
  }

  private func area(_ column: Int, _ row: Int) -> StyleArea {
    return StyleArea(columns: column...column, rows: row...row)
  }

  /// Returns an image whose upper half has the given shade of gray and whose lower half is black.
  private func makeImage(_ gray: CGFloat = 1,
                         width: Int = 40,
                         height: Int = 20,
                         type: UTType = .png,
                         name: String? = nil) throws -> ImageFile {
    let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
    let context = try #require(CGContext(data: nil, width: width, height: height,
                                         bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    context.setFillColor(red: gray, green: gray, blue: gray, alpha: 1)
    context.fill(CGRect(x: 0, y: height / 2, width: width, height: height - height / 2))
    let data = NSMutableData()
    let destination = try #require(CGImageDestinationCreateWithData(
      data, type.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
    #expect(CGImageDestinationFinalize(destination))
    return try #require(ImageFile(data as Data, name: name))
  }

  /// Returns the red component and alpha of a pixel, counted from the upper left corner.
  private func pixel(_ image: CGImage, _ x: Int, _ y: Int) throws -> (red: UInt8, alpha: UInt8) {
    let data = try #require(image.dataProvider?.data as Data?)
    let offset = y * image.bytesPerRow + x * 4
    return (data[offset], data[offset + 3])
  }

  private func makeModel(_ cells: [String: String] = [:],
                         initializer: String = "") async throws -> WorkbookModel {
    var workbook = Workbook()
    var sheet = WorkbookSheet(name: "Data")
    sheet.initializer.syntax = .lispkit
    sheet.initializer.source = initializer
    for (pos, input) in cells {
      sheet.cells[try self.position(pos)] = Cell(try CellContent(input: input))
    }
    workbook.sheets = [sheet]
    let defaults = try #require(UserDefaults(suiteName: "test." + UUID().uuidString))
    let model = WorkbookModel(workbook, codeTrust: CodeTrust(defaults: defaults))
    model.undoManager = self.undoManager
    await model.waitUntilIdle()
    return model
  }

  private func paste(_ images: ImageFile..., to pos: String, _ model: WorkbookModel) async throws {
    let pos = try self.position(pos)
    try await model.paste(images: images, into: self.area(pos.column, pos.row),
                          ofSheet: model.workbook.sheets[0].id)
    await model.waitUntilIdle()
  }

  private func input(_ name: String, _ model: WorkbookModel) throws -> String? {
    return model.workbook.sheets[0].cells[try self.position(name)]?.content?.input
  }

  private func state(_ name: String, _ model: WorkbookModel) throws -> CellState? {
    return model.state(of: try self.position(name), sheet: model.workbook.sheets[0].id)
  }

  // MARK: - Files and references

  @Test func filesGetNames() throws {
    #expect(try self.makeImage().name == "Image.png")
    #expect(try self.makeImage(name: "Logo.PNG").name == "Logo.PNG")
    #expect(try self.makeImage(type: .jpeg, name: "Photo").name == "Photo.jpeg")
    #expect(try self.makeImage(name: ".hidden").name == "Image.png")
    #expect(ImageFile(Data("abc".utf8), name: "a.png") == nil)
    let png = try #require(try self.makeImage(type: .tiff, name: "Scan.tiff").png)
    #expect(png.type == .png)
    #expect(png.name == "Scan.png")
  }

  @Test func findsReferencesToAssets() throws {
    let name = "a \"b\" \\ c.png"
    let formula = AssetReference.formula(forImage: name)
    #expect(AssetReference.image(of: formula) == name)
    #expect(AssetReference.names(in: formula) == [name])
    let cs = try CellContent(input: "=list(image-asset(\"a.png\"), read-asset( \"b.txt\"))")
    #expect(AssetReference.names(in: cs) == ["a.png", "b.txt"])
    #expect(AssetReference.image(of: cs) == nil)
    let lispkit = try #require(try CellContent(input: "@=(image-asset \"A.png\")"))
    #expect(AssetReference.image(of: lispkit) == "A.png")
    let renamed = AssetReference.renaming(["a.png": "a2.png"], in: lispkit)
    #expect(renamed.input == "@=(image-asset \"a2.png\")")
    #expect(AssetReference.names(in: .value(CellValue("image-asset(\"a.png\")"))) == [])
  }

  @Test(arguments: ["=image-asset(\"a.png\", 200)", "=image-asset( \"a.png\" , 200.5, .5 )",
                    "=image-asset(\"a.png\", false, 80)", "=image-asset(\"a.png\", $B$1, Data.C2)",
                    "=image-asset(\"a.png\", `My Data`.B1)",
                    "@=(image-asset \"a.png\" #f 80)",
                    "@=(image-asset \"a.png\" |My Data.B1| 200)"])
  func findsImagesWithLimits(_ input: String) throws {
    let content = try #require(try CellContent(input: input))
    #expect(AssetReference.image(of: content) == "a.png")
    #expect(AssetReference.renaming(["a.png": "b.png"], in: content).input ==
              input.replacing("a.png", with: "b.png"))
  }

  @Test(arguments: ["=image-asset(\"a.png\" & B1)", "=image-asset(\"a.png\", 200) & \"x\"",
                    "=image-asset(\"a.png\", f(B1))", "=image-asset(\"a.png\", 1, 2, 3)",
                    "@=(image-asset \"a.png\" (f 1))", "=read-asset(\"a.png\", 200)"])
  func otherFormulasAreNoImages(_ input: String) throws {
    #expect(AssetReference.image(of: try CellContent(input: input)) == nil)
  }

  // MARK: - Showing images

  @Test func cellsShowImages() async throws {
    let model = try await self.makeModel(["B1": "=A1", "B2": "=image-asset(\"none.png\")"])
    try await self.paste(try self.makeImage(), to: "A1", model)
    let state = try #require(try self.state("A1", model))
    #expect(state.text.isEmpty && state.error == nil && !state.isPending)
    let image = try #require(state.image)
    #expect(image.size == CGSize(width: 40, height: 20))
    // It is not upside down
    #expect(try self.pixel(image.image, 20, 2).red > 250)
    #expect(try self.pixel(image.image, 20, 17).red < 5)
    #expect(image.size(fitting: CGSize(width: 20, height: 100)) == CGSize(width: 20, height: 10))
    #expect(image.size(fitting: CGSize(width: 200, height: 100)) == image.size)
    #expect(try self.state("B1", model)?.image?.size == image.size)
    #expect(try self.state("B2", model)?.error != nil)
    let text = CellText(state, style: CellStyle(), locale: nil)
    #expect(text.width == 44)
    #expect(text.height(inWidth: 24) == 14)
  }

  @Test func scalesLargeImagesDown() async throws {
    let model = try await self.makeModel()
    try await self.paste(try self.makeImage(width: 5000, height: 100), to: "A1", model)
    let image = try #require(try self.state("A1", model)?.image)
    #expect(image.image.width == 2048)
    #expect(image.size.width == 5000)
  }

  @Test func cellsShowDrawings() async throws {
    let model = try await self.makeModel(["A1": "@=picture", "A2": "@=(make-drawing)"],
                                         initializer: """
      (import (lispkit draw))
      (define picture (make-drawing))
      (with-drawing picture (set-fill-color white) (fill-rect (rect 10 20 30 40)))
      """)
    #expect(model.outcome.sheets.values.compactMap(\.error) == [])
    let state = try #require(try self.state("A1", model))
    #expect(state.error == nil)
    let image = try #require(state.image)
    // The space at the left and above belongs to the drawing
    #expect(image.size == CGSize(width: 40, height: 60))
    #expect(image.image.width == 80)
    #expect(try self.pixel(image.image, 40, 30).alpha == 0)
    #expect(try self.pixel(image.image, 40, 100).alpha == 255)
    #expect(try self.state("A2", model)?.image == nil)
  }

  @Test func limitsSizes() async throws {
    let model = try await self.makeModel([
      "A2": "=image-asset(\"Image.png\", 20)",
      "A3": "=image-asset(\"Image.png\", 30, 5)",
      "A4": "=image-asset(\"Image.png\", false, 5.0)",
      "A5": "@=(image-asset \"Image.png\" #f #f)",
      "A6": "=image-asset(\"Image.png\", 400, 300)",
      "A7": "=image-asset(\"Image.png\", 100, 10)"
    ])
    try await self.paste(try self.makeImage(), to: "A1", model)
    for (name, width) in ["A1": 40.0, "A2": 20, "A3": 10, "A4": 10, "A5": 40, "A6": 40, "A7": 20] {
      let image = try #require(try self.state(name, model)?.image)
      #expect(image.size == CGSize(width: width, height: width / 2), "\(name)")
      // No pixels are lost
      #expect(image.image.width == 40 && image.image.height == 20, "\(name)")
      #expect(try self.pixel(image.image, 20, 2).red > 250)
    }
  }

  @Test(arguments: ["0", "-1", "\"20\"", "0.0 / 0.0", "true", "C9", "20, 0"])
  func limitsMustBePositive(_ limits: String) async throws {
    let model = try await self.makeModel(["B1": "=image-asset(\"Image.png\", \(limits))"])
    try await self.paste(try self.makeImage(), to: "A1", model)
    #expect(try self.state("B1", model)?.image == nil)
    #expect(try self.state("B1", model)?.error != nil)
  }

  @Test func limitsFollowOtherCells() async throws {
    let model = try await self.makeModel(["B1": "100",
                                          "C3": "=image-asset(\"Image.png\", B1, B1)"])
    let sheet = model.workbook.sheets[0]
    try await self.paste(try self.makeImage(width: 90, height: 90), to: "A1", model)
    func height() -> Double {
      return model.rowHeights.geometry(of: model.snapshot(ofSheet: sheet.id)!,
                                       states: model.states[sheet.id] ?? [:],
                                       settings: model.workbook.settings).rows.size(of: 2)
    }
    #expect(try self.state("C3", model)?.image?.size == CGSize(width: 90, height: 90))
    #expect(height() == 94)
    try model.setCell("60", at: try self.position("B1"), sheet: sheet.id)
    await model.waitUntilIdle()
    #expect(try self.state("C3", model)?.image?.size == CGSize(width: 60, height: 60))
    #expect(height() == 64)
  }

  // MARK: - Pasting

  @Test func pastingAddsAssets() async throws {
    let model = try await self.makeModel(["A1": "1"])
    let original = model.workbook
    let image = try self.makeImage()
    try await self.paste(image, to: "A1", model)
    #expect(try self.input("A1", model) == "=image-asset(\"Image.png\")")
    #expect(model.workbook.assets.entries.map(\.name) == ["Image.png"])
    #expect(Array(model.newAssets.values) == [image.data])
    self.undoManager.undo()
    await model.waitUntilIdle()
    #expect(model.workbook == original)
    #expect(model.newAssets.isEmpty)
    #expect(!self.undoManager.canUndo)
    self.undoManager.redo()
    await model.waitUntilIdle()
    #expect(try self.state("A1", model)?.image != nil)
    // The same image is not stored again, but another one is
    try await self.paste(image, try self.makeImage(0.5), to: "B1", model)
    #expect(try self.input("B1", model) == "=image-asset(\"Image.png\")")
    #expect(try self.input("B2", model) == "=image-asset(\"Image2.png\")")
    #expect(model.workbook.assets.entries.count == 2)
    // Clearing a cell keeps the asset
    try model.clearCells(ofSheet: model.workbook.sheets[0].id) { _ in true }
    #expect(model.workbook.assets.entries.count == 2)
  }

  @Test func formulasFollowTheirAssets() async throws {
    let formula = "=image-asset(\"Logo.png\")"
    let model = try await self.makeModel(["A1": formula, "B1": "=list(image-asset(\"logo.png\"))"])
    #expect(try self.state("A1", model)?.error != nil)
    #expect(try self.state("B1", model)?.error != nil)
    // The formula in the cell stays the same
    try await self.paste(try self.makeImage(name: "Logo.png"), to: "A1", model)
    #expect(try self.input("A1", model) == formula)
    #expect(try self.state("A1", model)?.image != nil)
    #expect(try self.state("B1", model)?.error == nil)
    self.undoManager.undo()
    await model.waitUntilIdle()
    #expect(try self.state("A1", model)?.error != nil)
    #expect(try self.state("B1", model)?.error != nil)
  }

  @Test func imagesAreNeitherValuesNorFormatting() async throws {
    let model = try await self.makeModel()
    let id = model.workbook.sheets[0].id
    let image = try self.makeImage()
    await #expect(throws: WorkbookModel.ModelError.imageIsNoValue) {
      try await model.paste(images: [image], .values, into: self.area(0, 0), ofSheet: id)
    }
    await #expect(throws: WorkbookModel.ModelError.noFormatting) {
      try await model.paste(images: [image], .formatting, into: self.area(0, 0), ofSheet: id)
    }
    try await self.paste(image, to: "A1", model)
    let clip = try model.copyCells(in: self.area(0, 0), ofSheet: id)
    await #expect(throws: WorkbookModel.ModelError.noResult(try self.position("A1"))) {
      try await model.paste(clip, .values, into: self.area(1, 1), ofSheet: id)
    }
  }

  // MARK: - Copying

  @Test func otherWorkbooksGetTheAssets() async throws {
    let model = try await self.makeModel()
    let image = try self.makeImage(name: "Logo.png")
    try await self.paste(image, to: "A1", model)
    let copied = try model.copyCells(in: self.area(0, 0), ofSheet: model.workbook.sheets[0].id)
    #expect(copied.assets == ["Logo.png": image.data])
    let clip = try CellClip(encoded: try copied.encoded())
    #expect(clip.assets == copied.assets)

    let other = try await self.makeModel()
    let id = other.workbook.sheets[0].id
    // This name is used for something else
    try await self.paste(try self.makeImage(0.5, name: "logo.png"), to: "A1", other)
    try await other.paste(clip, .formatting, into: self.area(1, 0), ofSheet: id)
    #expect(other.workbook.assets.entries.count == 1)
    for row in 0...1 {
      try await other.paste(clip, into: self.area(1, row), ofSheet: id)
      await other.waitUntilIdle()
    }
    #expect(try self.input("B1", other) == "=image-asset(\"Logo2.png\")")
    #expect(try self.input("B2", other) == "=image-asset(\"Logo2.png\")")
    #expect(try self.state("B2", other)?.image != nil)
    #expect(other.workbook.assets.entries.count == 2)
  }

  @Test func otherAppsGetTheImage() async throws {
    let model = try await self.makeModel(["C1": "1"])
    let id = model.workbook.sheets[0].id
    let png = try self.makeImage()
    let jpeg = try self.makeImage(0.5, type: .jpeg)
    try await self.paste(png, jpeg, to: "A1", model)
    #expect(model.imageFiles(at: try self.position("A1"), sheet: id) == [png])
    let files = model.imageFiles(at: try self.position("A2"), sheet: id)
    #expect(files.map(\.type) == [.png, .jpeg])
    #expect(files.last?.data == jpeg.data)
    #expect(model.imageFiles(at: try self.position("C1"), sheet: id).isEmpty)
    // Limits do not matter for other apps
    try model.setCell("=image-asset(\"Image.jpeg\", 10)", at: try self.position("D1"), sheet: id)
    await model.waitUntilIdle()
    #expect(try self.state("D1", model)?.image?.size.width == 10)
    #expect(model.imageFiles(at: try self.position("D1"), sheet: id).last?.data == jpeg.data)
  }
}

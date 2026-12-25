//
//  WorkbookBundle.swift
//  LispSheets
//

import Foundation
@preconcurrency import LispKitCS

///
/// The files of a workbook document. This is the only code that knows their layout:
///
///     Sales.lispsheets/
///       workbook.json             what the workbook consists of, settings
///       programs/p-….lcs          the initializer and the other programs (.lcs or .scm)
///       libraries/l-….sld
///       sheets/s-…/
///         sheet.json              name, layout, default styles
///         cells.jsonl             one line per row that has cells
///         styles.json             the distinct styles of the cells, by key
///         tables.json             table definitions
///         initializer.lcs         (.lcs or .scm)
///       assets/                   under the names the user gave them
///       cache/s-….results.jsonl   last shown results; can be deleted at any time
///
/// The bundle is a value: changing a copy does not change the original. A changed bundle
/// reuses the file wrappers of all files whose content is the same, so that the system does
/// not write them again. Files that this version of the app does not know are kept.
///
/// `WorkbookBundle` uses neither the interpreter nor the interface. It reads files only when
/// they are needed, apart from `workbook.json`.
///
nonisolated struct WorkbookBundle {

  /// A part of a workbook that is read and written on its own
  nonisolated enum Part: Hashable, Sendable {
    case manifest
    case program(ProgramID)
    case library(LibraryID)
    /// Name, layout and default styles
    case sheetInfo(SheetID)
    case cells(SheetID)
    /// The styles of the cells. They are always written together with the cells.
    case styles(SheetID)
    case tables(SheetID)
    case sheetInitializer(SheetID)
    case asset(String)
    case results(SheetID)
  }

  /// The document cannot be opened or saved
  nonisolated enum BundleError: LocalizedError, Hashable {
    case notAWorkbook
    case damaged(String)
    case newerFormat(version: Int, generator: String?)
    case missingPart(Part)
    case invalidAssetName(String)

    var errorDescription: String? {
      switch self {
        case .notAWorkbook:
          return "This is not a LispSheets workbook."
        case .damaged(let reason):
          return "The workbook is damaged: \(reason)."
        case .newerFormat(let version, let generator):
          let writer = generator.map { " It was written by \($0)." } ?? ""
          return "This workbook needs a newer version of LispSheets that can read version " +
            "\(version) of the file format." + writer
        case .missingPart(let part):
          return "The workbook has no \(part.title)."
        case .invalidAssetName(let name):
          return "“\(name)” cannot be used as the name of an asset."
      }
    }
  }

  /// A part that could not be read. The rest of the workbook can still be used.
  nonisolated struct BundleProblem: Hashable, Sendable, CustomStringConvertible {

    nonisolated enum Kind: Hashable, Sendable {
      case missing
      case damaged(String)
      /// An asset has a name that does not work on all platforms, or the name of another asset
      case unusableName
      /// Links could lead out of the document
      case symbolicLink
    }

    let part: Part
    let kind: Kind

    var description: String {
      switch self.kind {
        case .missing:
          return "The \(self.part.title) is missing."
        case .damaged(let reason):
          return "The \(self.part.title) cannot be read: \(reason)."
        case .unusableName:
          return "The name of the \(self.part.title) cannot be used."
        case .symbolicLink:
          return "The \(self.part.title) is a link and is ignored."
      }
    }
  }

  /// The regular files by their paths in the bundle. The wrappers are never modified, since
  /// copies of the bundle share them.
  private var files: [String: FileWrapper]

  /// Paths of symbolic links that were ignored
  private var links: [String] = []

  /// The content of `workbook.json`; nil in a new bundle
  private var currentManifest: WorkbookManifest? = nil

  // MARK: - Opening

  /// Creates an empty bundle. It becomes a workbook when all parts are written.
  init() {
    self.files = [:]
  }

  /// Opens a bundle. This reads `workbook.json` only.
  init(_ root: FileWrapper) throws {
    guard root.isDirectory else {
      throw BundleError.notAWorkbook
    }
    self.files = [:]
    self.collect(root, path: "")
    guard self.files[Path.manifest] != nil else {
      throw BundleError.notAWorkbook
    }
    do {
      self.currentManifest = try WorkbookManifest(json: try self.json(at: Path.manifest))
    } catch let error as JSONError {
      throw BundleError.damaged("workbook.json: \(error.message)")
    }
  }

  private mutating func collect(_ directory: FileWrapper, path: String) {
    for (name, wrapper) in directory.fileWrappers ?? [:] {
      if wrapper.isDirectory {
        self.collect(wrapper, path: path + name + "/")
      } else if wrapper.isRegularFile {
        self.files[path + name] = wrapper
      } else {
        self.links.append(path + name)
      }
    }
  }

  // MARK: - Reading

  func manifest() throws -> WorkbookManifest {
    guard let manifest = self.currentManifest else {
      throw BundleError.missingPart(.manifest)
    }
    return manifest
  }

  /// The parts that the bundle has
  var parts: [Part] {
    guard let manifest = self.currentManifest else {
      return []
    }
    var parts: [Part] = [.manifest, .program(manifest.initializer.id)]
    parts += manifest.programs.map { .program($0.id) }
    parts += manifest.libraries.map { .library($0) }
    parts += manifest.sheets.flatMap { Part.all(ofSheet: $0) + [.results($0)] }
    parts += self.assets().catalog.entries.map { .asset($0.name) }
    return parts.filter { self.path(of: $0) != nil }
  }

  /// Returns the content of the file of `part`.
  func data(of part: Part) throws -> Data {
    guard let path = self.path(of: part) else {
      throw BundleError.missingPart(part)
    }
    return try self.data(at: path)
  }

  /// Reads a single sheet. Throws if one of its files is missing or damaged.
  func sheet(_ id: SheetID) throws -> WorkbookSheet {
    var problems: [BundleProblem] = []
    let sheet = self.sheet(id, &problems)
    if let problem = problems.first {
      switch problem.kind {
        case .damaged(let reason):
          throw BundleError.damaged(reason)
        default:
          throw BundleError.missingPart(problem.part)
      }
    }
    return sheet
  }

  /// Returns the cached results of a sheet, or nil if there are none.
  func results(ofSheet id: SheetID) -> SheetResults? {
    return (try? self.data(of: .results(id))).flatMap { try? CellCoding.results(from: $0) }
  }

  /// Reads everything except for the data of the assets. Parts that cannot be read are empty in
  /// the workbook and listed in `problems`; if they are damaged, saving does not touch them.
  func workbook() throws -> (workbook: Workbook, problems: [BundleProblem]) {
    let manifest = try self.manifest()
    var problems: [BundleProblem] = []
    var workbook = Workbook()
    workbook.initializer = self.program(manifest.initializer, &problems)
    workbook.programs = manifest.programs.map { self.program($0, &problems) }
    workbook.libraries = manifest.libraries.map {
      WorkbookLibrary(id: $0, source: self.source(of: .library($0), &problems))
    }
    workbook.sheets = manifest.sheets.map { self.sheet($0, &problems) }
    let assets = self.assets()
    workbook.assets = assets.catalog
    problems += assets.problems
    workbook.settings = manifest.settings
    workbook.unknown = manifest.unknown
    for problem in problems {
      if case .damaged = problem.kind {
        workbook.damagedParts.insert(problem.part)
      }
    }
    return (workbook, problems)
  }

  /// Reads a part with `read`. Returns nil and adds a problem if that fails.
  private func read<T>(_ part: Part,
                       isOptional: Bool = false,
                       _ problems: inout [BundleProblem],
                       _ read: (Data) throws -> T) -> T? {
    guard let path = self.path(of: part) else {
      if !isOptional {
        problems.append(BundleProblem(part: part, kind: .missing))
      }
      return nil
    }
    do {
      return try read(try self.data(at: path))
    } catch {
      problems.append(BundleProblem(part: part, kind: .damaged(error.localizedDescription)))
      return nil
    }
  }

  private func source(of part: Part, _ problems: inout [BundleProblem]) -> String {
    return self.read(part, &problems) { data in
      guard let source = String(validating: data, as: UTF8.self) else {
        throw JSONError("the text is not UTF-8 encoded")
      }
      return source
    } ?? ""
  }

  private func program(_ info: WorkbookManifest.Program,
                       _ problems: inout [BundleProblem]) -> WorkbookProgram {
    return info.program(source: self.source(of: .program(info.id), &problems))
  }

  private func sheet(_ id: SheetID, _ problems: inout [BundleProblem]) -> WorkbookSheet {
    var sheet: WorkbookSheet
    if let info = self.read(.sheetInfo(id), &problems, {
      try WorkbookSheet(id: id, json: try JSONValue(parsing: $0))
    }) {
      sheet = info
    } else {
      sheet = WorkbookSheet(id: id, name: id.name)
      // `populate` must not overwrite the cells
      sheet.isPopulated = true
      if let path = self.path(of: .sheetInitializer(id)), path.hasSuffix(".scm") {
        sheet.initializer.syntax = .lispkit
      }
    }
    let styles = self.read(.styles(id), isOptional: true, &problems) {
      try CellCoding.styles(json: try JSONValue(parsing: $0))
    }
    sheet.cells = self.read(.cells(id), &problems) {
      try CellCoding.cells(from: $0, styles: styles ?? [:])
    } ?? [:]
    sheet.tables = self.read(.tables(id), isOptional: true, &problems) {
      guard let tables = try JSONValue(parsing: $0).array else {
        throw JSONError("tables.json is not an array")
      }
      return try tables.map { try TableDefinition(json: $0) }
    } ?? []
    sheet.initializer.source = self.source(of: .sheetInitializer(id), &problems)
    return sheet
  }

  /// Lists the assets without reading them.
  private func assets() -> (catalog: AssetCatalog, problems: [BundleProblem]) {
    var catalog = AssetCatalog()
    var problems: [BundleProblem] = []
    for path in self.files.keys.sorted() where path.hasPrefix(Path.assets) {
      let name = String(path.dropFirst(Path.assets.count))
      if name.split(separator: "/").last?.hasPrefix(".") ?? true {
        // Files of the system such as `.DS_Store`
        continue
      }
      let original = Path.withoutCollisionMarks(name)
      if original == name && AssetCatalog.isValid(name) && catalog[name] == nil {
        catalog.set(AssetCatalog.Entry(name: name, size: self.size(at: path)))
      } else {
        problems.append(BundleProblem(part: .asset(original), kind: .unusableName))
      }
    }
    for path in self.links.sorted() where path.hasPrefix(Path.assets) {
      problems.append(BundleProblem(part: .asset(String(path.dropFirst(Path.assets.count))),
                                    kind: .symbolicLink))
    }
    return (catalog, problems)
  }

  private func size(at path: String) -> Int? {
    let wrapper = self.files[path]
    let size = wrapper?.fileAttributes[FileAttributeKey.size.rawValue] as? NSNumber
    // Only files that were read from a disk have attributes
    return size?.intValue ?? wrapper?.regularFileContents?.count
  }

  private func data(at path: String) throws -> Data {
    // The content is nil if the file was changed or removed after the document was opened
    guard let data = self.files[path]?.regularFileContents else {
      throw JSONError("the file cannot be read")
    }
    return data
  }

  private func json(at path: String) throws -> JSONValue {
    return try JSONValue(parsing: try self.data(at: path))
  }

  // MARK: - Writing

  /// Writes `parts` as they are in `workbook`. Parts that the workbook does not have any more are
  /// removed. `assets` provides the data of the assets among `parts`.
  ///
  /// The manifest is written whenever it differs, together with all parts of new sheets,
  /// programs and libraries. Damaged parts are left alone. If an error is thrown, the bundle
  /// is unchanged.
  mutating func update(_ parts: Set<Part>,
                       from workbook: Workbook,
                       assets: (any AssetStore)? = nil) throws {
    var copy = self
    var parts = parts
    copy.updateManifest(for: workbook, &parts)
    let isAvailable = { (part: Part) in !workbook.damagedParts.contains(part) }
    var cells: Set<SheetID> = []
    // Removed assets make room for new ones
    for case .asset(let name) in parts where workbook.assets[name] == nil {
      if let path = copy.path(of: .asset(name)) {
        copy.files[path] = nil
      }
    }
    for part in parts where isAvailable(part) {
      switch part {
        case .manifest, .results:
          break
        case .program(let id):
          let programs = [workbook.initializer] + workbook.programs
          if let program = programs.first(where: { $0.id == id }) {
            copy.write(Data(program.source.utf8), to: Path.program(id, program.syntax))
            copy.files[Path.program(id, program.syntax == .cs ? .lispkit : .cs)] = nil
          }
        case .library(let id):
          if let library = workbook.libraries.first(where: { $0.id == id }) {
            copy.write(Data(library.source.utf8), to: Path.library(id))
          }
        case .sheetInfo(let id):
          if let sheet = workbook[sheet: id] {
            copy.write(.object(sheet.json), to: Path.sheet(id) + Path.sheetInfo)
          }
        case .cells(let id), .styles(let id):
          cells.insert(id)
        case .tables(let id):
          if let sheet = workbook[sheet: id] {
            copy.write(sheet.tables.isEmpty ? nil : .array(sheet.tables.map { .object($0.json) }),
                       to: Path.sheet(id) + Path.tables)
          }
        case .sheetInitializer(let id):
          if let program = workbook[sheet: id]?.initializer {
            copy.write(Data(program.source.utf8), to: Path.sheetInitializer(id, program.syntax))
            copy.files[Path.sheetInitializer(id, program.syntax == .cs ? .lispkit : .cs)] = nil
          }
        case .asset(let name):
          try copy.updateAsset(name, from: workbook, store: assets)
      }
    }
    for id in cells where isAvailable(.cells(id)) {
      if let sheet = workbook[sheet: id] {
        let writesStyles = isAvailable(.styles(id))
        let encoded = CellCoding.encode(sheet.cells, inlineStyles: !writesStyles)
        copy.write(encoded.cells, to: Path.sheet(id) + Path.cells)
        if writesStyles {
          copy.write(encoded.styles.isEmpty ? nil : .object(encoded.styles),
                     to: Path.sheet(id) + Path.styles)
        }
      }
    }
    self = copy
  }

  /// Replaces the content of the file of `part`, without checking it.
  mutating func setData(_ data: Data, of part: Part) throws {
    if case .asset(let name) = part {
      guard AssetCatalog.isValid(name) else {
        throw BundleError.invalidAssetName(name)
      }
      self.write(data, to: self.path(of: part) ?? Path.assets + name)
      return
    }
    guard let path = self.path(of: part) ?? self.defaultPath(of: part) else {
      throw BundleError.missingPart(part)
    }
    if case .manifest = part {
      self.currentManifest = try WorkbookManifest(json: try JSONValue(parsing: data))
    }
    self.write(data, to: path)
  }

  /// Removes the file of `part`. The manifest cannot be removed.
  mutating func remove(_ part: Part) {
    if part != .manifest, let path = self.path(of: part) {
      self.files[path] = nil
    }
  }

  /// Caches the results of a sheet, or removes them.
  mutating func setResults(_ results: SheetResults?, ofSheet id: SheetID) {
    self.write(results.map { CellCoding.encode($0) }, to: Path.results(id))
  }

  /// The bundle as a folder. Files that did not change have the same wrapper as before.
  var root: FileWrapper {
    let root = Folder()
    for (path, wrapper) in self.files.sorted(by: { $0.key < $1.key }) {
      root.add(wrapper, path: path.split(separator: "/")[...])
    }
    return root.wrapper
  }

  /// Writes the manifest, removes what is not listed in it any more, and adds the parts of what is
  /// new to `parts`.
  private mutating func updateManifest(for workbook: Workbook, _ parts: inout Set<Part>) {
    var manifest = WorkbookManifest(workbook)
    let old = self.currentManifest
    if let old {
      manifest.unknownFormat = old.unknownFormat
    }
    let programs = Set(([manifest.initializer] + manifest.programs).map(\.id))
    let oldPrograms = Set(old.map { [$0.initializer] + $0.programs }?.map(\.id) ?? [])
    for id in oldPrograms.subtracting(programs) {
      self.files[Path.program(id, .cs)] = nil
      self.files[Path.program(id, .lispkit)] = nil
    }
    parts.formUnion(programs.subtracting(oldPrograms).map { .program($0) })
    let libraries = Set(manifest.libraries)
    let oldLibraries = Set(old?.libraries ?? [])
    for id in oldLibraries.subtracting(libraries) {
      self.files[Path.library(id)] = nil
    }
    parts.formUnion(libraries.subtracting(oldLibraries).map { .library($0) })
    let sheets = Set(manifest.sheets)
    let oldSheets = Set(old?.sheets ?? [])
    for id in oldSheets.subtracting(sheets) {
      self.files = self.files.filter { !$0.key.hasPrefix(Path.sheet(id)) }
      self.files[Path.results(id)] = nil
    }
    parts.formUnion(sheets.subtracting(oldSheets).flatMap { Part.all(ofSheet: $0) })
    // The syntax of a program is in the manifest as well as in the name of its file
    for program in [manifest.initializer] + manifest.programs
        where self.files[Path.program(program.id, program.syntax)] == nil {
      parts.insert(.program(program.id))
    }
    self.currentManifest = manifest
    self.write(.object(manifest.json), to: Path.manifest)
  }

  private mutating func updateAsset(_ name: String,
                                    from workbook: Workbook,
                                    store: (any AssetStore)?) throws {
    let oldPath = self.path(of: .asset(name))
    guard let entry = workbook.assets[name] else {
      return
    }
    guard AssetCatalog.isValid(entry.name), !self.isBlocked(entry.name) else {
      throw BundleError.invalidAssetName(entry.name)
    }
    guard let store else {
      throw BundleError.missingPart(.asset(name))
    }
    let data = try store.data(ofAsset: entry.name)
    let path = Path.assets + entry.name
    if let oldPath, oldPath != path {
      // The case of the name changed
      self.files[oldPath] = nil
    }
    self.write(data, to: path)
  }

  /// Is there a file where the asset `name` needs a folder, or a folder where it needs a file?
  private func isBlocked(_ name: String) -> Bool {
    let key = AssetCatalog.key(Path.assets + name)
    return self.files.keys.contains {
      let other = AssetCatalog.key($0)
      return key.hasPrefix(other + "/") || other.hasPrefix(key + "/")
    }
  }

  private mutating func write(_ json: JSONValue?, to path: String) {
    self.write((json?.prettyText).map { Data($0.utf8) }, to: path)
  }

  /// Writes a file, or removes it if `data` is nil. The wrapper stays if the content is equal.
  private mutating func write(_ data: Data?, to path: String) {
    guard let data else {
      self.files[path] = nil
      return
    }
    if self.files[path]?.regularFileContents != data {
      let wrapper = FileWrapper(regularFileWithContents: data)
      wrapper.preferredFilename = path.split(separator: "/").last.map { String($0) }
      self.files[path] = wrapper
    }
  }

  // MARK: - Paths

  nonisolated private enum Path {
    static let manifest = "workbook.json"
    static let assets = "assets/"
    static let sheetInfo = "sheet.json"
    static let cells = "cells.jsonl"
    static let styles = "styles.json"
    static let tables = "tables.json"

    /// When two names in a folder differ only in case, `FileWrapper` puts a mark such as
    /// `1__#$!@%!#__` in front of one of them.
    static func withoutCollisionMarks(_ path: String) -> String {
      return path.split(separator: "/", omittingEmptySubsequences: false).map { name in
        guard let mark = name.range(of: "__#$!@%!#__"),
              name[..<mark.lowerBound].allSatisfy(\.isNumber) else {
          return String(name)
        }
        return String(name[mark.upperBound...])
      }.joined(separator: "/")
    }

    static func program(_ id: ProgramID, _ syntax: CSSyntax) -> String {
      return "programs/\(id)." + self.fileExtension(syntax)
    }

    static func library(_ id: LibraryID) -> String {
      return "libraries/\(id).sld"
    }

    static func sheet(_ id: SheetID) -> String {
      return "sheets/\(id)/"
    }

    static func sheetInitializer(_ id: SheetID, _ syntax: CSSyntax) -> String {
      return self.sheet(id) + "initializer." + self.fileExtension(syntax)
    }

    static func results(_ id: SheetID) -> String {
      return "cache/\(id).results.jsonl"
    }

    private static func fileExtension(_ syntax: CSSyntax) -> String {
      return syntax == .lispkit ? "scm" : "lcs"
    }
  }

  /// Returns the path of the existing file of `part`.
  private func path(of part: Part) -> String? {
    switch part {
      case .program(let id):
        let syntax = self.currentManifest.flatMap { manifest in
          ([manifest.initializer] + manifest.programs).first { $0.id == id }?.syntax
        } ?? .cs
        return self.existing(Path.program(id, syntax))
      case .sheetInitializer(let id):
        return self.existing(Path.sheetInitializer(id, .cs)) ??
          self.existing(Path.sheetInitializer(id, .lispkit))
      case .asset(let name):
        if let path = self.existing(Path.assets + name) {
          return path
        }
        let key = AssetCatalog.key(Path.assets + name)
        return self.files.keys.first {
          $0.hasPrefix(Path.assets) && AssetCatalog.key($0) == key
        }
      default:
        return self.defaultPath(of: part).flatMap { self.existing($0) }
    }
  }

  private func existing(_ path: String) -> String? {
    return self.files[path] == nil ? nil : path
  }

  /// Returns the path of the file that `part` has or would have, or nil for a program that is not
  /// in the manifest.
  private func defaultPath(of part: Part) -> String? {
    switch part {
      case .manifest:
        return Path.manifest
      case .program(let id):
        return self.currentManifest.flatMap { manifest in
          ([manifest.initializer] + manifest.programs).first { $0.id == id }
        }.map { Path.program(id, $0.syntax) }
      case .library(let id):
        return Path.library(id)
      case .sheetInfo(let id):
        return Path.sheet(id) + Path.sheetInfo
      case .cells(let id):
        return Path.sheet(id) + Path.cells
      case .styles(let id):
        return Path.sheet(id) + Path.styles
      case .tables(let id):
        return Path.sheet(id) + Path.tables
      case .sheetInitializer(let id):
        return Path.sheetInitializer(id, .cs)
      case .asset(let name):
        return Path.assets + name
      case .results(let id):
        return Path.results(id)
    }
  }
}

nonisolated extension WorkbookBundle.Part {

  /// The parts of a sheet, without its cached results
  static func all(ofSheet id: SheetID) -> [WorkbookBundle.Part] {
    return [.sheetInfo(id), .cells(id), .styles(id), .tables(id), .sheetInitializer(id)]
  }

  /// All parts of a workbook, without cached results. They are needed to save it in a new place.
  static func all(of workbook: Workbook) -> Set<WorkbookBundle.Part> {
    var parts: Set<WorkbookBundle.Part> = [.manifest, .program(workbook.initializer.id)]
    parts.formUnion(workbook.programs.map { .program($0.id) })
    parts.formUnion(workbook.libraries.map { .library($0.id) })
    parts.formUnion(workbook.sheets.flatMap { self.all(ofSheet: $0.id) })
    parts.formUnion(workbook.assets.entries.map { .asset($0.name) })
    return parts
  }

  /// The parts that differ between two versions of a workbook, without cached results. Sheets,
  /// programs, libraries and assets that only `new` has are included. Removed assets are
  /// included too; what else was removed is not listed.
  static func changed(from old: Workbook, to new: Workbook) -> Set<WorkbookBundle.Part> {
    var parts: Set<WorkbookBundle.Part> = [.manifest]
    let oldPrograms = [old.initializer] + old.programs
    for program in [new.initializer] + new.programs where !oldPrograms.contains(program) {
      parts.insert(.program(program.id))
    }
    for library in new.libraries where !old.libraries.contains(library) {
      parts.insert(.library(library.id))
    }
    for sheet in new.sheets {
      guard let oldSheet = old[sheet: sheet.id] else {
        parts.formUnion(self.all(ofSheet: sheet.id))
        continue
      }
      if sheet.cells != oldSheet.cells {
        parts.formUnion([.cells(sheet.id), .styles(sheet.id)])
      }
      if sheet.tables != oldSheet.tables {
        parts.insert(.tables(sheet.id))
      }
      if sheet.initializer != oldSheet.initializer {
        parts.insert(.sheetInitializer(sheet.id))
      }
      // Everything else is in the description of the sheet
      parts.insert(.sheetInfo(sheet.id))
    }
    for entry in new.assets.entries where old.assets[entry.name] != entry {
      parts.insert(.asset(entry.name))
    }
    for entry in old.assets.entries where new.assets[entry.name] == nil {
      parts.insert(.asset(entry.name))
    }
    // A part that is no longer damaged is written again
    parts.formUnion(old.damagedParts.subtracting(new.damagedParts))
    return parts
  }

  /// What the part is called in messages
  var title: String {
    switch self {
      case .manifest:
        return "file workbook.json"
      case .program(let id):
        return "program \(id)"
      case .library(let id):
        return "library \(id)"
      case .sheetInfo(let id):
        return "description of the sheet \(id)"
      case .cells(let id):
        return "content of the sheet \(id)"
      case .styles(let id):
        return "list of styles of the sheet \(id)"
      case .tables(let id):
        return "list of tables of the sheet \(id)"
      case .sheetInitializer(let id):
        return "initializer of the sheet \(id)"
      case .asset(let name):
        return "asset “\(name)”"
      case .results(let id):
        return "cache of the sheet \(id)"
    }
  }
}

///
/// Collects files to build a tree of file wrappers. Folders whose names differ only in case
/// are the same folder.
///
nonisolated private final class Folder {
  private var files: [String: FileWrapper] = [:]
  private var folders: [String: (name: String, folder: Folder)] = [:]

  func add(_ wrapper: FileWrapper, path: ArraySlice<Substring>) {
    guard let name = path.first.map({ String($0) }) else {
      return
    }
    if path.count == 1 {
      self.files[name] = wrapper
    } else {
      let entry = self.folders[AssetCatalog.key(name)] ?? (name, Folder())
      self.folders[AssetCatalog.key(name)] = entry
      entry.folder.add(wrapper, path: path.dropFirst())
    }
  }

  var wrapper: FileWrapper {
    var wrappers = self.files
    for (name, folder) in self.folders.values {
      wrappers[name] = folder.wrapper
    }
    return FileWrapper(directoryWithFileWrappers: wrappers)
  }
}

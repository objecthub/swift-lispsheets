//
//  AssetsView.swift
//  LispSheets
//

import ImageIO
import SwiftUI
import UniformTypeIdentifiers

///
/// Shows the assets of a workbook with their folders, and lets the user add, rename, move, replace,
/// export and delete them
///
struct AssetsView: View {
  let model: WorkbookModel
  let isEditable: Bool

  /// Called when the user chooses a cell that uses an asset
  let select: (SheetID, CellPosition) -> Void
  let close: () -> Void

  /// A name that the user enters
  private enum Naming {
    case newFolder(in: String)
    case rename(AssetNode)
    /// Moves something into a new folder
    case newFolderFor(AssetNode)

    var title: LocalizedStringKey {
      if case .rename = self {
        return "Rename"
      }
      return "New Folder"
    }

    /// The name that the user changes
    var name: String {
      if case .rename(let node) = self {
        return node.name
      }
      return ""
    }
  }

  /// An asset or a folder that is dragged within the list
  private struct DraggedAsset: Codable, Transferable {
    /// Identifies the list
    let list: UUID
    let path: String

    static var transferRepresentation: some TransferRepresentation {
      CodableRepresentation(contentType: .lispSheetsAsset).visibility(.ownProcess)
    }
  }

  #if os(iOS)
  @Environment(\.horizontalSizeClass) private var sizeClass
  #endif
  @State private var listID = UUID()
  @State private var selectedID: String? = nil
  #if os(iOS)
  /// The folders whose content is visible
  @State private var expandedIDs: Set<String> = []
  #endif
  /// The folder over which something is dragged
  @State private var targetID: String? = nil
  @State private var importsFiles = false
  @State private var importsReplacement = false
  /// The asset whose content the user is replacing
  @State private var replaced: String? = nil
  @State private var exported: AssetExport? = nil
  @State private var naming: Naming? = nil
  /// What the user wants to delete although it is used
  @State private var deleted: (node: AssetNode, uses: [AssetUse])? = nil
  /// Where the old name of a renamed asset is still mentioned
  @State private var leftUses: [AssetUse] = []
  @State private var error: String? = nil

  var body: some View {
    let assets = self.model.workbook.assets
    let selected = self.selectedID.flatMap { assets.node($0) }
    VStack(alignment: .leading, spacing: 8) {
      #if os(iOS)
      // On an iPhone, the assets cover the workbook and its toolbar
      if self.sizeClass == .compact {
        HStack {
          Text("Assets")
            .font(.headline)
          Spacer()
          Button("Done", action: self.close)
        }
      }
      #endif
      HStack {
        Button("Add Files…") {
          self.importsFiles = true
        }
        .fileImporter(isPresented: self.$importsFiles, allowedContentTypes: [.item, .folder],
                      allowsMultipleSelection: true) { result in
          let folder = self.targetFolder
          self.perform {
            let urls = try result.get()
            self.add(try await Task.detached { try ImportedFile.read(urls) }.value, to: folder)
          }
        }
        .disabled(!self.isEditable)
        Spacer()
        Menu("Add or Change", systemImage: "ellipsis.circle") {
          Button("New Folder…", systemImage: "folder.badge.plus") {
            self.naming = .newFolder(in: self.targetFolder)
          }
          .disabled(!self.isEditable)
          if let selected {
            Divider()
            self.menu(for: selected)
          }
        }
        .labelStyle(.iconOnly)
        .fixedSize()
        // Two importers on the same view would hide each other
        .fileImporter(isPresented: self.$importsReplacement,
                      allowedContentTypes: [.item]) { result in
          self.replace(with: result)
        }
      }
      self.list(assets)
      if let selected {
        Divider()
        AssetDetails(model: self.model, node: selected, select: self.select)
          .id(selected.id)
      }
    }
    .padding()
    .fileExporter(isPresented: Binding(get: { self.exported != nil },
                                       set: { _ in self.exported = nil }),
                  item: self.exported, contentTypes: [.data],
                  defaultFilename: self.exported?.name) { result in
      if case .failure(let error) = result {
        self.error = error.localizedDescription
      }
    }
    .background {
      if let naming = self.naming {
        NameAlert(title: naming.title, name: naming.name) { name in
          self.finish(naming, name)
        } close: {
          self.naming = nil
        }
      }
    }
    .alert("“\(self.deleted?.node.name ?? "")” is used.",
           isPresented: Binding(get: { self.deleted != nil }, set: { _ in self.deleted = nil }),
           presenting: self.deleted) { deleted in
      Button("Cancel", role: .cancel) {}
      Button("Delete", role: .destructive) {
        self.perform {
          try self.model.removeAsset(at: deleted.node.path)
        }
      }
    } message: { deleted in
      Text("These places will not work any more: \(self.summary(deleted.uses))")
    }
    .alert("Some code still contains the old name.",
           isPresented: Binding(get: { !self.leftUses.isEmpty }, set: { _ in self.leftUses = [] }),
           presenting: self.leftUses) { _ in
      Button("OK") {}
    } message: { uses in
      Text("Check whether it has to be changed: \(self.summary(uses))")
    }
    .alert("The assets could not be changed.",
           isPresented: Binding(get: { self.error != nil }, set: { _ in self.error = nil })) {
      Button("OK") {}
    } message: {
      Text(self.error ?? "")
    }
  }

  // MARK: - List

  @ViewBuilder
  private func list(_ assets: AssetCatalog) -> some View {
    let nodes = assets.tree
    Group {
      if nodes.isEmpty {
        ContentUnavailableView {
          Label("No Assets", systemImage: "folder")
        } description: {
          Text("Assets are files that belong to the workbook. Drop files here to add them.")
        }
      } else {
        #if os(iOS)
        // The rows of a `List` do not get what is dropped onto them
        ScrollView {
          LazyVStack(spacing: 0) {
            ForEach(self.rows(for: nodes), id: \.node.id) { node, depth in
              self.row(node, depth: depth)
            }
          }
        }
        #else
        List(selection: self.$selectedID) {
          ForEach(nodes) { node in
            OutlineGroup(node, children: \.children) { node in
              self.row(node)
            }
          }
          // The list does not pass on what is dropped next to its rows
          .onInsert(of: self.dropTypes) { _, providers in
            _ = self.drop(providers, into: "")
          }
        }
        #endif
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .contentShape(Rectangle())
    .onDrop(of: self.dropTypes, isTargeted: nil) { providers in
      self.drop(providers, into: "")
    }
  }

  #if os(iOS)
  /// The assets and folders that are visible, with the number of folders around them
  private func rows(for nodes: [AssetNode], depth: Int = 0) -> [(node: AssetNode, depth: Int)] {
    return nodes.flatMap { node in
      let children = self.expandedIDs.contains(node.id) ? node.children ?? [] : []
      return [(node, depth)] + self.rows(for: children, depth: depth + 1)
    }
  }

  private func row(_ node: AssetNode, depth: Int) -> some View {
    let isExpanded = self.expandedIDs.contains(node.id)
    return HStack(spacing: 0) {
      self.row(node)
      if node.isFolder {
        self.acceptDrops(for: node, on: Button {
          withAnimation {
            self.expandedIDs.formSymmetricDifference([node.id])
          }
        } label: {
          Image(systemName: "chevron.right")
            .rotationEffect(.degrees(isExpanded ? 90 : 0))
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        .accessibilityLabel(isExpanded ? "Collapse" : "Expand"))
      }
    }
    .padding(.leading, CGFloat(depth) * 20)
    .background(.tint.opacity(self.selectedID == node.id ? 0.15 : 0))
  }
  #endif

  /// Lets `view` accept what is dropped onto a folder, or onto a file and thus into its folder
  private func acceptDrops(for node: AssetNode, on view: some View) -> some View {
    let folder = node.isFolder ? node.path : AssetCatalog.folder(of: node.path)
    return view.onDrop(of: self.dropTypes, isTargeted: Binding {
      self.targetID == node.id
    } set: { isTargeted in
      if isTargeted {
        self.targetID = node.id
      } else if self.targetID == node.id {
        self.targetID = nil
      }
    }) { providers in
      self.drop(providers, into: folder)
    }
  }

  private func row(_ node: AssetNode) -> some View {
    self.acceptDrops(for: node, on: HStack {
      AssetIcon(node: node, size: 24, model: self.model)
      Text(verbatim: node.name)
        .lineLimit(1)
        .truncationMode(.middle)
      Spacer()
      if let size = node.entry?.size {
        Text(Int64(size), format: .byteCount(style: .file))
          .font(.caption)
          .foregroundStyle(.secondary)
      }
    }
    #if os(iOS)
    .padding(.vertical, 10)
    #endif
    .contentShape(Rectangle())
    .background {
      if node.isFolder && self.targetID == node.id {
        RoundedRectangle(cornerRadius: 4)
          .fill(.tint.opacity(0.3))
      }
    }
    .accessibilityElement(children: .combine)
    #if os(iOS)
    .onTapGesture {
      self.selectedID = node.id
    }
    .accessibilityAddTraits(self.selectedID == node.id ? [.isButton, .isSelected] : .isButton)
    #endif
    .draggable(DraggedAsset(list: self.listID, path: node.path)))
    .contextMenu {
      self.menu(for: node)
    }
  }

  /// The folder that new files get into: the selected one, or the one with the selected file
  private var targetFolder: String {
    guard let node = self.selectedID.flatMap({ self.model.workbook.assets.node($0) }) else {
      return ""
    }
    return node.isFolder ? node.path : AssetCatalog.folder(of: node.path)
  }

  // MARK: - Dragging

  private var dropTypes: [UTType] {
    return self.isEditable ? [.lispSheetsAsset, .fileURL, .data] : []
  }

  private func drop(_ providers: [NSItemProvider], into folder: String) -> Bool {
    self.targetID = nil
    let type = UTType.lispSheetsAsset
    if let provider = providers.first(where: {
      $0.hasItemConformingToTypeIdentifier(type.identifier)
    }) {
      let data = DroppedItems.data(of: provider, type)
      self.perform {
        guard let data = await data.value,
              let dragged = try? JSONDecoder().decode(DraggedAsset.self, from: data),
              // Another workbook has other assets
              dragged.list == self.listID,
              let node = self.model.workbook.assets.node(AssetCatalog.key(dragged.path)) else {
          return
        }
        try self.move(node, to: folder)
      }
    } else {
      let files = DroppedItems.files(providers)
      self.perform {
        self.add(try await files.value, to: folder)
      }
    }
    return true
  }

  // MARK: - Commands

  @ViewBuilder
  private func menu(for node: AssetNode) -> some View {
    Group {
      Button("Rename…", systemImage: "pencil") {
        self.naming = .rename(node)
      }
      Menu("Move to", systemImage: "folder") {
        let folder = AssetCatalog.key(AssetCatalog.folder(of: node.path))
        Button("Top Level") {
          self.perform {
            try self.move(node, to: "")
          }
        }
        .disabled(folder.isEmpty)
        ForEach(self.model.workbook.assets.folders, id: \.self) { path in
          if !node.isFolder || !AssetCatalog.isPath(path, in: node.path) {
            Button {
              self.perform {
                try self.move(node, to: path)
              }
            } label: {
              Text(verbatim: path)
            }
            .disabled(AssetCatalog.key(path) == folder)
          }
        }
        Divider()
        Button("New Folder…") {
          self.naming = .newFolderFor(node)
        }
      }
      if !node.isFolder {
        Button("Replace…", systemImage: "arrow.triangle.2.circlepath") {
          self.replaced = node.path
          self.importsReplacement = true
        }
      }
    }
    .disabled(!self.isEditable)
    if !node.isFolder {
      Button("Export…", systemImage: "square.and.arrow.up") {
        self.perform {
          self.exported = AssetExport(name: node.name,
                                      data: try self.model.assets.data(ofAsset: node.path))
        }
      }
    }
    Divider()
    Button("Delete", systemImage: "trash", role: .destructive) {
      self.delete(node)
    }
    .disabled(!self.isEditable)
  }

  private func finish(_ naming: Naming, _ name: String) {
    let name = name.trimmingCharacters(in: .whitespaces)
    self.perform {
      switch naming {
        case .newFolder(let folder):
          let path = AssetCatalog.path(name, in: folder)
          try self.model.addAssetFolder(path)
          self.selectedID = AssetCatalog.key(path)
        case .rename(let node):
          let folder = AssetCatalog.folder(of: node.path)
          try self.move(node, toPath: AssetCatalog.path(name, in: folder))
        case .newFolderFor(let node):
          let folder = AssetCatalog.path(name, in: AssetCatalog.folder(of: node.path))
          try self.move(node, to: folder)
      }
    }
  }

  private func move(_ node: AssetNode, to folder: String) throws {
    try self.move(node, toPath: AssetCatalog.path(node.name, in: folder))
  }

  private func move(_ node: AssetNode, toPath path: String) throws {
    self.leftUses = try self.model.moveAsset(at: node.path, to: path)
    self.selectedID = AssetCatalog.key(path)
  }

  private func add(_ files: [ImportedFile], to folder: String) {
    self.perform {
      if let path = try self.model.addAssets(files, toFolder: folder).first {
        self.selectedID = AssetCatalog.key(path)
      }
    }
  }

  private func replace(with result: Result<URL, Error>) {
    guard let name = self.replaced else {
      return
    }
    self.perform {
      let url = try result.get()
      let files = try await Task.detached { try ImportedFile.read([url]) }.value
      if let data = files.first?.data {
        try self.model.replaceAsset(name, with: data)
      }
    }
  }

  private func delete(_ node: AssetNode) {
    let names = self.model.workbook.assets.entries(at: node.path).map(\.name)
    let uses = self.model.uses(ofAssets: names)
    if uses.isEmpty {
      self.perform {
        try self.model.removeAsset(at: node.path)
      }
    } else {
      self.deleted = (node, uses)
    }
  }

  private func summary(_ uses: [AssetUse]) -> String {
    let workbook = self.model.workbook
    let titles = uses.prefix(10).map { workbook.title(of: $0) }.joined(separator: ", ")
    return titles + (uses.count > 10 ? ", …" : "")
  }

  private func perform(_ action: @escaping () async throws -> Void) {
    Task {
      do {
        try await action()
      } catch {
        self.error = error.localizedDescription
      }
    }
  }
}

///
/// Asks for a name. This is a view of its own, since the text field of an alert does not always
/// show a name that changes at the same time as the alert opens.
///
private struct NameAlert: View {
  let title: LocalizedStringKey
  @State var name: String
  let finish: (String) -> Void
  let close: () -> Void

  @State private var isPresented = false

  var body: some View {
    Color.clear
      .onAppear {
        self.isPresented = true
      }
      .onChange(of: self.isPresented) {
        if !self.isPresented {
          self.close()
        }
      }
      .alert(self.title, isPresented: self.$isPresented) {
        TextField("Name", text: self.$name)
        Button("Cancel", role: .cancel) {}
        Button("OK") {
          self.finish(self.name)
        }
        .disabled(self.name.allSatisfy(\.isWhitespace))
      }
  }
}

///
/// The selected asset: a picture if it is an image, and where the workbook uses it
///
private struct AssetDetails: View {
  let model: WorkbookModel
  let node: AssetNode
  let select: (SheetID, CellPosition) -> Void

  /// What the uses depend on
  private struct Version: Hashable {
    let node: AssetNode
    let workbook: Int
  }

  /// More uses would make the panel slow
  private static let maxCount = 200

  /// Nil until they are known
  @State private var uses: [AssetUse]? = nil

  /// The functions of this view must not capture the workbook. Otherwise, SwiftUI compares all
  /// cells with the previous ones after each edit.
  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      if self.node.entry != nil && AssetIcon.isImage(self.node) {
        AssetIcon(node: self.node, size: 120, model: self.model)
          .frame(maxWidth: .infinity)
      }
      Text("Used in")
        .font(.headline)
      if let uses = self.uses {
        if uses.isEmpty {
          Text("No uses were found. Names that a formula or a program computes are not recognized.")
            .font(.caption)
            .foregroundStyle(.secondary)
        } else {
          ScrollView {
            LazyVStack(alignment: .leading, spacing: 4) {
              ForEach(uses.prefix(AssetDetails.maxCount), id: \.self) { use in
                if case .cell(let sheet, let pos) = use {
                  Button {
                    self.select(sheet, pos)
                  } label: {
                    Text(verbatim: self.model.workbook.title(of: use))
                  }
                  .buttonStyle(.borderless)
                } else {
                  Text(verbatim: self.model.workbook.title(of: use))
                }
              }
              if uses.count > AssetDetails.maxCount {
                Text("and \(uses.count - AssetDetails.maxCount) more")
                  .foregroundStyle(.secondary)
              }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
          }
          .frame(maxHeight: 140)
          .fixedSize(horizontal: false, vertical: true)
        }
      }
    }
    .task(id: Version(node: self.node, workbook: self.model.version)) {
      // The search goes through all formulas, so it waits until the user pauses with editing
      if self.uses != nil {
        try? await Task.sleep(for: .milliseconds(500))
        if Task.isCancelled {
          return
        }
      }
      let workbook = self.model.workbook
      let names = workbook.assets.entries(at: self.node.path).map(\.name)
      let assets = self.model.assets
      let uses = await Task.detached {
        workbook.uses(ofAssets: names) { try? assets.data(ofAsset: $0) }
      }.value
      if !Task.isCancelled {
        self.uses = uses
      }
    }
  }
}

///
/// A small picture of an image, or a symbol for the kind of a file
///
private struct AssetIcon: View {
  let node: AssetNode
  let size: CGFloat
  let model: WorkbookModel

  @State private var image: CGImage? = nil

  var body: some View {
    Group {
      if let image = self.image {
        Image(decorative: image, scale: 1)
          .resizable()
          .aspectRatio(contentMode: .fit)
      } else {
        Image(systemName: self.symbol)
          .foregroundStyle(.secondary)
      }
    }
    .frame(width: self.size, height: self.size)
    .task(id: self.node.entry) {
      guard let entry = self.node.entry, AssetIcon.isImage(self.node) else {
        return
      }
      let assets = self.model.assets
      // For screens with a high resolution
      let pixels = Int(self.size) * 3
      let image = await Task.detached {
        (try? assets.data(ofAsset: entry.name)).flatMap { AssetIcon.thumbnail($0, pixels: pixels) }
      }.value
      if !Task.isCancelled {
        self.image = image
      }
    }
  }

  static func isImage(_ node: AssetNode) -> Bool {
    let type = UTType(filenameExtension: (node.name as NSString).pathExtension)
    return node.entry != nil && (type?.conforms(to: .image) ?? false)
  }

  private var symbol: String {
    if self.node.isFolder {
      return "folder"
    } else if AssetIcon.isImage(self.node) {
      return "photo"
    } else if EngineWorkbook.syntax(ofAsset: self.node.name) != nil {
      return "curlybraces"
    } else if TableReader.source(forAsset: self.node.name) != nil {
      return "tablecells"
    }
    return "doc"
  }

  nonisolated private static func thumbnail(_ data: Data, pixels: Int) -> CGImage? {
    return CGImageSourceCreateWithData(data as CFData, nil).flatMap { source in
      CGImageSourceCreateThumbnailAtIndex(source, 0, [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: pixels
      ] as CFDictionary)
    }
  }
}

///
/// An asset that the user saves as a file
///
private struct AssetExport: Transferable {
  let name: String
  let data: Data

  static var transferRepresentation: some TransferRepresentation {
    DataRepresentation(exportedContentType: .data) { $0.data }
  }
}

extension Workbook {

  /// Describes the place for the user.
  func title(of use: AssetUse) -> String {
    let table = { (sheet: SheetID, table: TableID) -> String in
      let sheet = self[sheet: sheet]
      let table = sheet?.tables.first { $0.id == table }
      return "\(sheet?.name ?? "").\(table?.name ?? "")"
    }
    switch use {
      case .cell(let sheet, let pos):
        return "\(self[sheet: sheet]?.name ?? "").\(pos)"
      case .table(let sheet, let id):
        return String(localized: "Table \(table(sheet, id))")
      case .tableCode(let sheet, let id):
        return String(localized: "Code of the table \(table(sheet, id))")
      case .code(let part):
        return self.title(of: part)
    }
  }
}

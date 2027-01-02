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

  /// The identity of the selected file or folder
  @Binding var selectedID: String?

  #if os(macOS)
  /// The asset in the main view. It can be another one than the selected one.
  let visibleID: String?
  /// Gets the keys from the sidebar, which has the focus as a whole
  let keys: SidebarKeys
  /// Called when the user leaves the list with the arrow key at its top
  let leave: () -> Void
  #else
  /// Called when the user chooses a cell that uses an asset
  let select: (SheetID, CellPosition) -> Void
  let close: () -> Void
  #endif

  /// Adds a table that is read from the asset with this name.
  let addTable: (String) -> Void

  /// Puts what the user has typed into the selected cell. Otherwise, the formula bar would take the
  /// focus back from the field for a name.
  let commit: () -> Void

  @FocusState.Binding var focus: WorkbookView.Field?
  #if os(macOS)
  @Environment(\.isEnabled) private var isEnabled
  #else
  @Environment(\.horizontalSizeClass) private var sizeClass
  #endif
  /// The folders whose content is visible
  @State private var expandedIDs: Set<String> = []
  /// The folder that is being opened or closed
  @State private var sliding: SlidingFolder? = nil
  /// Identifies the stack with the rows
  @State private var stackID = 0
  /// The row over which something is dragged
  @State private var targetID: String? = nil
  /// Is something dragged over the space next to the rows?
  @State private var isTargeted = false
  /// The file or folder whose name is a text field
  @State private var renamedID: String? = nil
  @State private var importsFiles = false
  @State private var commands = AssetCommands()
  /// Where the old name of a renamed asset is still mentioned
  @State private var leftUses: [NameUse] = []

  var body: some View {
    let assets = self.model.workbook.assets
    let selected = self.selectedID.flatMap { assets.node($0) }
    Group {
      #if os(macOS)
      self.section(assets)
      #else
      self.panel(assets, selected)
      #endif
    }
    .assetDialogs(self.commands, self.model)
    .alert("Some code still contains the old name.",
           isPresented: Binding(get: { !self.leftUses.isEmpty }, set: { _ in self.leftUses = [] }),
           presenting: self.leftUses) { _ in
      Button("OK") {}
    } message: { uses in
      Text("Check whether it has to be changed: \(self.model.workbook.summary(uses))")
    }
  }

  #if os(macOS)
  /// The section of the sidebar
  private func section(_ assets: AssetCatalog) -> some View {
    self.keys.assetAction = { self.handle($0) }
    return VStack(alignment: .leading, spacing: 0) {
      SidebarHeader("Assets") {
        Button("Add Files…") {
          self.importsFiles = true
        }
        Button("New Folder") {
          self.addFolder()
        }
      }
      .disabled(!self.isEditable)
      .fileImporter(isPresented: self.$importsFiles, allowedContentTypes: [.item, .folder],
                    allowsMultipleSelection: true) { result in
        self.importFiles(result)
      }
      self.list(assets)
        .opacity(self.isEnabled ? 1 : SidebarMetrics.disabledOpacity)
        // Two importers on the same view would hide each other
        .fileImporter(isPresented: self.$commands.importsReplacement,
                      allowedContentTypes: [.item]) { result in
          self.commands.replace(with: result, self.model)
        }
    }
  }
  #else
  private func panel(_ assets: AssetCatalog, _ selected: AssetNode?) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      // On an iPhone, the assets cover the workbook and its toolbar
      if self.sizeClass == .compact {
        HStack {
          Text("Assets")
            .font(.headline)
          Spacer()
          Button("Done", action: self.close)
        }
      }
      HStack {
        Button("Add Files…") {
          self.importsFiles = true
        }
        .fileImporter(isPresented: self.$importsFiles, allowedContentTypes: [.item, .folder],
                      allowsMultipleSelection: true) { result in
          self.importFiles(result)
        }
        .disabled(!self.isEditable)
        Spacer()
        Menu("Add or Change", systemImage: "ellipsis.circle") {
          Button("New Folder", systemImage: "folder.badge.plus") {
            self.addFolder()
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
        .fileImporter(isPresented: self.$commands.importsReplacement,
                      allowedContentTypes: [.item]) { result in
          self.commands.replace(with: result, self.model)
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
    .onDisappear {
      self.selectedID = nil
    }
  }
  #endif

  private func importFiles(_ result: Result<[URL], Error>) {
    let folder = self.targetFolder
    self.perform {
      let urls = try result.get()
      self.add(try await Task.detached { try ImportedFile.read(urls) }.value, to: folder)
    }
  }

  // MARK: - List

  /// This is not a `List`. On macOS, a list shows that files can be dropped between its rows. On
  /// iOS, it does not pass on what is dropped onto its rows.
  @ViewBuilder
  private func list(_ assets: AssetCatalog) -> some View {
    let nodes = assets.tree
    Group {
      if nodes.isEmpty {
        #if os(macOS)
        Text("Drop files here to add them.")
          .font(.callout)
          .foregroundStyle(.secondary)
          .padding(.leading, SidebarMetrics.chevronWidth)
          .padding(.bottom, 32)
        #else
        ContentUnavailableView {
          Label("No Assets", systemImage: "folder")
        } description: {
          Text("Assets are files that belong to the workbook. Drop files here to add them.")
        }
        #endif
      } else {
        #if os(macOS)
        self.stack(nodes)
          .onChange(of: self.sliding) {
            self.slide()
          }
        #else
        ScrollViewReader { proxy in
          ScrollView {
            self.stack(nodes)
          }
          .onChange(of: self.sliding) {
            self.slide()
          }
          .onChange(of: self.selectedID) {
            if let id = self.selectedID {
              // The list has to know the row first
              Task {
                proxy.scrollTo(id)
              }
            }
          }
        }
        #endif
      }
    }
    #if os(macOS)
    .frame(maxWidth: .infinity, alignment: .leading)
    #else
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    #endif
    .overlay {
      if self.isTargeted || self.dropFolder?.isEmpty == true {
        Rectangle()
          .strokeBorder(.tint, lineWidth: 2)
          .allowsHitTesting(false)
      }
    }
    .contentShape(Rectangle())
    // A click next to the rows selects nothing, so that new folders get to the top level
    .onTapGesture {
      self.selectedID = nil
      #if os(macOS)
      self.focus = .sidebar
      #endif
    }
    .contextMenu {
      Group {
        Button("New Folder", systemImage: "folder.badge.plus") {
          self.selectedID = nil
          self.addFolder()
        }
        Button("Add Files…", systemImage: "doc.badge.plus") {
          self.selectedID = nil
          self.importsFiles = true
        }
      }
      .disabled(!self.isEditable)
    }
    .onDrop(of: self.dropTypes, isTargeted: self.$isTargeted) { providers in
      self.drop(providers, into: "")
    }
    .task(id: self.targetID) {
      // A folder opens if something is held over it
      if let id = self.targetID, assets.hasFolder(id) {
        try? await Task.sleep(for: .seconds(1))
        if !Task.isCancelled {
          self.setExpanded(id, true)
        }
      }
    }
  }

  private func stack(_ nodes: [AssetNode]) -> some View {
    LazyVStack(spacing: 0) {
      ForEach(self.items(for: nodes)) { item in
        switch item {
          case .row(let node, let depth):
            self.row(node, depth: depth)
          case .content(let folder, let rows):
            self.content(rows, isVisible: self.expandedIDs.contains(folder.id))
        }
      }
    }
    .id(self.stackID)
    // There is always some space for clicks and drops that mean the top level
    .padding(.bottom, 32)
  }

  /// The assets and folders that are visible, with the number of folders around them
  private func rows(for nodes: [AssetNode], in expandedIDs: Set<String>,
                    depth: Int = 0) -> [(node: AssetNode, depth: Int)] {
    return nodes.flatMap { node in
      let children = expandedIDs.contains(node.id) ? node.children ?? [] : []
      return [(node, depth)] + self.rows(for: children, in: expandedIDs, depth: depth + 1)
    }
  }

  /// The number of rows that move when a folder is opened or closed. Nobody sees more of them, but
  /// they would take time.
  private static let maxSlidingCount = 60

  /// The items of the list: the visible rows. While a folder is opened or closed, its content is a
  /// single item.
  private func items(for nodes: [AssetNode]) -> [AssetItem] {
    guard let sliding = self.sliding else {
      return self.rows(for: nodes, in: self.expandedIDs).map { .row($0.node, depth: $0.depth) }
    }
    return self.rows(for: nodes, in: self.expandedIDs.subtracting([sliding.id])).flatMap { row in
      let item = AssetItem.row(row.node, depth: row.depth)
      guard row.node.id == sliding.id else {
        return [item]
      }
      let rows = self.rows(for: row.node.children ?? [], in: self.expandedIDs, depth: row.depth + 1)
      return [item, .content(sliding, Array(rows.prefix(AssetsView.maxSlidingCount)))]
    }
  }

  /// The content of a folder that is being opened or closed. It slides out of the row of the
  /// folder, or below it. The views in a lazy stack cannot do this together.
  private func content(_ rows: [(node: AssetNode, depth: Int)], isVisible: Bool) -> some View {
    VStack(spacing: 0) {
      if isVisible {
        VStack(spacing: 0) {
          ForEach(rows, id: \.node.id) { node, depth in
            self.row(node, depth: depth)
          }
        }
        .transition(.move(edge: .top))
      }
    }
    // Without content, the stack would not have a width, and cut off the rows at the sides
    .frame(maxWidth: .infinity)
    .clipped()
    // The part that is cut off would otherwise get clicks on the rows above
    .allowsHitTesting(false)
  }

  /// Opens or closes a folder. Without `isExpanded`, this depends on whether it is open.
  private func setExpanded(_ id: String, _ isExpanded: Bool? = nil) {
    // With quick clicks, the previous change may not have started yet
    if let sliding = self.sliding {
      self.update(sliding)
    }
    let wasExpanded = self.expandedIDs.contains(id)
    if isExpanded != wasExpanded {
      self.sliding = SlidingFolder(id: id, isExpanded: !wasExpanded)
    }
  }

  private func update(_ folder: SlidingFolder) {
    if folder.isExpanded {
      self.expandedIDs.insert(folder.id)
    } else {
      self.expandedIDs.remove(folder.id)
    }
  }

  /// This is called when the content of a folder that is being opened or closed is a single item.
  private func slide() {
    guard let sliding = self.sliding else {
      return
    }
    withAnimation {
      self.update(sliding)
    } completion: {
      if self.sliding == sliding {
        self.sliding = nil
        // A lazy stack estimates its height from the views it has had. The content of the folder
        // was a single, high view.
        let nodes = self.model.workbook.assets.tree
        if self.rows(for: nodes, in: self.expandedIDs).count > AssetsView.maxSlidingCount {
          self.stackID += 1
        }
      }
    }
  }

  private func row(_ node: AssetNode, depth: Int) -> some View {
    HStack(spacing: 0) {
      #if os(macOS)
      self.disclosureButton(node)
      #endif
      if self.renamedID == node.id {
        HStack(spacing: AssetsView.spacing) {
          self.icon(node)
          ItemNameField(name: node.name, hasExtension: !node.isFolder,
                        isSelected: self.selectedID == node.id, focus: self.$focus) { name in
            self.finishRenaming(node, name)
          }
        }
        .padding(.vertical, AssetsView.rowPadding)
        #if os(macOS)
        .padding(.trailing, 8)
        #endif
      } else {
        self.label(node)
      }
      #if os(iOS)
      self.disclosureButton(node)
      #endif
    }
    .padding(.leading, CGFloat(depth) * AssetsView.indentation)
    .background(.tint.opacity(self.highlight(of: node)), in: .rect(cornerRadius: 6))
    #if os(macOS)
    .background(.secondary.opacity(self.isOnlyVisible(node) ? 0.2 : 0), in: .rect(cornerRadius: 6))
    #endif
    .contentShape(Rectangle())
    // The space next to the label must not react like the empty space of the list
    .onTapGesture {
      self.select(node)
    }
    .contextMenu {
      self.menu(for: node)
    }
    // A file stands for the folder that contains it
    .onDrop(of: self.dropTypes, isTargeted: Binding {
      self.targetID == node.id
    } set: { isTargeted in
      if isTargeted {
        self.targetID = node.id
      } else if self.targetID == node.id {
        self.targetID = nil
      }
    }) { providers in
      self.drop(providers, into: self.folder(for: node))
    }
  }

  private func label(_ node: AssetNode) -> some View {
    HStack(spacing: AssetsView.spacing) {
      self.icon(node)
      Text(verbatim: node.name)
        .lineLimit(1)
        .truncationMode(.middle)
      Spacer()
      if node.entry?.isLocked ?? false {
        Image(systemName: "lock.fill")
          .font(.caption)
          .foregroundStyle(.secondary)
          .accessibilityLabel("Locked")
      }
      #if os(iOS)
      if let size = node.entry?.size {
        Text(Int64(size), format: .byteCount(style: .file))
          .font(.caption)
          .foregroundStyle(.secondary)
      }
      #endif
    }
    .padding(.vertical, AssetsView.rowPadding)
    .padding(.trailing, 8)
    .contentShape(Rectangle())
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(self.selectedID == node.id ? [.isButton, .isSelected] : .isButton)
    .onTapGesture {
      self.select(node)
    }
    .draggable(DraggedAsset(workbook: self.model.id, path: node.path))
    .contextMenu {
      self.menu(for: node)
    }
  }

  private func select(_ node: AssetNode) {
    self.selectedID = node.id
    #if os(macOS)
    self.focus = .sidebar
    #endif
  }

  /// Opens and closes a folder. For a file, there is only space.
  @ViewBuilder
  private func disclosureButton(_ node: AssetNode) -> some View {
    let isExpanded = self.expandedIDs.contains(node.id)
    if node.isFolder {
      Button {
        self.setExpanded(node.id)
      } label: {
        #if os(macOS)
        SidebarChevron(isExpanded: isExpanded)
        #else
        Image(systemName: "chevron.right")
          .rotationEffect(.degrees(isExpanded ? 90 : 0))
          .frame(width: 44, height: 44)
          .contentShape(Rectangle())
        #endif
      }
      #if os(macOS)
      .buttonStyle(.plain)
      #else
      .buttonStyle(.borderless)
      #endif
      .accessibilityLabel(isExpanded ? "Collapse" : "Expand")
    } else {
      #if os(macOS)
      Color.clear
        .frame(width: SidebarMetrics.chevronWidth, height: SidebarMetrics.iconSize)
      #endif
    }
  }

  /// On macOS, the symbols look like the others in the sidebar. The inspector shows the image.
  private func icon(_ node: AssetNode) -> some View {
    #if os(macOS)
    Image(systemName: AssetIcon.symbol(for: node))
      .foregroundStyle(.tint)
      .frame(width: SidebarMetrics.iconSize, height: SidebarMetrics.iconSize)
    #else
    AssetIcon(node: node, size: 24, model: self.model)
    #endif
  }

  /// The space between the symbol and the name; nil is the default of the system
  private static var spacing: CGFloat? {
    #if os(macOS)
    return SidebarMetrics.spacing
    #else
    return nil
    #endif
  }

  private static var indentation: CGFloat {
    #if os(macOS)
    return SidebarMetrics.indentation
    #else
    return 20
    #endif
  }

  private static var rowPadding: CGFloat {
    #if os(macOS)
    return SidebarMetrics.padding
    #else
    return 10
    #endif
  }

  /// The folder itself, or the one that contains a file
  private func folder(for node: AssetNode) -> String {
    return node.isFolder ? node.path : AssetCatalog.folder(of: node.path)
  }

  /// The folder into which something would be dropped that is held over a row
  private var dropFolder: String? {
    return self.targetID.flatMap { self.model.workbook.assets.node($0) }
      .map { self.folder(for: $0) }
  }

  /// At most one row is highlighted: the target of a drag, or else the selected one.
  private func highlight(of node: AssetNode) -> Double {
    if self.isTargeted {
      return 0
    } else if let folder = self.dropFolder {
      return AssetCatalog.key(folder) == node.id ? 0.3 : 0
    }
    return self.selectedID == node.id ? 0.2 : 0
  }

  #if os(macOS)
  /// Does the main view show the asset while something else is selected?
  private func isOnlyVisible(_ node: AssetNode) -> Bool {
    return self.visibleID == node.id && self.highlight(of: node) == 0
  }

  /// Handles a key while a file or folder is selected.
  private func handle(_ key: KeyEquivalent) -> KeyPress.Result {
    // The text field for a name needs the keys
    guard self.renamedID == nil else {
      return .ignored
    }
    let nodes = self.rows(for: self.model.workbook.assets.tree, in: self.expandedIDs).map(\.node)
    switch key {
      case .upArrow, .downArrow, .leftArrow, .rightArrow:
        self.moveSelection(with: key, in: nodes)
      case .escape:
        self.selectedID = nil
      default:
        guard self.isEditable, let node = nodes.first(where: { $0.id == self.selectedID }) else {
          return .ignored
        }
        if key == .return {
          self.rename(node.id)
        } else {
          self.commands.delete(node, self.model)
        }
    }
    return .handled
  }

  private func moveSelection(with key: KeyEquivalent, in nodes: [AssetNode]) {
    guard let index = nodes.firstIndex(where: { $0.id == self.selectedID }) else {
      self.selectedID = nodes.first?.id
      return
    }
    let node = nodes[index]
    switch key {
      case .upArrow:
        if index == 0 {
          self.leave()
        } else {
          self.selectedID = nodes[index - 1].id
        }
      case .downArrow:
        self.selectedID = nodes[min(index + 1, nodes.count - 1)].id
      case .rightArrow:
        if node.isFolder {
          self.setExpanded(node.id, true)
        }
      case .leftArrow:
        let folder = AssetCatalog.folder(of: node.path)
        if self.expandedIDs.contains(node.id) {
          self.setExpanded(node.id, false)
        } else if !folder.isEmpty {
          self.selectedID = AssetCatalog.key(folder)
        }
      default:
        break
    }
  }
  #endif

  /// Selects a file or folder, and opens the folders around it.
  private func show(_ path: String) {
    var folder = AssetCatalog.folder(of: path)
    while !folder.isEmpty {
      self.expandedIDs.insert(AssetCatalog.key(folder))
      folder = AssetCatalog.folder(of: folder)
    }
    self.selectedID = AssetCatalog.key(path)
  }

  /// The folder that new files get into: the selected one, or the one with the selected file
  private var targetFolder: String {
    guard let node = self.selectedID.flatMap({ self.model.workbook.assets.node($0) }) else {
      return ""
    }
    return self.folder(for: node)
  }

  // MARK: - Dragging

  private var dropTypes: [UTType] {
    return self.isEditable ? [.lispSheetsAsset, .fileURL, .data] : []
  }

  private func drop(_ providers: [NSItemProvider], into folder: String) -> Bool {
    self.targetID = nil
    if let asset = DroppedItems.asset(providers) {
      self.perform {
        if let asset = try await asset.value?.checked(for: self.model),
           let node = self.model.workbook.assets.node(AssetCatalog.key(asset.path)) {
          try self.move(node, to: folder)
        }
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
      if let name = node.entry?.name, TableReader.source(forAsset: name) != nil {
        Button("New Table", systemImage: "tablecells") {
          self.addTable(name)
        }
        Divider()
      }
      Button("Rename", systemImage: "pencil") {
        self.rename(node.id)
      }
      Button("Duplicate", systemImage: "plus.square.on.square") {
        self.attempt {
          self.show(try self.model.duplicateAsset(at: node.path))
        }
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
        Button("New Folder") {
          self.addFolder(for: node)
        }
      }
      if !node.isFolder {
        Button("Replace…", systemImage: "arrow.triangle.2.circlepath") {
          self.commands.chooseReplacement(of: node)
        }
      }
      if let entry = node.entry {
        Button(entry.isLocked ? "Unlock" : "Lock",
               systemImage: entry.isLocked ? "lock.open" : "lock") {
          self.commands.setLocked(!entry.isLocked, node, self.model)
        }
      }
    }
    .disabled(!self.isEditable)
    Button("Copy Path", systemImage: "doc.on.clipboard") {
      CellClipboard.write(text: node.path)
    }
    if !node.isFolder {
      Button("Export…", systemImage: "square.and.arrow.up") {
        self.commands.export(node, self.model)
      }
    }
    Divider()
    Button("Delete", systemImage: "trash", role: .destructive) {
      self.commands.delete(node, self.model)
    }
    .disabled(!self.isEditable)
  }

  /// Adds a folder to the selected one, and lets the user enter its name.
  private func addFolder() {
    let path = self.newFolderPath(in: self.targetFolder)
    self.attempt {
      try self.model.addAssetFolder(path)
      self.show(path)
      self.rename(AssetCatalog.key(path))
    }
  }

  /// Moves something into a new folder next to it, and lets the user enter the name of the folder.
  private func addFolder(for node: AssetNode) {
    let path = self.newFolderPath(in: AssetCatalog.folder(of: node.path))
    self.attempt {
      try self.move(node, to: path)
      self.rename(AssetCatalog.key(path))
    }
  }

  private func newFolderPath(in folder: String) -> String {
    let assets = self.model.workbook.assets
    return AssetCatalog.path(String(localized: "New Folder"), in: folder)
      .unusedName(hasExtension: false) { assets.contains($0) }
  }

  /// Shows a text field instead of the name.
  private func rename(_ id: String) {
    self.commit()
    self.selectedID = id
    self.renamedID = id
  }

  /// `name` is nil if the user has cancelled this.
  private func finishRenaming(_ node: AssetNode, _ name: String?) {
    // The user may have started to rename something else
    if self.renamedID == node.id {
      self.renamedID = nil
    }
    let name = name?.trimmingCharacters(in: .whitespaces) ?? ""
    if !name.isEmpty && name != node.name {
      let folder = AssetCatalog.folder(of: node.path)
      let selectedID = self.selectedID
      self.attempt {
        try self.move(node, toPath: AssetCatalog.path(name, in: folder))
        // The user may have clicked something else
        if selectedID != node.id {
          self.selectedID = selectedID
        }
      }
    }
  }

  private func move(_ node: AssetNode, to folder: String) throws {
    try self.move(node, toPath: AssetCatalog.path(node.name, in: folder))
  }

  private func move(_ node: AssetNode, toPath path: String) throws {
    self.leftUses = try self.model.moveAsset(at: node.path, to: path)
    // Open folders stay open
    self.expandedIDs = Set(self.expandedIDs.map { id in
      AssetCatalog.isPath(id, in: node.path) ?
        AssetCatalog.key(AssetCatalog.path(id, movedFrom: node.path, to: path)) : id
    })
    self.show(path)
  }

  private func add(_ files: [ImportedFile], to folder: String) {
    self.perform {
      if let path = try self.model.addAssets(files, toFolder: folder).first {
        self.show(path)
      }
    }
  }

  /// Performs a change right away, so that the list never shows the old state again.
  private func attempt(_ action: () throws -> Void) {
    do {
      try action()
    } catch {
      self.commands.error = error.localizedDescription
    }
  }

  private func perform(_ action: @escaping () async throws -> Void) {
    Task {
      do {
        try await action()
      } catch {
        self.commands.error = error.localizedDescription
      }
    }
  }
}

#if os(macOS)
///
/// Handles the keys of the sidebar. A list that can have the focus itself does not get it inside
/// of the sidebar, and `onKeyPress` may still call the closure from before the last update, which
/// has an old selection. So each update of a view sets its action here.
///
final class SidebarKeys {
  /// Handles a key while the sidebar has the focus
  var action: (KeyEquivalent) -> KeyPress.Result = { _ in .ignored }
  /// Handles a key in the list of the assets, which knows what is visible
  var assetAction: (KeyEquivalent) -> KeyPress.Result = { _ in .ignored }
}
#endif

///
/// A folder that is being opened or closed
///
private struct SlidingFolder: Equatable {
  let token = UUID()
  let id: String
  let isExpanded: Bool
}

///
/// An item of the list
///
private enum AssetItem: Identifiable {
  case row(AssetNode, depth: Int)
  case content(SlidingFolder, [(node: AssetNode, depth: Int)])

  var id: String {
    switch self {
      case .row(let node, _):
        return node.id
      case .content(let folder, _):
        return folder.token.uuidString
    }
  }
}

///
/// The text field for a name in the list of the assets or in the sidebar. The Return key and a
/// click elsewhere change the name, and the Escape key cancels this. On macOS, the text is exactly
/// where the label was, and the frame of the field is around it.
///
struct ItemNameField: View {
  @State var name: String
  let hasExtension: Bool
  let isSelected: Bool
  @FocusState.Binding var focus: WorkbookView.Field?
  let finish: (String?) -> Void

  /// On an iPhone, the assets are in a sheet, in which setting `focus` has no effect
  @FocusState private var isFocused: Bool
  @State private var selection: TextSelection? = nil
  @State private var hadFocus = false
  @State private var isFinished = false

  #if os(macOS)
  var body: some View {
    // This gives the row the height that it has with the label
    Text(verbatim: " ")
      .frame(maxWidth: .infinity, alignment: .leading)
      .accessibilityHidden(true)
      .overlay(alignment: .leadingFirstTextBaseline) {
        self.field
          .textFieldStyle(.plain)
          .focusEffectDisabled()
          // A long name must not go over the frame when it scrolls
          .padding(.horizontal, 2)
          .clipped()
          .padding(.horizontal, -2)
      }
      .background {
        RoundedRectangle(cornerRadius: 4)
          .fill(.background)
          .strokeBorder(.tint)
          .padding(.horizontal, -4)
          .padding(.vertical, -2)
      }
  }
  #else
  var body: some View {
    self.field
      .textFieldStyle(.roundedBorder)
  }
  #endif

  private var field: some View {
    TextField("Name", text: self.$name, selection: self.$selection)
      .labelsHidden()
      .autocorrectionDisabled()
      #if os(iOS)
      .textInputAutocapitalization(.never)
      #endif
      .focused(self.$isFocused)
      .focused(self.$focus, equals: .itemName)
      .onSubmit {
        self.end(self.name)
      }
      .onKeyPress(.escape) {
        self.end(nil)
        return .handled
      }
      .onChange(of: self.isFocused) {
        if self.isFocused {
          self.hadFocus = true
          self.selectName()
        } else if self.hadFocus && !self.isFinished {
          self.isFinished = true
          self.finish(self.name)
        }
      }
      .onChange(of: self.isSelected) {
        // On iOS, a tap on something else does not take the focus away
        if !self.isSelected {
          self.isFocused = false
        }
      }
      .task {
        // The menu that has started this gives the focus back when it closes
        while !self.hadFocus && !Task.isCancelled {
          self.isFocused = true
          try? await Task.sleep(for: .milliseconds(100))
        }
      }
  }

  private func end(_ name: String?) {
    guard !self.isFinished else {
      return
    }
    self.isFinished = true
    #if os(macOS)
    self.focus = .sidebar
    #else
    self.isFocused = false
    #endif
    self.finish(name)
  }

  /// Selects the name without its extension.
  private func selectName() {
    let base = self.hasExtension ? (self.name as NSString).deletingPathExtension : self.name
    Task {
      // macOS selects the whole text when the field gets the focus
      if self.name.hasPrefix(base) {
        self.selection = TextSelection(range: self.name.startIndex..<self.name.index(
          self.name.startIndex, offsetBy: base.count))
      }
    }
  }
}

///
/// The selected asset: a picture if it is an image, and where the workbook uses it
///
struct AssetDetails: View {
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
  @State private var uses: [NameUse]? = nil

  /// The functions of this view must not capture the workbook. Otherwise, SwiftUI compares all
  /// cells with the previous ones after each edit.
  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      #if os(iOS)
      if self.node.entry != nil && AssetIcon.isImage(self.node) {
        AssetIcon(node: self.node, size: 120, model: self.model)
          .frame(maxWidth: .infinity)
      }
      #endif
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
struct AssetIcon: View {
  let node: AssetNode
  let size: CGFloat
  let model: WorkbookModel

  /// The rows are created again when a folder is opened or closed. Images must not flicker then.
  private static let thumbnails = NSCache<NSString, CGImage>()

  @State private var image: CGImage? = nil

  /// Assets whose data has not been read yet have no digest.
  private var key: NSString {
    let entry = self.node.entry
    let content = entry?.digest ??
      "\(self.model.id) \(entry?.name ?? "") \(entry?.size ?? 0)"
    return "\(content) \(Int(self.size))" as NSString
  }

  var body: some View {
    Group {
      if let image = AssetIcon.thumbnails.object(forKey: self.key) ?? self.image {
        Image(decorative: image, scale: 1)
          .resizable()
          .aspectRatio(contentMode: .fit)
      } else {
        Image(systemName: AssetIcon.symbol(for: self.node))
          .foregroundStyle(.secondary)
      }
    }
    .frame(width: self.size, height: self.size)
    .task(id: self.node.entry) {
      guard let entry = self.node.entry, AssetIcon.isImage(self.node) else {
        return
      }
      guard AssetIcon.thumbnails.object(forKey: self.key) == nil else {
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
        if let image {
          AssetIcon.thumbnails.setObject(image, forKey: self.key)
        }
      }
    }
  }

  static func isImage(_ node: AssetNode) -> Bool {
    let type = UTType(filenameExtension: (node.name as NSString).pathExtension)
    return node.entry != nil && (type?.conforms(to: .image) ?? false)
  }

  static func symbol(for node: AssetNode) -> String {
    return node.isFolder ? "folder" : AssetIcon.symbol(forFile: node.name)
  }

  /// Returns the symbol for the type of a file. The system does not know all extensions, and apps can
  /// declare types of their own for them.
  static func symbol(forFile name: String) -> String {
    let pathExtension = (name as NSString).pathExtension.lowercased()
    let type = UTType(filenameExtension: pathExtension)
    if type?.conforms(to: .image) ?? false {
      return "photo"
    } else if EngineWorkbook.syntax(ofAsset: name) != nil {
      return "ellipsis.curlybraces"
    }
    switch pathExtension {
      case "md", "markdown":
        return "text.page"
      case "rtf", "rtfd", "doc", "docx", "dot", "dotx", "odt", "ott", "pages":
        return "richtext.page"
      case "zip":
        return "zipper.page"
      case "sqlite", "sqlite3", "db":
        return "cylinder"
      case "csv", "tsv", "tab", "json", "yaml", "yml", "txt", "log":
        return "text.document"
      default:
        return type?.conforms(to: .text) ?? false ? "text.document" : "document"
    }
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

extension Workbook {

  /// Describes the place for the user.
  func title(of use: NameUse) -> String {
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
      case .viewCode(let sheet, let id):
        let sheet = self[sheet: sheet]
        let name = "\(sheet?.name ?? "").\(sheet?.views.first { $0.id == id }?.name ?? "")"
        return String(localized: "Row invariant of the view \(name)")
      case .code(let part):
        return self.title(of: part)
    }
  }
}

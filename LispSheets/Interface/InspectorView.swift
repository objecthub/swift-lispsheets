//
//  InspectorView.swift
//  LispSheets
//

#if os(macOS)
import LispKitCS
import QuickLookUI
import SwiftUI
import UniformTypeIdentifiers

///
/// The inspector of an initializer, a program or a library
///
struct ProgramInspector: View {
  let model: WorkbookModel
  let draft: ProgramDraft
  let part: WorkbookBundle.Part
  let isEditable: Bool

  @State private var error: String? = nil

  var body: some View {
    let syntax = self.model.workbook.code(of: self.part).syntax
    Form {
      Section("Program") {
        LabeledContent("Name") {
          Text(verbatim: self.model.workbook.title(of: self.part))
        }
        if let syntax {
          Picker("Syntax", selection: Binding { syntax } set: { self.set($0) }) {
            Text(verbatim: "CS").tag(CSSyntax.cs)
            Text(verbatim: "LispKit").tag(CSSyntax.lispkit)
          }
          .disabled(!self.isEditable)
        } else {
          LabeledContent("Syntax") {
            Text(verbatim: "LispKit")
          }
        }
        if let error = self.error {
          Text(verbatim: error)
            .font(.caption)
            .foregroundStyle(.red)
        }
      }
      if let error = self.model.error(of: self.part) {
        Section("Error of the Last Run") {
          Text(verbatim: error)
            .font(.callout.monospaced())
            .foregroundStyle(.red)
            .textSelection(.enabled)
        }
      }
    }
    .formStyle(.grouped)
    // The material of the inspector is visible instead
    .scrollContentBackground(.hidden)
  }

  private func set(_ syntax: CSSyntax) {
    do {
      try self.draft.commit(to: self.model)
      try self.model.setSource(self.model.workbook.code(of: self.part).source, syntax: syntax,
                               of: self.part)
      self.error = nil
    } catch {
      self.error = error.localizedDescription
    }
  }
}

///
/// The inspector of an asset
///
struct AssetInspector: View {
  let model: WorkbookModel
  let draft: AssetDraft
  let node: AssetNode
  let isEditable: Bool
  let select: (SheetID, CellPosition) -> Void

  @State private var commands = AssetCommands()

  var body: some View {
    let folder = AssetCatalog.folder(of: self.node.path)
    ScrollView {
      VStack(alignment: .leading, spacing: 12) {
        if let entry = self.node.entry {
          AssetPreview(model: self.model, entry: entry)
            .frame(maxWidth: .infinity)
            .frame(height: 220)
            .clipShape(.rect(cornerRadius: 6))
        }
        VStack(alignment: .leading, spacing: 2) {
          Text(verbatim: self.node.name)
            .font(.headline)
          Text(verbatim: self.summary)
            .font(.caption)
            .foregroundStyle(.secondary)
          if !folder.isEmpty {
            Label(folder, systemImage: "folder")
              .font(.caption)
              .foregroundStyle(.secondary)
          }
        }
        .textSelection(.enabled)
        if let entry = self.node.entry {
          VStack(alignment: .leading, spacing: 2) {
            Toggle("Locked", isOn: Binding { entry.isLocked } set: {
              self.commands.setLocked($0, self.node, self.model)
            })
            .toggleStyle(.switch)
            .controlSize(.small)
            .disabled(!self.isEditable)
            Text("A locked file cannot be changed by programs, in its tables or as text.")
              .font(.caption)
              .foregroundStyle(.secondary)
          }
        }
        if let entry = self.node.entry, entry.canHaveEncoding {
          EncodingSelector(model: self.model, draft: self.draft, entry: entry,
                           isEditable: self.isEditable, commands: self.commands)
            .id(entry.name)
        }
        AssetDetails(model: self.model, node: self.node, select: self.select)
        Divider()
        self.buttons
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding()
    }
    .assetDialogs(self.commands, self.model)
  }

  private var buttons: some View {
    HStack {
      if !self.node.isFolder {
        Button("Replace…") {
          self.commands.chooseReplacement(of: self.node)
        }
        .disabled(!self.isEditable)
        .fileImporter(isPresented: self.$commands.importsReplacement,
                      allowedContentTypes: [.item]) { result in
          self.commands.replace(with: result, self.model)
        }
        Button("Export…") {
          self.commands.export(self.node, self.model)
        }
      }
      Spacer()
      Button("Delete", role: .destructive) {
        self.commands.delete(self.node, self.model)
      }
      .disabled(!self.isEditable)
    }
  }

  /// The kind and the size of a file, or the number of files in a folder
  private var summary: String {
    guard let entry = self.node.entry else {
      let count = self.model.workbook.assets.entries(at: self.node.path).count
      return String(localized: "Folder with \(count) files")
    }
    let type = UTType(filenameExtension: (entry.name as NSString).pathExtension)
    let size = entry.size.map { Int64($0).formatted(.byteCount(style: .file)) }
    return [type?.localizedDescription, size].compactMap { $0 }.joined(separator: ", ")
  }
}

///
/// Chooses how a text file is read. The bytes of the file stay the same. It is empty if the file is
/// not text.
///
private struct EncodingSelector: View {
  let model: WorkbookModel
  let draft: AssetDraft
  let entry: AssetCatalog.Entry
  let isEditable: Bool
  let commands: AssetCommands

  /// The encoding that the file seems to have
  @State private var detected: TextEncoding? = nil

  private struct Version: Hashable {
    let size: Int?
    let digest: String?
  }

  var body: some View {
    let tables = self.model.modifiedTables(ofAssetsAt: self.entry.name)
    VStack(alignment: .leading, spacing: 4) {
      if self.detected != nil || self.entry.encoding != nil {
        Picker("Encoding", selection: Binding { self.entry.encoding } set: { self.set($0) }) {
          Text(self.detected.map { "Automatic (\($0.shortTitle))" } ?? "Automatic")
            .tag(TextEncoding?.none)
          Divider()
          ForEach(TextEncoding.allCases, id: \.self) { encoding in
            Text(verbatim: encoding.title)
              .tag(Optional(encoding))
          }
        }
        .controlSize(.small)
        .disabled(!self.isEditable || !tables.isEmpty)
        if let table = tables.first {
          self.caption("""
            The table \(self.model.fullName(ofTable: table)) has unsaved changes. Save or discard \
            them to change the encoding.
            """)
        } else {
          self.caption("""
            How the text of the file is read and written. Choosing another encoding does not change \
            the file.
            """)
        }
        if let used = self.entry.encoding ?? self.detected, used != .utf8 {
          Button("Convert to UTF-8") {
            self.convert()
          }
          .controlSize(.small)
          .disabled(!self.isEditable || self.entry.isLocked || !tables.isEmpty)
          .help(self.entry.isLocked ? "Unlock the file to convert it" :
                  "Write the file in UTF-8, which has all characters")
        }
      }
    }
    .task(id: Version(size: self.entry.size, digest: self.entry.digest)) {
      let (name, assets) = (self.entry.name, self.model.assets)
      let detected = await Task.detached {
        (try? assets.data(ofAsset: name)).flatMap { TextEncoding.detect($0) }
      }.value
      if !Task.isCancelled {
        self.detected = detected
      }
    }
  }

  private func caption(_ text: LocalizedStringKey) -> some View {
    Text(text)
      .font(.caption)
      .foregroundStyle(.secondary)
      .fixedSize(horizontal: false, vertical: true)
  }

  private func set(_ encoding: TextEncoding?) {
    self.commands.attempt {
      // This text was typed with the old encoding
      try self.draft.commit(to: self.model)
      try self.model.setEncoding(encoding, ofAsset: self.entry.name)
    }
  }

  private func convert() {
    self.commands.attempt {
      try self.draft.convertToUTF8(self.entry, self.model)
    }
  }
}

///
/// The preview of a file with Quick Look, which needs a copy of the asset
///
private struct AssetPreview: View {
  let model: WorkbookModel
  let entry: AssetCatalog.Entry

  /// Deletes the copies when the preview is no longer visible
  @State private var files = AssetFiles()
  @State private var url: URL? = nil
  @State private var hasFailed = false

  /// Locking does not change the preview.
  private struct Version: Hashable {
    let name: String
    let size: Int?
    let digest: String?
    let encoding: TextEncoding?
  }

  var body: some View {
    ZStack {
      if let url = self.url {
        QuickLookView(url: url)
          .id(url)
      } else if self.hasFailed {
        ContentUnavailableView("No Preview", systemImage: "eye.slash")
      }
    }
    .task(id: Version(name: self.entry.name, size: self.entry.size, digest: self.entry.digest,
                      encoding: self.entry.encoding)) {
      let (entry, files, assets) = (self.entry, self.files, self.model.assets)
      let url = await Task.detached {
        try? files.copy(of: entry) {
          let data = try assets.data(ofAsset: entry.name)
          // Quick Look would guess the encoding
          guard entry.canHaveEncoding, !entry.declaresEncoding,
                let (text, file) = try? data.convertedToUTF8(from: entry.encoding),
                file != nil else {
            return data
          }
          return Data([0xEF, 0xBB, 0xBF]) + text
        }
      }.value
      if !Task.isCancelled {
        self.url = url
        self.hasFailed = url == nil
      }
    }
  }
}

private struct QuickLookView: NSViewRepresentable {
  let url: URL

  func makeNSView(context: Context) -> NSView {
    guard let view = QLPreviewView(frame: .zero, style: .compact) else {
      return NSView()
    }
    view.autostarts = false
    // Otherwise, it closes itself with the window, and SwiftUI closes it again
    view.shouldCloseWithWindow = false
    view.previewItem = self.url as NSURL
    return view
  }

  func updateNSView(_ view: NSView, context: Context) {}

  static func dismantleNSView(_ view: NSView, coordinator: ()) {
    (view as? QLPreviewView)?.close()
  }
}
#endif

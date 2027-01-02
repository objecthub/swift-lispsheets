//
//  TableChanges.swift
//  LispSheets
//

import Foundation

///
/// What the user has changed in the rows of a table and not saved in its source yet. It belongs to
/// the document, which can be closed and opened again meanwhile.
///
/// Rows are found by their place in the version of the source from which the table was loaded, and
/// not by their place in the table. The values are texts as the source contains them: the text of a
/// field in a CSV file, or a literal in a JSON file.
///
nonisolated struct TableChanges: Hashable, Sendable {

  /// Where a row comes from
  nonisolated enum Row: Hashable, Sendable {
    /// A record of the source, counted from 0. The line with the names of the columns is none.
    case record(Int)
    /// A new row, counted from 0
    case added(Int)
  }

  /// The digest of the data that the user has changed
  let base: String

  /// This data. It is only known in a document if the file has changed meanwhile.
  var data: Data? = nil

  /// How this data is read as text; nil if this is detected (see `AssetCatalog.Entry`)
  var encoding: TextEncoding? = nil

  /// The new values of records, by the names of the columns in the source
  private(set) var records: [Int: [String: String]] = [:]

  /// The values of new rows, which follow after the last record
  private(set) var added: [[String: String]] = []

  /// The records that the user has deleted
  private(set) var deleted: Set<Int> = []

  var unknown = UnknownFields()

  init(base: String) {
    self.base = base
  }

  var isEmpty: Bool {
    return self.records.isEmpty && self.added.isEmpty && self.deleted.isEmpty && self.unknown.isEmpty
  }

  /// The new values of a row
  subscript(row: Row) -> [String: String] {
    switch row {
      case .record(let index):
        return self.records[index] ?? [:]
      case .added(let index):
        return self.added.indices.contains(index) ? self.added[index] : [:]
    }
  }

  /// The rows that have new values
  var rows: [Row] {
    return self.records.keys.map { .record($0) } + self.added.indices.map { .added($0) }
  }

  /// Sets a new value, or removes it if `text` is nil.
  mutating func set(_ text: String?, row: Row, column: String) {
    switch row {
      case .record(let index):
        self.records[index, default: [:]][column] = text
        if self.records[index]?.isEmpty ?? false {
          self.records[index] = nil
        }
      case .added(let index):
        self.added[index][column] = text
    }
  }

  mutating func addRow(_ values: [String: String] = [:]) {
    self.added.append(values)
  }

  mutating func delete(_ rows: Set<Row>) {
    var isKept = Array(repeating: true, count: self.added.count)
    for row in rows {
      switch row {
        case .record(let index):
          self.records[index] = nil
          self.deleted.insert(index)
        case .added(let index):
          isKept[index] = false
      }
    }
    self.added = zip(self.added, isKept).filter(\.1).map(\.0)
  }
}

nonisolated extension TableChanges {

  init(_ message: ProtoTableChanges) throws {
    guard !message.base.isEmpty else {
      throw FormatError("the version of the source is missing")
    }
    self.init(base: message.base)
    self.data = message.hasFile ? message.file : nil
    self.encoding = TextEncoding(rawValue: message.encoding)
    for record in message.records {
      for field in record.fields {
        self.set(field.text, row: .record(Int(record.index)), column: field.column)
      }
    }
    for row in message.added {
      self.addRow(Dictionary(row.fields.map { ($0.column, $0.text) }) { $1 })
    }
    self.deleted = Set(message.deleted.map { Int($0) })
    self.unknown = UnknownFields(message.withUnknownFields)
  }

  var message: ProtoTableChanges {
    func fields(_ values: [String: String]) -> [ProtoTableChanges.Field] {
      return values.sorted { $0.key < $1.key }.map { column, text in
        var field = ProtoTableChanges.Field()
        field.column = column
        field.text = text
        return field
      }
    }
    var message = self.unknown.message(ProtoTableChanges.self)
    message.base = self.base
    if let data = self.data {
      message.file = data
    }
    message.records = self.records.sorted { $0.key < $1.key }.map { index, values in
      var record = ProtoTableChanges.Record()
      record.index = UInt32(index)
      record.fields = fields(values)
      return record
    }
    message.added = self.added.map { values in
      var row = ProtoTableChanges.Added()
      row.fields = fields(values)
      return row
    }
    message.deleted = self.deleted.sorted().map { UInt32($0) }
    message.encoding = self.encoding?.rawValue ?? ""
    return message
  }
}

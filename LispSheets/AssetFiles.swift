//
//  AssetFiles.swift
//  LispSheets
//
//  Created by Matthias Zenger on 25/12/2026.
//  Copyright © 2026 Matthias Zenger. All rights reserved.
//
//  Licensed under the Apache License, Version 2.0 (the "License");
//  you may not use this file except in compliance with the License.
//  You may obtain a copy of the License at
//
//      http://www.apache.org/licenses/LICENSE-2.0
//
//  Unless required by applicable law or agreed to in writing, software
//  distributed under the License is distributed on an "AS IS" BASIS,
//  WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
//  See the License for the specific language governing permissions and
//  limitations under the License.
//

import Foundation
import LispKit
import SQLite3

///
/// Private files with the data of assets, for libraries that need the path of a file, e.g.
/// `(lispkit sqlite)`. Only the assets that code asks for are copied. The files are in a temporary
/// folder, which is removed together with the engine of the workbook.
///
nonisolated final class AssetFiles {

  /// Tells whether a file was changed
  nonisolated fileprivate struct Stamp: Equatable {
    let number: Int?
    let size: Int?
    let date: Date?

    /// Returns nil if there is no such file.
    init?(_ url: URL) {
      let attributes = try? FileManager.default.attributesOfItem(
        atPath: url.path(percentEncoded: false))
      guard let attributes, attributes[.type] as? FileAttributeType == .typeRegular else {
        return nil
      }
      self.number = attributes[.systemFileNumber] as? Int
      self.size = attributes[.size] as? Int
      self.date = attributes[.modificationDate] as? Date
    }
  }

  ///
  /// A file that a program can change or create
  ///
  nonisolated struct File {
    /// The name of the asset
    let name: String
    /// The file is in a folder of its own, since SQLite creates further files next to it
    let url: URL

    /// Differs if the file has changed
    nonisolated struct State: Equatable, CustomStringConvertible {
      fileprivate let file: Stamp?
      /// SQLite can keep recent changes in a second file
      fileprivate let log: Stamp?

      var description: String {
        return [self.file, self.log].map { stamp in
          stamp.map {
            "\($0.number ?? 0) \($0.size ?? 0) \($0.date?.timeIntervalSinceReferenceDate ?? 0)"
          } ?? "-"
        }.joined(separator: " ")
      }
    }

    /// The state of the file when it had the data of the asset
    private var state = State(file: nil, log: nil)

    fileprivate init(name: String, url: URL) {
      self.name = name
      self.url = url
    }

    private func companion(_ suffix: String) -> URL {
      return self.url.deletingLastPathComponent()
        .appending(path: self.url.lastPathComponent + suffix, directoryHint: .notDirectory)
    }

    var exists: Bool {
      return Stamp(self.url) != nil
    }

    var currentState: State {
      let log = Stamp(self.companion("-wal"))
      // Reading a database can create an empty log
      return State(file: Stamp(self.url), log: log?.size == 0 ? nil : log)
    }

    /// Returns the content of the file.
    func data() throws -> Data {
      return try AssetFiles.data(of: self.url, name: self.name)
    }

    /// Replaces the file, or removes it if `data` is nil.
    mutating func write(_ data: Data?) throws {
      for suffix in ["-wal", "-shm", "-journal"] {
        try? FileManager.default.removeItem(at: self.companion(suffix))
      }
      if let data {
        try data.write(to: self.url, options: .atomic)
      } else if self.exists {
        try FileManager.default.removeItem(at: self.url)
      }
      self.state = self.currentState
    }

    /// Returns the data of the file if it was changed since the last call. If the program has
    /// removed the file, the asset stays as it is.
    mutating func changedData() throws -> Data? {
      // If the file changes while it is read, it is read again the next time
      let state = self.currentState
      guard state.file != nil && state != self.state else {
        return nil
      }
      let data = try self.data()
      self.state = state
      return data
    }

    func remove() {
      try? FileManager.default.removeItem(at: self.url.deletingLastPathComponent())
    }
  }

  private let folder = FileManager.default.temporaryDirectory
    .appending(path: "LispSheets-\(UUID().uuidString)", directoryHint: .isDirectory)

  private let lock = NSLock()

  /// The number of files that were created
  private var count = 0

  /// The files that are only for reading, by the keys of the assets
  private var copies: [String: (entry: AssetCatalog.Entry, url: URL)] = [:]

  deinit {
    try? FileManager.default.removeItem(at: self.folder)
  }

  /// Returns a file that is only for reading. There is one for each asset. It is replaced when the
  /// asset has changed.
  func copy(of entry: AssetCatalog.Entry, data: () throws -> Data) throws -> URL {
    let key = AssetCatalog.key(entry.name)
    // Programs can have several threads
    return try self.lock.withLock {
      if let copy = self.copies[key] {
        if copy.entry.hasSameData(as: entry),
           FileManager.default.fileExists(atPath: copy.url.path(percentEncoded: false)) {
          return copy.url
        }
        self.copies[key] = nil
        try? FileManager.default.removeItem(at: copy.url.deletingLastPathComponent())
      }
      let url = try self.makeURL(forAsset: entry.name)
      try data().write(to: url)
      try FileManager.default.setAttributes([.posixPermissions: 0o444],
                                            ofItemAtPath: url.path(percentEncoded: false))
      self.copies[key] = (entry, url)
      return url
    }
  }

  /// Returns a file for a program that can change it. It does not exist yet.
  func makeFile(forAsset name: String) throws -> File {
    return File(name: name, url: try self.lock.withLock { try self.makeURL(forAsset: name) })
  }

  private func makeURL(forAsset name: String) throws -> URL {
    self.count += 1
    let folder = self.folder.appending(path: String(self.count), directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder.appending(path: name.split(separator: "/").last.map { String($0) } ?? "Asset",
                            directoryHint: .notDirectory)
  }

  // MARK: - Reading files

  private static let databaseHeader = Data("SQLite format 3\0".utf8)

  private static func data(of url: URL, name: String) throws -> Data {
    let file = try FileHandle(forReadingFrom: url)
    let header = try file.read(upToCount: self.databaseHeader.count)
    try file.close()
    return header == self.databaseHeader ? try self.data(ofDatabase: url, name: name) :
      try Data(contentsOf: url)
  }

  /// Returns the data of a database that the program may still use. Changes that are not committed
  /// yet are left out.
  private static func data(ofDatabase url: URL, name: String) throws -> Data {
    let copy = url.deletingLastPathComponent()
      .appending(path: UUID().uuidString, directoryHint: .notDirectory)
    defer {
      try? FileManager.default.removeItem(at: copy)
    }
    try self.backUp(url, to: copy, name: name)
    return try Data(contentsOf: copy)
  }

  /// The copy is complete when its connection is closed, i.e. when this method returns.
  private static func backUp(_ url: URL, to copy: URL, name: String) throws {
    var source: OpaquePointer? = nil
    var target: OpaquePointer? = nil
    defer {
      sqlite3_close_v2(target)
      sqlite3_close_v2(source)
    }
    func failure(_ database: OpaquePointer?) -> RuntimeError {
      return .custom("error", "the database $0 cannot be saved: $1",
                     [.makeString(name), .makeString(String(cString: sqlite3_errmsg(database)))])
    }
    guard sqlite3_open_v2(url.path(percentEncoded: false), &source, SQLITE_OPEN_READWRITE,
                          nil) == SQLITE_OK else {
      throw failure(source)
    }
    guard sqlite3_open_v2(copy.path(percentEncoded: false), &target,
                          SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK,
          let backup = sqlite3_backup_init(target, "main", source, "main") else {
      throw failure(target)
    }
    let result = sqlite3_backup_step(backup, -1)
    sqlite3_backup_finish(backup)
    guard result == SQLITE_DONE else {
      throw RuntimeError.custom("error", "the database $0 cannot be saved: $1",
                                [.makeString(name),
                                 .makeString(String(cString: sqlite3_errstr(result)))])
    }
  }
}

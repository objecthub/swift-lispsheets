//
//  UnknownFields.swift
//  LispSheets
//

import Foundation
import SwiftProtobuf

///
/// Content of a document that this version of the app does not know. It is kept, so that saving
/// a document of a newer version loses nothing.
///
nonisolated struct UnknownFields: Hashable, Sendable {

  /// The encoded message with only the unknown content
  private var data = Data()

  init() {}

  /// Keeps the content of `rest`, which is a message without the content that the app knows.
  init<M: Message & Equatable>(_ rest: M) {
    if rest != M() {
      self.data = rest.data
    }
  }

  var isEmpty: Bool {
    return self.data.isEmpty
  }

  /// Returns a message with the unknown content, to which the known content is added.
  func message<M: Message>(_ type: M.Type = M.self) -> M {
    return self.isEmpty ? M() : (try? M(reading: self.data)) ?? M()
  }
}

nonisolated struct FormatError: LocalizedError, Hashable {
  let message: String

  init(_ message: String) {
    self.message = message
  }

  var errorDescription: String? {
    return self.message
  }
}

nonisolated extension Message {

  /// Messages of values can be nested three times as deeply as the values.
  private static var options: BinaryDecodingOptions {
    var options = BinaryDecodingOptions()
    options.messageDepthLimit = 4 * CellValue.maxDepth
    return options
  }

  /// Reads a message. Throws a `FormatError` if `data` has another format.
  init(reading data: Data) throws {
    do {
      try self.init(serializedBytes: data, options: Self.options)
    } catch {
      throw FormatError("the file is damaged or has another format")
    }
  }

  /// The encoded message. Equal messages give the same bytes, since the format has no maps.
  var data: Data {
    // This only fails for messages with required fields, which the format does not have
    return (try? self.serializedData()) ?? Data()
  }

  /// A message with only those fields that this version of the app does not know
  var withUnknownFields: Self {
    var message = Self()
    message.unknownFields = self.unknownFields
    return message
  }
}

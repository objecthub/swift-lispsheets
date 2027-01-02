//
//  TextEncoding.swift
//  LispSheets
//

import Foundation
import UniformTypeIdentifiers

///
/// An encoding of text files. The raw values are the names that IANA has registered; they are stored
/// in documents.
///
nonisolated enum TextEncoding: String, CaseIterable, Sendable {
  case utf8 = "UTF-8"
  case utf16LittleEndian = "UTF-16LE"
  case utf16BigEndian = "UTF-16BE"
  case windows1252 = "windows-1252"
  case isoLatin1 = "ISO-8859-1"
  case isoLatin9 = "ISO-8859-15"
  case macRoman = "macintosh"
  case windows1250 = "windows-1250"
  case windows1251 = "windows-1251"
  case shiftJIS = "Shift_JIS"
  case eucJP = "EUC-JP"
  case gb18030 = "GB18030"
  case big5 = "Big5"
  case eucKR = "EUC-KR"

  /// The name for the user
  var title: String {
    switch self {
      case .utf8:
        return "UTF-8"
      case .utf16LittleEndian:
        return "UTF-16 LE"
      case .utf16BigEndian:
        return "UTF-16 BE"
      case .windows1252:
        return String(localized: "Western (Windows-1252)")
      case .isoLatin1:
        return String(localized: "Western (ISO Latin 1)")
      case .isoLatin9:
        return String(localized: "Western (ISO Latin 9)")
      case .macRoman:
        return String(localized: "Western (Mac Roman)")
      case .windows1250:
        return String(localized: "Central European (Windows-1250)")
      case .windows1251:
        return String(localized: "Cyrillic (Windows-1251)")
      case .shiftJIS:
        return String(localized: "Japanese (Shift JIS)")
      case .eucJP:
        return String(localized: "Japanese (EUC-JP)")
      case .gb18030:
        return String(localized: "Simplified Chinese (GB 18030)")
      case .big5:
        return String(localized: "Traditional Chinese (Big5)")
      case .eucKR:
        return String(localized: "Korean (EUC-KR)")
    }
  }

  /// The name without the languages, e.g. `Windows-1252`
  var shortTitle: String {
    guard let start = self.title.lastIndex(of: "("), self.title.hasSuffix(")") else {
      return self.title
    }
    return String(self.title[self.title.index(after: start)...].dropLast())
  }

  private var encoding: String.Encoding {
    func make(_ encoding: CFStringEncodings) -> String.Encoding {
      return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
        CFStringEncoding(encoding.rawValue)))
    }
    switch self {
      case .utf8:
        return .utf8
      case .utf16LittleEndian:
        return .utf16LittleEndian
      case .utf16BigEndian:
        return .utf16BigEndian
      case .windows1252:
        return .windowsCP1252
      case .isoLatin1:
        return .isoLatin1
      case .isoLatin9:
        return make(.isoLatin9)
      case .macRoman:
        return .macOSRoman
      case .windows1250:
        return .windowsCP1250
      case .windows1251:
        return .windowsCP1251
      case .shiftJIS:
        return .shiftJIS
      case .eucJP:
        return .japaneseEUC
      case .gb18030:
        return make(.GB_18030_2000)
      case .big5:
        return make(.big5)
      case .eucKR:
        return make(.EUC_KR)
    }
  }

  /// The bytes with which a file can start to show that it has this encoding
  fileprivate var mark: [UInt8] {
    switch self {
      case .utf8:
        return [0xEF, 0xBB, 0xBF]
      case .utf16LittleEndian:
        return [0xFF, 0xFE]
      case .utf16BigEndian:
        return [0xFE, 0xFF]
      default:
        return []
    }
  }

  private var isUnicode: Bool {
    return [.utf8, .utf16LittleEndian, .utf16BigEndian].contains(self)
  }

  func canEncode(_ text: String) -> Bool {
    return self.isUnicode || text.utf8.allSatisfy { $0 < 0x80 } ||
      text.canBeConverted(to: self.encoding)
  }

  /// Returns nil if the bytes are not text in this encoding.
  fileprivate func decode(_ data: Data) -> String? {
    if self == .utf8 {
      return String(validating: data, as: UTF8.self)
    }
    // Foundation ignores a byte that is left
    guard !self.isUnicode || data.count.isMultiple(of: 2) else {
      return nil
    }
    return String(data: data, encoding: self.encoding)
  }

  fileprivate func encode(_ text: String) -> Data? {
    return self == .utf8 ? Data(text.utf8) : text.data(using: self.encoding)
  }

  // MARK: - Detection

  /// Returns the encoding that a file seems to have, or nil if it is not text. An empty file and one
  /// with only ASCII characters are UTF-8.
  static func detect(_ data: Data) -> TextEncoding? {
    for encoding in [TextEncoding.utf8, .utf16LittleEndian, .utf16BigEndian]
        where data.starts(with: encoding.mark) {
      return encoding.decode(data.dropFirst(encoding.mark.count)) == nil ? nil : encoding
    }
    // `contains` is slow for large files
    if data.withUnsafeBytes({ $0.count > 0 && memchr($0.baseAddress!, 0, $0.count) != nil }) {
      return self.detectUTF16(data)
    }
    guard let first = self.firstNonASCII(data) else {
      return self.isBinary(data) ? nil : .utf8
    }
    if String(validating: data, as: UTF8.self) != nil {
      return .utf8
    }
    guard !self.isBinary(data) else {
      return nil
    }
    let sample = self.sample(of: data, at: first)
    let best = self.latin(sample)
    if !best.isPlausible, let other = self.detectWithSystem(sample), other.decode(data) != nil {
      return other
    }
    // Each sequence of bytes is text in ISO Latin 1
    return [best.encoding, .windows1252, .isoLatin1].first { $0.decode(data) != nil }
  }

  /// In text with UTF-16 that has no mark, one byte of many characters is 0, always the same.
  private static func detectUTF16(_ data: Data) -> TextEncoding? {
    guard data.count.isMultiple(of: 2) else {
      return nil
    }
    var zeros = [0, 0]
    for (index, byte) in data.prefix(65_536).enumerated() where byte == 0 {
      zeros[index % 2] += 1
    }
    let encoding = zeros[1] > zeros[0] ? TextEncoding.utf16LittleEndian : .utf16BigEndian
    guard max(zeros[0], zeros[1]) > 10 * min(zeros[0], zeros[1]),
          let text = encoding.decode(data), !text.utf8.contains(0) else {
      return nil
    }
    return self.isBinary(Data(text.utf8.prefix(65_536))) ? nil : encoding
  }

  private static func firstNonASCII(_ data: Data) -> Data.Index? {
    return data.withUnsafeBytes { bytes in
      var index = 0
      // Eight bytes at once
      while index + 8 <= bytes.count, bytes.loadUnaligned(fromByteOffset: index, as: UInt64.self) &
              0x8080_8080_8080_8080 == 0 {
        index += 8
      }
      while index < bytes.count, bytes[index] < 0x80 {
        index += 1
      }
      return index < bytes.count ? data.startIndex + index : nil
    }
  }

  /// Text has almost no control characters apart from those for lines and tabs.
  private static func isBinary(_ data: Data) -> Bool {
    let start = data.prefix(65_536)
    return start.count { $0 < 0x20 && !(0x09...0x0D).contains($0) } * 100 > start.count
  }

  /// Returns whole lines of a file from the one with the first byte that is not ASCII.
  private static func sample(of data: Data, at index: Int) -> Data {
    let start = data[..<index].lastIndex(of: 0x0A).map { $0 + 1 } ?? data.startIndex
    let sample = data[start...].prefix(65_536)
    guard sample.endIndex < data.endIndex, let end = sample.lastIndex(of: 0x0A) else {
      return Data(sample)
    }
    return Data(sample[...end])
  }

  /// The letters and signs that are common in the languages of an encoding
  private static let latinCharacters: [(TextEncoding, Set<Character>)] = {
    let signs = "€‚„“”‘’«»‹›–—…°§©®™²³½±×·•"
    let western = signs + "ÄÖÜäöüßÀÂÇÈÉÊËÎÏÔÙÛàâçèéêëîïôùûœŒÑÁÍÓÚñáíóúªº¿¡ÃÕãõÅÆØåæøÌÒìòÿ£¥"
    let central = signs + "ÄÖÜäöüßĄĆĘŁŃÓŚŹŻąćęłńóśźżÁČĎÉĚÍŇŘŠŤÚŮÝŽáčďéěíňřšťúůýžĽĹŔÔľĺŕôŐŰőűĂÂÎŞŢăâîşţëË"
    return [(.windows1252, Set(western)), (.isoLatin9, Set(western)), (.macRoman, Set(western)),
            (.windows1250, Set(central))]
  }()

  /// Returns the encoding for languages with Latin letters that fits best. The system often confuses
  /// them. It is not plausible if the result looks like another script.
  private static func latin(_ sample: Data) -> (encoding: TextEncoding, isPlausible: Bool) {
    var best = (encoding: TextEncoding.windows1252, good: 0, bad: Int.max)
    for (encoding, characters) in self.latinCharacters {
      guard let text = encoding.decode(sample) else {
        continue
      }
      let all = Array(text)
      var (good, bad, run) = (0, 0, 0)
      for (index, character) in all.enumerated() {
        guard !character.isASCII else {
          run = 0
          continue
        }
        run += character.isLetter ? 1 : 0
        let previous = index > 0 ? all[index - 1] : " "
        let next = index + 1 < all.count ? all[index + 1] : " "
        // Letters with accents are between others, and no capitals follow after small letters
        let isOdd = run > 2 || character.isUppercase && previous.isLowercase ||
          !character.isLetter && previous.isLetter && next.isLetter && character != "’" ||
          "€£¥".contains(character) && (previous.isLetter || next.isLetter)
        if characters.contains(character) && !isOdd {
          good += 1
        } else {
          bad += 1
        }
      }
      // The first one wins if several fit equally well
      if good - 3 * min(bad, all.count) > best.good - 3 * min(best.bad, all.count) {
        best = (encoding, good, bad)
      }
    }
    return (best.encoding, best.bad != .max && best.bad * 5 <= best.good)
  }

  private static func detectWithSystem(_ sample: Data) -> TextEncoding? {
    let encodings = TextEncoding.allCases.filter { !$0.isUnicode && $0 != .isoLatin1 }
    let result = NSString.stringEncoding(for: sample, encodingOptions: [
      .suggestedEncodingsKey: encodings.map { NSNumber(value: $0.encoding.rawValue) },
      .useOnlySuggestedEncodingsKey: true,
      .allowLossyKey: false
    ], convertedString: nil, usedLossyConversion: nil)
    return encodings.first { $0.encoding.rawValue == result }
  }
}

///
/// The text of a file, and how it is encoded
///
nonisolated struct TextFile: Sendable {
  let text: String
  let encoding: TextEncoding
  /// The byte order mark, which is not part of the text
  private let mark: Data

  /// Without an encoding, it is detected. Returns nil if the data is not text.
  init?(_ data: Data, _ encoding: TextEncoding?) {
    guard let encoding = encoding ?? TextEncoding.detect(data) else {
      return nil
    }
    let mark = !encoding.mark.isEmpty && data.starts(with: encoding.mark) ? Data(encoding.mark) :
      Data()
    guard let text = encoding.decode(data.dropFirst(mark.count)), !text.utf8.contains(0) else {
      return nil
    }
    self.text = text
    self.encoding = encoding
    self.mark = mark
  }

  /// Returns the data for a new text of this file, or nil if the encoding does not have all of its
  /// characters.
  func data(for text: String) -> Data? {
    return self.encoding.encode(text).map { self.mark + $0 }
  }

  /// Would the file stay the same if its text was written again? In some encodings, there are several
  /// ways to write the same character.
  func isLossless(_ data: Data) -> Bool {
    return self.encoding == .utf8 || self.data(for: self.text) == data
  }

  /// Returns the encoding that has to be stored with new data of this file. `chosen` is the one that
  /// the user has chosen, or nil. Then, nothing is stored unless the new data would seem to have
  /// another encoding than the one with which it was written.
  func storedEncoding(_ chosen: TextEncoding?, for data: Data) -> TextEncoding? {
    return chosen ?? (TextEncoding.detect(data) == self.encoding ? nil : self.encoding)
  }
}

nonisolated extension Data {

  /// Returns a text file in UTF-8, in which tables are read. This is the same data if it already has
  /// this encoding or is not text, and then `file` is nil.
  func convertedToUTF8(from encoding: TextEncoding?) throws -> (data: Data, file: TextFile?) {
    guard let used = encoding ?? TextEncoding.detect(self), used != .utf8 else {
      return (self, nil)
    }
    guard let file = TextFile(self, used) else {
      throw TableError("The file is not text in the encoding \(used.title).")
    }
    return (Data(file.text.utf8), file)
  }
}

nonisolated extension AssetCatalog.Entry {

  private var type: UTType? {
    return UTType(filenameExtension: (self.name as NSString).pathExtension)
  }

  /// Can the file be text, according to its name? SVG images are not shown as text.
  var canBeText: Bool {
    return !(self.type?.conforms(to: .image) ?? false) && !(self.type?.conforms(to: .pdf) ?? false)
  }

  /// Is the encoding something that the user can choose? RTF files only consist of ASCII characters.
  var canHaveEncoding: Bool {
    return self.canBeText && !(self.type?.conforms(to: .rtf) ?? false)
  }

  /// Does the file say itself which encoding it has?
  var declaresEncoding: Bool {
    return self.type.map { $0.conforms(to: .html) || $0.conforms(to: .xml) } ?? false
  }
}

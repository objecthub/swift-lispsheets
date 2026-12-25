//
//  CodeTrust.swift
//  LispSheets
//

import CryptoKit
import Foundation

///
/// Remembers which code from files the user has agreed to run. Code is recognized by a
/// fingerprint of its programs and formulas, so changed code needs consent again, wherever the
/// file is.
///
final class CodeTrust {

  /// The number of fingerprints that are kept
  static let maxCount = 1000

  private static let key = "TrustedCode"

  private let defaults: UserDefaults

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
  }

  /// Returns the fingerprint of the pieces of code `code`.
  static func fingerprint(of code: [String]) -> String {
    var hash = SHA256()
    for piece in code {
      // The length keeps e.g. ["ab", "c"] and ["a", "bc"] apart
      hash.update(data: Data("\(piece.utf8.count):".utf8))
      hash.update(data: Data(piece.utf8))
    }
    return hash.finalize().map { String(format: "%02x", $0) }.joined()
  }

  func isTrusted(_ fingerprint: String) -> Bool {
    return self.fingerprints.contains(fingerprint)
  }

  func trust(_ fingerprint: String) {
    let others = self.fingerprints.filter { $0 != fingerprint }
    self.defaults.set(Array((others + [fingerprint]).suffix(CodeTrust.maxCount)),
                      forKey: CodeTrust.key)
  }

  private var fingerprints: [String] {
    return self.defaults.stringArray(forKey: CodeTrust.key) ?? []
  }
}

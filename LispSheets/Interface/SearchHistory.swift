//
//  SearchHistory.swift
//  LispSheets
//

import Foundation
import Observation

///
/// The last searches and replacements of the find bar, for all workbooks
///
@Observable
final class SearchHistory {

  /// The text and all options of the menu. Only where to search is not part of it, i.e. the button
  /// for formulas and the sheet selector.
  struct Search: Codable, Hashable {
    let text: String
    var matchesCase = false
    var kind = CellSearch.Kind.contains
    var wrapsAround = true
  }

  /// What was searched, and what it was replaced with, which can be empty
  struct Replacement: Codable, Hashable {
    let search: Search
    let text: String
  }

  /// The number of searches and of replacements that are kept
  static let maxCount = 15

  static let shared = SearchHistory()

  private static let searchesKey = "RecentSearches"
  private static let replacementsKey = "RecentReplacementPairs"
  /// The first version stored only the new texts, which cannot be shown any more
  private static let oldReplacementsKey = "RecentReplacements"

  /// The newest ones are first
  private(set) var searches: [Search]
  private(set) var replacements: [Replacement]

  @ObservationIgnored private let defaults: UserDefaults

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    self.searches = SearchHistory.load(SearchHistory.searchesKey, from: defaults)
    self.replacements = SearchHistory.load(SearchHistory.replacementsKey, from: defaults)
    defaults.removeObject(forKey: SearchHistory.oldReplacementsKey)
  }

  func add(_ search: Search) {
    guard !search.text.isEmpty, search != self.searches.first else {
      return
    }
    self.searches = SearchHistory.adding(search, to: self.searches) {
      $0.isSimilar(to: search)
    }
    self.defaults.set(try? JSONEncoder().encode(self.searches), forKey: SearchHistory.searchesKey)
  }

  func add(_ replacement: Replacement) {
    guard !replacement.search.text.isEmpty, replacement != self.replacements.first else {
      return
    }
    self.replacements = SearchHistory.adding(replacement, to: self.replacements) {
      $0.text == replacement.text && $0.search.isSimilar(to: replacement.search)
    }
    self.defaults.set(try? JSONEncoder().encode(self.replacements),
                      forKey: SearchHistory.replacementsKey)
  }

  func clear() {
    self.searches = []
    self.replacements = []
    self.defaults.removeObject(forKey: SearchHistory.searchesKey)
    self.defaults.removeObject(forKey: SearchHistory.replacementsKey)
  }

  private static func load<T: Decodable>(_ key: String, from defaults: UserDefaults) -> [T] {
    return defaults.data(forKey: key).flatMap {
      try? JSONDecoder().decode([T].self, from: $0)
    } ?? []
  }

  /// Puts `new` before the old entries, without those that it replaces.
  private static func adding<T>(_ new: T, to old: [T], replacing: (T) -> Bool) -> [T] {
    return Array(([new] + old.filter { !replacing($0) }).prefix(SearchHistory.maxCount))
  }
}

extension SearchHistory.Search {

  /// The same text is there only once, whatever the other options are. Regular expressions are
  /// different, and have a symbol in the menu.
  func isSimilar(to other: SearchHistory.Search) -> Bool {
    return self.text == other.text &&
      (self.kind == .regularExpression) == (other.kind == .regularExpression)
  }

  /// Before regular expressions were a kind of their own, they could be combined with the others.
  private enum OldKeys: CodingKey {
    case isRegularExpression
  }

  /// Options that are missing or unknown have their defaults, since at first not all were stored.
  init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    var text = try container.decode(String.self, forKey: .text)
    var kind = try container.decodeIfPresent(String.self, forKey: .kind)
      .flatMap { CellSearch.Kind(rawValue: $0) } ?? .contains
    if try decoder.container(keyedBy: OldKeys.self)
         .decodeIfPresent(Bool.self, forKey: .isRegularExpression) ?? false {
      switch kind {
        case .contains, .regularExpression:
          break
        case .startsWith:
          text = "\\b(?:\(text))"
        case .fullWord:
          text = "\\b(?:\(text))\\b"
        case .wholeCell:
          text = "^(?:\(text))$"
      }
      kind = .regularExpression
    }
    self.init(
      text: text,
      matchesCase: try container.decodeIfPresent(Bool.self, forKey: .matchesCase) ?? false,
      kind: kind,
      wrapsAround: try container.decodeIfPresent(Bool.self, forKey: .wrapsAround) ?? true)
  }
}

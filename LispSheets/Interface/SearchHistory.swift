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

  struct Search: Codable, Hashable {
    let text: String
    var isRegularExpression = false
  }

  /// The number of searches and of replacements that are kept
  static let maxCount = 15

  static let shared = SearchHistory()

  private static let searchesKey = "RecentSearches"
  private static let replacementsKey = "RecentReplacements"

  /// The newest ones are first
  private(set) var searches: [Search]
  private(set) var replacements: [String]

  @ObservationIgnored private let defaults: UserDefaults

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    self.searches = defaults.data(forKey: SearchHistory.searchesKey).flatMap {
      try? JSONDecoder().decode([Search].self, from: $0)
    } ?? []
    self.replacements = defaults.stringArray(forKey: SearchHistory.replacementsKey) ?? []
  }

  func add(_ search: Search) {
    guard !search.text.isEmpty, search != self.searches.first else {
      return
    }
    self.searches = SearchHistory.adding(search, to: self.searches)
    self.defaults.set(try? JSONEncoder().encode(self.searches), forKey: SearchHistory.searchesKey)
  }

  func add(replacement: String) {
    guard !replacement.isEmpty, replacement != self.replacements.first else {
      return
    }
    self.replacements = SearchHistory.adding(replacement, to: self.replacements)
    self.defaults.set(self.replacements, forKey: SearchHistory.replacementsKey)
  }

  func clear() {
    self.searches = []
    self.replacements = []
    self.defaults.removeObject(forKey: SearchHistory.searchesKey)
    self.defaults.removeObject(forKey: SearchHistory.replacementsKey)
  }

  private static func adding<T: Equatable>(_ new: T, to old: [T]) -> [T] {
    return Array(([new] + old.filter { $0 != new }).prefix(SearchHistory.maxCount))
  }
}

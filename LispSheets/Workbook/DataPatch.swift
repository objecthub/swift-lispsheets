//
//  DataPatch.swift
//  LispSheets
//

import Foundation

///
/// Replaces some bytes of a file. All others stay as they are. The parts are sorted, and do not
/// overlap.
///
nonisolated struct DataPatch: Hashable, Sendable {

  /// The replaced bytes of the old data
  private(set) var ranges: [Range<Int>] = []

  /// The new bytes of all parts
  private var bytes = Data()

  /// Where the new bytes of each part end
  private var ends: [Int] = []

  var isEmpty: Bool {
    return self.ranges.isEmpty
  }

  /// About how many bytes the patch needs in memory
  var size: Int {
    return self.bytes.count + self.ranges.count * 3 * MemoryLayout<Int>.size
  }

  /// Adds a part behind the last one.
  mutating func replace(_ range: Range<Int>, with new: some Collection<UInt8>) {
    guard !range.isEmpty || !new.isEmpty else {
      return
    }
    self.bytes.append(contentsOf: new)
    if let last = self.ranges.last {
      precondition(range.lowerBound >= last.upperBound, "the parts are not sorted")
      if last.upperBound == range.lowerBound {
        self.ranges[self.ranges.count - 1] = last.lowerBound..<range.upperBound
        self.ends[self.ends.count - 1] = self.bytes.count
        return
      }
    }
    self.ranges.append(range)
    self.ends.append(self.bytes.count)
  }

  mutating func insert(_ new: some Collection<UInt8>, at index: Int) {
    self.replace(index..<index, with: new)
  }

  mutating func remove(_ range: Range<Int>) {
    self.replace(range, with: [])
  }

  /// Returns the new data, and the patch that leads back to `old`.
  func applied(to old: Data) -> (data: Data, inverse: DataPatch) {
    var new = Data()
    new.reserveCapacity(old.count + self.bytes.count)
    var inverse = DataPatch()
    // The indices of a part of some other data do not start with 0
    let base = old.startIndex
    var (end, start) = (0, 0)
    for (range, newEnd) in zip(self.ranges, self.ends) {
      new.append(old[(base + end)..<(base + range.lowerBound)])
      let position = new.count
      new.append(self.bytes[start..<newEnd])
      inverse.replace(position..<new.count,
                      with: old[(base + range.lowerBound)..<(base + range.upperBound)])
      (end, start) = (range.upperBound, newEnd)
    }
    new.append(old[(base + end)...])
    return (new, inverse)
  }
}

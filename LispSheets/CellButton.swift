//
//  CellButton.swift
//  LispSheets
//
//  Created by Matthias Zenger on 30/12/2026.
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
import LispKitCS

///
/// What the interface knows of a button that a formula has returned. The title is the text of the
/// cell.
///
nonisolated struct CellButton: Hashable, Sendable {
  /// The name of the command that the button runs, or nil if it calls a procedure
  let command: String?

  /// Without a color, the button is gray.
  let color: StyleColor?
}

///
/// A button as the interpreter sees it: the result of `(button title action color)`
///
nonisolated final class ButtonObject: NativeObject {

  nonisolated enum Action {
    /// The name of a command. The button finds the command when it is pressed.
    case command(String)
    /// A procedure without parameters
    case procedure(Procedure)
  }

  private static let type = Type.objectType(Symbol(uninterned: "button"))

  let title: String
  let action: Action
  let color: StyleColor?

  init(title: String, action: Action, color: StyleColor? = nil) {
    self.title = title
    self.action = action
    self.color = color
  }

  override var type: Type {
    return ButtonObject.type
  }

  override var string: String {
    return "#<button \(self.title)>"
  }

  /// Often, only the button refers to the procedure.
  override func mark(in gc: GarbageCollector) {
    if case .procedure(let procedure) = self.action {
      gc.markLater(.procedure(procedure))
    }
  }

  /// The button for the interface
  var button: CellButton {
    switch self.action {
      case .command(let name):
        return CellButton(command: name, color: self.color)
      case .procedure:
        return CellButton(command: nil, color: self.color)
    }
  }
}

nonisolated extension Sequence<WorkbookCommand> {

  /// Returns the command that a button in the given sheet runs. Those of the sheet come before
  /// those of the workbook.
  func named(_ name: String, inSheet id: SheetID) -> WorkbookCommand? {
    return self.first { $0.name == name && $0.sheet == id } ??
      self.first { $0.name == name && $0.sheet == nil }
  }
}

nonisolated extension CellContent {

  /// Returns the formula of a button that runs a command. Without a title, it shows the name.
  static func button(title: String, command: String) -> CellContent {
    func literal(_ text: String) -> String {
      return "\"" + text.replacing("\\", with: "\\\\").replacing("\"", with: "\\\"") + "\""
    }
    let arguments = title.isEmpty || title == command ? [command] : [title, command]
    return .formula("button(\(arguments.map(literal).joined(separator: ", ")))", syntax: .cs)
  }
}

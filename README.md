# LispSheets

A spreadsheet app for macOS, iOS and iPadOS that combines a Scheme interpreter, based on
[LispKit](https://github.com/objecthub/swift-lispkit), with programmable spreadsheets, based
on [LispKitCS](https://github.com/objecthub/swift-lispkit-cs).

The app is at its beginning: it opens, edits and saves workbooks with sheets, formulas, tables and
programs, which can also write into sheets. Changing styles in the app is still missing; programs can
set them.

## Requirements

- Xcode 27.3 or later (the project uses the `project.xcproj` format)
- macOS 27, iOS 27 or iPadOS 27
- [Carthage](https://github.com/Carthage/Carthage)

## Building

1. Build the dependencies. This is needed after cloning the repository, after changing the
   versions in `Cartfile.resolved`, and after switching to a different Xcode version:

   ```bash
   Scripts/bootstrap.sh
   ```

2. Open `LispSheets.xcodeproj`, or run the tests on the command line:

   ```bash
   xcodebuild test -project LispSheets.xcodeproj -scheme LispSheets -destination 'platform=macOS'
   ```

   ```bash
   xcodebuild test -project LispSheets.xcodeproj -scheme LispSheets -destination 'platform=iOS Simulator,name=iPhone 17'
   ```

Xcode fetches [SwiftProtobuf](https://github.com/apple/swift-protobuf) itself, which reads and
writes the files of workbook documents.

To move to newer versions of LispKit and LispKitCS, run `carthage update --no-build` and then
`Scripts/bootstrap.sh`.

## Structure

- `LispSheets`: the app, one target for all platforms. `SchemeEngine.swift` holds the interpreter,
  `EngineWorkbook.swift` and `EngineSheet.swift` the workbook as the interpreter sees it;
  `EngineTable.swift` loads tables, and `WorkbookRun.swift` collects the changes of a program that
  writes. `WorkbookModel.swift` is what the interface uses.
  `WorkbookDocument.swift` and `WorkbookFiles.swift` connect it with the document system.
- `LispSheets/Interface`: the views. `DocumentView.swift` puts them together: on macOS a sidebar, a
  main view, a console and an inspector, on iOS and iPadOS a grid with panels. `CodeEditor.swift`
  is the editor for programs, a text view of AppKit.
- `LispSheets/Workbook`: the document model (`Workbook`) and the format of workbook documents
  (`WorkbookBundle`)
- `Format/WorkbookFormat.proto`: the schema of the `.pb` files in workbook documents.
  `Scripts/generate-format.sh` generates `WorkbookFormat.pb.swift` from it, which is under
  version control. It needs `brew install protobuf swift-protobuf`.
- `Config/Info.plist`: declares the file type; Xcode adds the other entries
- `LispSheetsTests`: the tests
- `Scripts/bootstrap.sh`: builds the dependencies into `Carthage/Build`, which is not under
  version control
- `Documentation/Design.md`: the design of workbooks, their file format and their evaluation,
  including what is not implemented yet
- `Documentation/Formula.md`: the spreadsheet functions that formulas can call.
  `LispSheets/Formula.sld` defines them, and `FormulaLibrary.swift` registers them.
- `Documentation/Workbook.md`: the procedures with which programs change the workbook.
  `WorkbookProcedures.swift` and `LispSheets/Workbook.sld` define them.

## Documents

- **Saving.** SwiftUI saves automatically after changes, which it learns from the undo manager.
  So every change of `WorkbookModel.workbook` registers an undo action (`change`,
  `replaceCells`). `WorkbookFiles` remembers the workbook that was read or written last and
  encodes only the parts that differ. All other files are reused.
- **Values.** A cell holds a LispKit value (`CellValue`) or a formula. The value is a copy that
  nobody can change; formulas and programs get copies of their own. So the document and the
  engine can share it. Values become protocol buffers only when the document is saved. What
  cannot be stored, e.g. a procedure or an image, is the result of a formula.
- **Typed input.** Numbers, booleans, characters and dates are typed as in LispKit CS: `42`, `4/5`,
  `#t`, `#\a`, `#date[2026-12-25]`. `=` starts a formula in LispKit CS and `@=` one in Scheme
  syntax. `@` starts any other value in Scheme syntax: `@sym`, `@(1 2 3)`. `'` starts text.
- **New versions of the format.** `Format/WorkbookFormat.proto` lists the rules for changes.
  Content that a version of the app does not know is kept when it saves the document.
- **Undo.** Undo changes the document at once, and the engine follows when it is free. Changes of
  cells, styles and sizes remember only what they replace, all others the previous version of the
  workbook. Styles and sizes do not concern the engine.
- **Cut, copy and paste.** `CellClip` holds copied cells independently of the workbook, and
  `CellClipboard` exchanges it with the clipboard of the system. After a cut, `CellMove` changes the
  references to the moved cells.
- **Large sheets.** SwiftUI compares the values that views contain with the previous ones after each
  change. So views get a `SheetSnapshot`, which is compared by the version of the workbook, and
  never a `WorkbookSheet` or `Workbook` with all of its cells.
- **Assets.** `AssetCatalog` contains the names of the assets and the folders. The names of empty
  folders are saved in `workbook.pb`, since many tools drop empty folders. `Workbook.uses` finds
  where assets are used, and `Workbook.renameUses` changes their names in formulas and tables.
  Programs write assets through `WorkbookRun`. `AssetFiles` makes the private files for
  `asset-path`; `WorkbookRun` takes over those that the program has changed. `LiveAssets` holds the
  files for `live-asset-path`. While there is such a file, it is the data of the asset, and
  `WorkbookModel.takeOverLiveAssets` puts it into the document before saving.
- **Images.** A pasted image becomes an asset (`ImageFile`) and a formula that loads it
  (`AssetReference`). `CellImage` is the picture of an image or drawing that a formula has
  returned. The engine makes it, so that the interface never uses objects of LispKit.
- **Buttons.** `=button("Approve", "Approve order")` returns a `ButtonObject`, and `CellButton` is
  what the interface knows of it. `WorkbookModel.pressButton` runs it like a command. The grid finds
  the clicked button (`SheetGrid.useControl`), and `ButtonFace` only draws it.
- **Changes from outside.** When another app or device changes the file, `reload` replaces the
  content. New code needs consent again.

## Evaluation

- **Document and engine.** `WorkbookModel.workbook` is the content of the document. The engine
  has its own cells (`EngineSheet`), which follow the document and refer to the same values.
- **Programs.** Each workbook has one interpreter, with one environment for the workbook and one
  per sheet. The initializer of the workbook runs first. Its definitions are copied to the
  environments of the sheets, whose initializers run next. Other programs of the workbook run
  when they are loaded, e.g. with `(load "Rates")`. `WorkbookModel.runPrograms()` starts with a
  new interpreter, so nothing remains of old definitions.
- **Tables.** `TableReader` and `DatabaseReader` read files, `TableContent` converts the rows to the
  types of the columns, and `TableLoader` runs programs and invariants. Code that needs a table
  which is not loaded fails, and its evaluation is repeated once the table is loaded.
- **Writing.** Commands (`WorkbookModel.runCommand`), change handlers, which run after an edit of
  the user, and the procedure `populate` of a new sheet can change the workbook. They change a copy
  of the document (`WorkbookRun`) and the engine at the same time. When they have succeeded, the
  document gets the copy in one undo step; otherwise, the engine takes the changes back.
- **Console.** `WorkbookModel.evaluate` runs an expression like a command. `ConsoleLog` holds what
  the console shows, and `WorkbookModel.problems` the errors of the workbook, which are only
  collected while the console is visible.
- **In the background.** `WorkbookModel` runs programs and formulas as an `EvaluationJob`, on a
  thread of its own with a large stack, one job at a time. Meanwhile, the interface shows
  copies of the results (`WorkbookModel.states`), and cells can still be edited. Changes
  interrupt a recalculation, which then continues. Inserting and deleting rows and
  columns waits for the end of a program.
- **Stopping.** `WorkbookModel.stop()` stops the running programs or the recalculation. The
  formula that was being computed is not computed again until it is changed, the programs run,
  or `recalculate()` is called. A primitive procedure that is busy ends first.
- **Trust.** Formulas can call the same procedures as programs, e.g. `delete-file`. In a workbook
  from a file (`WorkbookModel(opening:results:assets:codeTrust:)`), nothing runs until `trust()` is
  called with the user's consent. Only tables from files are loaded, without checking their
  invariants. `CodeTrust` remembers the consent for exactly these programs, libraries, tables and
  formulas. It does not cover other files that a program loads.

## License

LispSheets is available under the [Apache License 2.0](LICENSE).

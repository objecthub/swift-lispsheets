# LispSheets

A spreadsheet app for macOS, iOS and iPadOS that combines a Scheme interpreter, based on
[LispKit](https://github.com/objecthub/swift-lispkit), with programmable spreadsheets, based
on [LispKitCS](https://github.com/objecthub/swift-lispkit-cs).

The app is at its beginning: it opens, edits and saves workbooks with sheets, formulas and
programs. Tables, number formats and programs that write into sheets are still missing.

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

To move to newer versions of LispKit and LispKitCS, run `carthage update --no-build` and then
`Scripts/bootstrap.sh`.

## Structure

- `LispSheets`: the app, one target for all platforms. `SchemeEngine.swift` holds the
  interpreter, `EngineWorkbook.swift` and `EngineSheet.swift` the workbook as the interpreter
  sees it; `WorkbookModel.swift` is what the interface uses. `WorkbookDocument.swift` and
  `WorkbookFiles.swift` connect it with the document system.
- `LispSheets/Interface`: the views
- `LispSheets/Workbook`: the document model (`Workbook`) and the format of workbook documents
  (`WorkbookBundle`)
- `Config/Info.plist`: declares the file type; Xcode adds the other entries
- `LispSheetsTests`: the tests
- `Scripts/bootstrap.sh`: builds the dependencies into `Carthage/Build`, which is not under
  version control
- `Documentation/Formula.md`: the spreadsheet functions that formulas can call.
  `LispSheets/Formula.sld` defines them, and `FormulaLibrary.swift` registers them.

## Documents

- **Saving.** SwiftUI saves automatically after changes, which it learns from the undo manager.
  So every change of `WorkbookModel.workbook` registers an undo action (`change`,
  `replaceCells`). `WorkbookFiles` remembers the workbook that was read or written last and
  encodes only the parts that differ. All other files are reused.
- **Undo.** Undo changes the document at once, and the engine follows when it is free. Changes of
  cells remember only these cells, all others the previous version of the workbook.
- **Changes from outside.** When another app or device changes the file, `reload` replaces the
  content. New code needs consent again.

## Evaluation

- **Document and engine.** `WorkbookModel.workbook` is the content of the document. The engine
  has its own copy of the cells (`EngineSheet`), which follows the document.
- **Programs.** Each workbook has one interpreter, with one environment for the workbook and one
  per sheet. The initializer of the workbook runs first. Its definitions are copied to the
  environments of the sheets, whose initializers run next. Other programs of the workbook run
  when they are loaded, e.g. with `(load "Rates")`. `WorkbookModel.runPrograms()` starts with a
  new interpreter, so nothing remains of old definitions.
- **In the background.** `WorkbookModel` runs programs and formulas as an `EvaluationJob`, on a
  thread of its own with a large stack, one job at a time. Meanwhile, the interface shows
  copies of the results (`WorkbookModel.states`), and cells can still be edited. Changes
  interrupt a recalculation, which then continues. Inserting and deleting rows and
  columns waits for the end of a program.
- **Stopping.** `WorkbookModel.stop()` stops the running programs or the recalculation. The
  formula that was being computed is not computed again until it is changed, the programs run,
  or `recalculate()` is called. A primitive procedure that is busy ends first.
- **Trust.** Formulas can call the same procedures as programs, e.g. `delete-file`. In a
  workbook from a file (`WorkbookModel(opening:results:assets:codeTrust:)`), nothing runs until
  `trust()` is called with the user's consent. `CodeTrust` remembers the consent for exactly
  these programs, libraries and formulas. It does not cover other files that a program loads.

## License

LispSheets is available under the [Apache License 2.0](LICENSE).

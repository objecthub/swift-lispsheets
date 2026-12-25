# LispSheets

A spreadsheet app for macOS, iOS and iPadOS that combines a Scheme interpreter, based on
[LispKit](https://github.com/objecthub/swift-lispkit), with programmable spreadsheets, based
on [LispKitCS](https://github.com/objecthub/swift-lispkit-cs).

The app is at its very beginning: it starts the interpreter and evaluates Scheme expressions.

## Requirements

- Xcode 27.3 or later (the project uses the `project.xcproj` format)
- macOS 26, iOS 26 or iPadOS 26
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
  interpreter and the workbook of sheets; `WorkbookModel.swift` is what the interface uses.
- `LispSheets/Workbook`: the document model (`Workbook`) and the format of workbook documents
  (`WorkbookBundle`). The app does not use them yet.
- `LispSheetsTests`: the tests
- `Scripts/bootstrap.sh`: builds the dependencies into `Carthage/Build`, which is not under
  version control
- `Documentation/Formula.md`: the spreadsheet functions that formulas can call.
  `LispSheets/Formula.sld` defines them, and `FormulaLibrary.swift` registers them.

## Evaluation

- **In the background.** `WorkbookModel` runs scripts and formulas as an `EvaluationJob`, on a
  thread of its own with a large stack, one job at a time. Meanwhile, the interface shows
  copies of the cells (`WorkbookModel.sheets`). A change of a cell interrupts a
  recalculation, which then continues, but waits for the end of a script. Only starting the
  interpreter and loading sheets still happen on the main thread.
- **Stopping.** `WorkbookModel.stop()` stops the running script or recalculation. The formula
  that was being computed is not computed again until it is changed, the script runs, or
  `recalculate()` is called. A primitive procedure that is busy ends first.
- **Trust.** Formulas can call the same procedures as scripts, e.g. `delete-file`. In a
  workbook from a file (`WorkbookModel(engine:opening:codeTrust:)`), nothing runs until
  `trust()` is called with the user's consent. `CodeTrust` remembers the consent for exactly
  this script and these formulas. It does not cover other files that a script loads.

## License

LispSheets is available under the [Apache License 2.0](LICENSE).

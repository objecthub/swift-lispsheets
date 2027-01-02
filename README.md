# LispSheets

LispSheets is a programmable spreadsheet application for macOS, iOS and iPadOS. Its workbooks
combine sheets, tables and programs, and both formulas and programs can be written in Scheme or in a
more conventional syntax with infix operators.

![A workbook with countries and their flags in LispSheets on macOS](Documentation/Images/LispSheetsDocument.png)

LispSheets is based on [LispKit](https://github.com/objecthub/swift-lispkit), an
[R7RS](http://www.r7rs.org)-compliant Scheme framework with a broad range of libraries, and on
[LispKit CS](https://github.com/objecthub/swift-lispkit-cs), which provides the conventional syntax.

## Features

### Formulas and programs

- **Two languages.** `=sum(B2:B9)` is a formula in LispKit CS, and `@=(sum B2:B9)` the same one in
  Scheme. Programs can be written in both, too, and call each other.
- **Spreadsheet functions** for math, statistics, logic, text, dates and lookups. Formulas can also
  call the procedures of LispKit's libraries and those that the workbook defines itself.
- **Rich values.** Cells hold numbers, including exact fractions, booleans, text, dates, and other
  Scheme values such as symbols, lists and vectors. Formulas can also return images, drawings and
  buttons.
- **Programs in the workbook.** The workbook and each sheet have an initializer, whose definitions
  formulas can use. A workbook can contain further programs and its own Scheme libraries.
- **Automation.** Programs can change cells, formats and assets: in commands, which are in a menu or
  run with a button in a cell, in handlers that are called after the user has edited cells, and when
  they fill a new sheet. Everything that a command changes in the sheets is one undo step.
- **Consent.** Programs and formulas of a workbook from a file only run once the user trusts them.

For example, this initializer defines a function in LispKit CS, which formulas can call, as in
`=net(B2)`:

```
net(price) := price / 1.081
```

This one, written in Scheme, adds a command to the menu Commands:

```scheme
(add-command! "Mark large totals"
  (lambda ()
    (if (> (cell-ref #f 1 1) 1000)
        (cell-style-update! #f "B2" '((color . "#C00000"))))))
```

### Sheets

- **Editing.** Text can be typed directly into cells on macOS, and into the formula bar on all
  platforms. While typing a formula, choosing cells inserts references to them, which are shown in
  color.
- **Cut, copy and paste** of cells with their formulas and formats, also between workbooks and with
  other apps.
- **Filling** neighboring cells with copies, or with series of numbers, dates and names.
- **Sorting** by one or several columns.
- **Sheet views** show only some rows and columns of a sheet. Each view has a name, defines the rows
  by filters on columns and by a function in CS or LispKit, and has its own hidden rows and columns.
  Formulas can compute with the rows of a view, and programs can add views.
- **Finding and replacing** in a sheet, a selection or the whole workbook, also with regular
  expressions.
- **Columns and rows** can be inserted, deleted, moved, hidden and frozen. Rows adapt their height
  to their content.
- **Formats:** fonts, colors, alignment, wrapping, borders, merged cells, and formats for numbers,
  currencies and dates.
- **Images, checkboxes and buttons** in cells.

### Tables and assets

- **Tables** get their rows from CSV, TSV, JSON, YAML and SQLite files, from SQL queries, from an
  area of a sheet or from a program. Their columns have types, and a predicate can define which rows
  are valid. Formulas and programs use them as data frames. A table from a file is made in the
  context menu of the file in the assets, or by importing a file. Tables from CSV, TSV and JSON files
  and from an area can be edited. Edits of a file are only written when the user saves the table.
- **Assets** are files that are stored in the workbook, in folders if needed. Formulas, tables and
  programs can use them, and programs can write them. New files are locked against changes until the
  user unlocks them.

### Documents and the app

- **Documents** are saved automatically, with undo and redo. A workbook is a
  package, in which programs and assets are ordinary files.
- **On macOS**, the window has a sidebar with all parts of the workbook, an inspector, an editor for
  code with syntax colors, and a console, which evaluates expressions and lists errors.
- **On iOS and iPadOS**, the app shows the sheets, with panels for programs, tables, assets and
  formats.

The app does not support charts, conditional formats, or editing the records of SQLite tables
yet. Programs can make drawings, though, which cells show.

## Documentation

- [Spreadsheet functions](Documentation/Formula.md): the functions that formulas can call without
  defining them
- [Library `(lispsheets workbook)`](Documentation/Workbook.md): the procedures with which programs
  change the workbook
- [Design of workbooks](Documentation/Design.md): how the app behaves, the file format, and how code
  is evaluated
- [LispKit CS](https://github.com/objecthub/swift-lispkit-cs) and
  [LispKit](https://github.com/objecthub/swift-lispkit): the two languages and their libraries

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
  main view, a console and an inspector, on iOS and iPadOS a grid with panels. `SheetGrid.swift` is
  the grid. `CodeEditor.swift` is the editor for programs, a text view of AppKit.
- `LispSheets/Workbook`: the document model (`Workbook`), the format of workbook documents
  (`WorkbookBundle`), and the rules for changing sheets, e.g. for sorting and filling
- `LispSheets/Libraries`: the libraries of the app. `Formula.sld` defines the spreadsheet functions,
  and `FormulaLibrary.swift` registers them. `WorkbookProcedures.swift` and `Workbook.sld` define
  the procedures with which programs change the workbook.
- `LispSheets/Resources`: the icon, the colors, and the credits in the About box
- `Format/WorkbookFormat.proto`: the schema of the `.pb` files in workbook documents.
  `Scripts/generate-format.sh` generates `WorkbookFormat.pb.swift` from it, which is under
  version control. It needs `brew install protobuf swift-protobuf`.
- `Config/Info.plist`: declares the file type; Xcode adds the other entries
- `LispSheetsTests`: the tests
- `Scripts/bootstrap.sh`: builds the dependencies into `Carthage/Build`, which is not under
  version control
- `Documentation`: see [above](#documentation)

The next two sections explain how the app works inside.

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
- **Typing.** `CellInput` holds what the user is typing, for the cell and the formula bar.
  `FormulaText` finds the references in incomplete formulas, and the places for new ones.
- **Cut, copy and paste.** `CellClip` holds copied cells independently of the workbook, and
  `CellClipboard` exchanges it with the clipboard of the system. After a cut, `CellMove` changes the
  references to the moved cells.
- **Filling, sorting and moving.** `FillPlan`, `SortPlan` and `MovePlan` hold which cells go where.
  The document and the engine then get the cells like after pasting.
- **Sheet views.** `SheetView` is the definition of a view. `EngineView` finds the rows in the
  background, like the result of a formula, and `WorkbookModel.activeViews` holds them for the
  interface. A `SheetSnapshot` contains the sheet with these rows hidden. `VisibleRows` lets
  commands work with the visible rows as if they were next to each other. Formulas get the rows of
  any view through `View.sld`, and `EngineSheet` keeps them like the results of formulas.
- **Finding.** `CellSearch` has the rules, which programs use, too, and `CellFinder` the state of
  the find bar.
- **Row heights.** `RowHeights` measures the rows that adapt to their content. These heights are not
  part of the document.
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
  invariants. `CodeTrust` remembers the consent for exactly these programs, libraries, tables,
  row invariants of views and formulas. It does not cover other files that a program loads.

## License

LispSheets is available under the [Apache License 2.0](LICENSE).

## Copyright

Author: Matthias Zenger (<matthias@objecthub.com>)  
Copyright © 2026 Matthias Zenger.

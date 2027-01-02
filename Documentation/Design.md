# Design of workbooks

This document describes what a workbook is, how it is stored, and how its code is evaluated. It also
covers parts that do not exist yet; [Status](#status) lists them. Pull requests that change the
design change this document, too.

## Summary

A workbook is one document, stored as a package: protocol buffer files for the workbook and its
sheets, text files for its code, and its assets. The same Swift code reads and writes it on macOS,
iOS and iPadOS. The app keeps the document model on the main actor; the interpreter has its own
cells, which refer to the same values, so a document can be saved while a program runs.

The app has sheet classes of its own. `CSGridSheet` of LispKitCS cannot hold styles, typed tables or
a separate environment per sheet, and it is final. LispKitCS itself is unchanged.

### Status

| Part | State |
| --- | --- |
| Document model, bundle, file format | Implemented |
| Environments, initializers, programs, libraries, `load` | Implemented |
| Values in cells and typed input | Implemented |
| Document app: opening, saving, undo, trust | Implemented |
| Tables: sources, types, invariants, refresh, definitions in the app | Implemented |
| [Tables in a sheet](#working-with-tables): creating them from cells, outline, growing, renaming columns | Implemented |
| [Editing files and databases as tables](#working-with-tables) | Not implemented |
| Writing from programs: `(lispsheets workbook)`, `populate`, commands in the menu | Implemented |
| Console for expressions and errors | Implemented on macOS |
| [Buttons in sheets](#buttons-in-sheets) | Implemented |
| [Checkboxes in sheets](#checkboxes-in-sheets) | Implemented |
| Change handlers, listing and removing commands | Implemented |
| [Reading, writing](#programs-and-asset-files) and locking assets | Implemented |
| Styles | Implemented, including [editing in the app](#editing-styles-in-the-app) |
| Fixed columns and rows | Implemented |
| Sheets with a fixed size, adding columns and rows | Implemented |
| Hidden columns and rows | Implemented |
| [Moving columns and rows](#moving-columns-and-rows) | Implemented |
| [Merged cells](#merged-cells) | Implemented |
| [Cut, copy and paste](#cut-copy-and-paste) | Implemented |
| [Filling cells](#filling-cells) | Implemented |
| [Sorting](#sorting) | Implemented |
| [Sheet views](#sheet-views) | Implemented |
| [Finding and replacing](#finding-and-replacing) | Implemented |
| Images and drawings in cells, copying and pasting images | Implemented |
| Dropping images onto cells, and inserting them from files | Implemented |
| [Managing assets](#assets) with folders | Implemented |
| [Window on macOS](#window-on-macos): both sidebars, Back and Forward | Implemented |
| Window on macOS: changing tables and assets in the inspector, editing text assets | Implemented |
| Window on macOS: code editor and console | Implemented |
| Window on macOS: renaming, moving and duplicating, selecting cells by name, sums | Implemented |

### Decisions

| # | Question | Answer | Why |
| --- | --- | --- | --- |
| 1 | When may programs write cells? | In a sheet's `populate` procedure, in commands the user starts, and in change handlers. Not in formulas, and not at the top level of a program | Programs run each time a workbook opens. Top-level writes would overwrite the user's edits |
| 2 | What happens to invalid table records? | They stay in the table, are marked in the interface, have the value false in the column `valid?`, and are listed by `table-invalid-rows` | Dropping records silently would hide errors in the data |
| 3 | Which OS versions? | 27 or later | Apple's new `Document` protocol needs 27, and its predecessor is [no longer supported for new document types](https://developer.apple.com/documentation/swiftui/updating-your-document-based-app) |
| 4 | File extension | `.lispsheets` | It matches the name of the app |

## Document model

The model consists of Swift values. The values of cells are private copies of LispKit expressions,
which belong to no interpreter. Sheets, tables and programs have a stable ID, so renaming one
changes no file paths.

```mermaid
flowchart TB
  subgraph Workbook
    Programs["Programs and libraries<br>definitions for all sheets"]
    Assets["Assets<br>CSV, JSON, YAML, SQLite, images"]
    subgraph Sheet["Sheet (one or more)"]
      Grid["Grid<br>cells with a value or a formula, and a style"]
      Initializer["Initializer<br>definitions of this sheet"]
      Tables["Tables<br>schema, invariant, source"]
    end
  end
  Programs -- define --> Sheet
  Assets -- feed --> Tables
```

The types below are shortened.

```swift
struct Workbook: Sendable {
  var initializer: WorkbookProgram // run each time the workbook opens
  var programs: [WorkbookProgram]  // run only when loaded: (load "Rates")
  var libraries: [WorkbookLibrary] // can be imported by all code of the workbook
  var sheets: [WorkbookSheet]      // in the order of the tabs
  var assets: AssetCatalog         // names, sizes, digests; the data stays in files
  var settings: WorkbookSettings   // locale, default style, table refresh policy
}

struct WorkbookSheet: Identifiable, Sendable {
  let id: SheetID
  var name: String                 // unique; formulas refer to it, e.g. Data.A1
  var cells: [CellPosition: Cell]  // sparse
  var layout: SheetLayout          // number and sizes of columns and rows, hidden and frozen ones, merged cells
  var styles: SheetStyles          // defaults of the sheet, its columns and its rows
  var initializer: WorkbookProgram // run as part of the sheet population process
  var isPopulated: Bool            // has `populate` run successfully?
  var tables: [TableDefinition]
}

struct WorkbookProgram: Identifiable, Sendable {
  let id: ProgramID
  var name: String                 // unique among the programs of the workbook
  var syntax: CSSyntax             // .cs or .lispkit
  var source: String
}

struct WorkbookLibrary: Identifiable, Sendable {
  let id: LibraryID
  var source: String               // (define-library (budget tax) ...)
}
```

### Initializer and programs

Each workbook and each sheet always has one initializer. Its source is empty in a new workbook or
sheet. The workbook's initializer is the only workbook program that runs by itself. It sets up the
definitions that all sheets share, and loads other programs by name where it needs them:

```scheme
(import (budget tax))
(load "Rates")
(if (asset-exists? "Shop.sqlite")
    (load "Shop queries"))
```

- **`load` of the app.** The app binds its own `load` in the environments of the workbook and its
  sheets. It looks for a program of that name first, then for an asset file. It accepts programs in
  both syntaxes and evaluates them in the environment of the code that calls it. LispKit's `load`
  reads LispKit syntax only and evaluates in the interaction environment.
- **Sheet initializers** can load programs, too. The definitions are then visible in that sheet
  only.
- **Renaming** a program does not change `load` calls in other code. The app shows where the old name
  still appears in quotes. A call with an unknown name is reported as an error.

### Libraries

A workbook can contain its own libraries, in the usual LispKit form
`(define-library (budget tax) …)`. The name is part of the source, so it is not stored a second
time. Workbook programs, sheet initializers and other libraries of the workbook import them like any
other library: `(import (budget tax))` in LispKit, `import budget.tax` in LispKit CS.

- **Syntax.** Libraries are written in LispKit syntax, because LispKit CS has no form that defines a
  library. Their procedures can be called from both syntaxes.
- **Names.** Two libraries of a workbook cannot have the same name. Names starting with `lispkit`,
  `lispsheets` or `scheme` are rejected, so a workbook cannot replace these built-in libraries.
  Names starting with `srfi` are allowed, so a workbook can provide an SRFI that LispKit does not
  have. If LispKit has the same SRFI, or adds it later, the workbook's own version is used in that
  workbook.
- **Scope.** A library belongs to its workbook only. It does not see sheets or cell references;
  procedures receive sheets, ranges and values as arguments, or import `(lispsheets workbook)`. The
  rules for writing cells apply to them, too.

### Cells

A cell has content and, independently, a style. An empty cell can have a style.

```swift
struct Cell: Sendable {
  var content: CellContent?
  var style: CellStyle?
}

enum CellContent: Hashable, Sendable {
  // `input` is what the user typed, if it differs from the standard form of the value
  case value(CellValue, input: String?)
  case formula(String, syntax: CSSyntax)     // without = or @=
  case unavailable(UnknownFields)            // from a newer version of the app, kept as it is
}

// A private copy of a serializable LispKit expression
struct CellValue: Hashable, @unchecked Sendable {
  private let expr: Expr
  init(copying expr: Expr) throws            // throws if the value cannot be stored
  func expr(in context: Context) -> Expr     // returns a copy
}
```

**One representation.** The document model and the interpreter use the same cell values. A value is
serialized only when the workbook is saved. The results of formulas are not part of the model. They
can be any LispKit value, even a procedure, and stay in the interpreter; the grid shows their text.

**Copies.** A value is copied when it is stored in a cell and again when code reads it. The stored
copy never changes, so the grid, saving and programs can use it from different threads. Values that
cannot change, such as numbers, are not copied. Symbols are looked up again in the context that
reads them. A copy has the same structure as the original: a vector or hash table can contain
itself, and an object to which a value refers twice is one object in the copy, too.

**Values that can be stored.** A cell can hold the values that LispKit can serialize: numbers,
booleans, characters, strings, symbols, bytevectors, bitsets, lists, vectors, hash tables,
date-times and JSON values, in any combination. Lists can be nested 100 levels deep; there is no
such limit for vectors and hash tables.

**Typed input.** The app keeps the text the user typed if it differs from the standard form, so
`1.50` or `@"x y z"` is still there when the cell is edited again. The text is dropped when a
program sets the cell.

For all other cells, the document does not store a text for editing, since it follows from the value.
The app generates it when a cell is selected, checks that typing it gives the same value, and keeps
it until another cell is selected or the workbook changes. This includes a prefix where one is
needed: the string `1e5` becomes `'1e5`, because `1e5` is a number. Some values cannot be edited as
text, but only replaced: those without a literal, such as hash tables, and those whose literal is
longer than 2,000 characters, such as a list with a thousand numbers. The formula bar then shows the
beginning of the value. Strings and what the user typed can have any length.

| Typed | Content of the cell |
| --- | --- |
| `x y z` | The string `x y z` |
| `"x y z"` | A string that includes the quotes |
| `'123`, `'@home` | Always a string: `123`, `@home` |
| `12`, `1.50`, `-4/5`, `#xFF`, `2i` | A number. Fractions are exact |
| `true`, `FALSE`, `#t`, `#false` | A boolean |
| `#\a` | A character |
| `#date[2026-12-25]` | A date-time, as in LispKit CS |
| `2026-12-25` | A date-time, midnight in the current time zone |
| `=sum(B2:B9)` | A formula in LispKit CS |
| `@=(sum B2:B9)` | A formula in LispKit syntax |
| `@sym`, `@(1 2 3)`, `@"x y z"` | The value of any LispKit expression, which is read and not evaluated |
| `@ =`, `@\|=\|` | The symbol `=`, since `@=` starts a formula |

**Atomic literals.** If the whole input is a single number, boolean, character or date literal of
LispKit CS, the cell gets its value. Numbers can have a sign, and `true` and `false` can be written
in any case. Everything else is text, for example `4 / 5`, `1/2/2026`, `5/0`, `0x1F` and `#hello`.
Text such as `#b10000`, which could also be a color, is a number, since every literal means the same
as in LispKit CS. There are two exceptions: `"x y z"` is text with its quotes, and `'sym` is the text
`sym`. Lists, vectors and maps are no atomic literals, so they need a prefix: `@(1 2)` or
`=[1, 2]`. The same rules apply to table parameters, pasted text and `cell-input-set!`. Importing CSV
files has rules of its own.

**Text that looks like a value.** A small triangle in the upper left corner marks a cell with text
that would be another value without an apostrophe, such as `'4/5` or `'true`. These cells can come
from other apps, programs or older versions, in which `4/5` was text. Convert to Value in the menu of
the cells replaces the text of all selected cells by the values, as one undo step. Formulas get no
mark.

**Images and drawings.** LispKit cannot serialize them, so a formula computes them. When the user
pastes, drops or inserts an image, the app stores the file in the assets and enters a formula that
loads it, such as `=image-asset("Logo.png")`. The file stays a normal image file, and several cells
can use it. If an asset is added, changed or removed, formulas that contain its name are computed
again. The procedure is not called `load-image`, since a program that imports `(lispkit draw)`
would replace it with LispKit's procedure of this name.

A cell shows the image or drawing that its formula returns, whichever way the formula made it. The
picture is scaled down to fit into the cell and is never enlarged. Two optional arguments of
`image-asset` limit the width and height in points, as in `=image-asset("Logo.png", 200, 100)`. This
changes only the size of the picture, not its pixels or proportions, and automatic rows and fitted
columns follow it. A picture is in the center unless the cell has an alignment. A drawing has no
size: its picture starts at the origin of the drawing and ends with the last point that was drawn,
at most 1024 points to the right and below. `make-bitmap` turns it into an image of a certain size.
Pictures are not part of the document. A workbook without the user's trust does not show them, since
its formulas do not run.

Numbers keep their type, so `3` and `3.0`, fractions and large integers survive saving. A value that
LispKit cannot serialize, such as an open database, is rejected when a program tries to store it. A
formula may still compute such a value, since results are not part of the document.

### Styles

Every property of a style is optional. A cell's look is the merge of the defaults of the workbook,
sheet, column and row with the cell's own style; the later one wins.

| Property | Values |
| --- | --- |
| `font`, `size` | Font family; size in points |
| `bold`, `italic`, `underline`, `strikethrough` | Boolean |
| `color`, `background` | sRGB with alpha, or absent for the automatic color in light and dark mode |
| `align`, `valign`, `wrap` | Left, center, right; top, middle, bottom; boolean |
| `format` | Format for numbers, dates and [checkboxes](#checkboxes-in-sheets): kind, decimals, grouping, currency, date pattern |
| `borders` | Color and width for each edge |

A missing property comes from the less specific styles. A property can also be automatic: then it
hides their values. For booleans, the vertical alignment and borders, this is a value that looks
like the automatic one (false, middle, the width 0). The other automatic properties are listed in
the field `automatic` of the style. Styles that come out of the merge do not contain this list, so
cells that look the same have equal styles.

An unknown font on another device falls back to the system font, but the name stays in the document.

### Editing styles in the app

*This section is implemented.*

Users select a range and change its style in a panel. Programs can do the same with
`range-style-update!`.

**Selecting ranges**

- **How.** On the Mac: drag, Shift-click or Shift with the arrow keys. On iPhone and iPad, where
  dragging scrolls: drag the handles at two corners of the selection.
- **Whole columns and rows.** A click on the name of a column at the top or of a row at the left
  selects all of it. The same ways of extending the selection then add neighboring columns or rows.
  A click on the corner between the names selects the whole sheet. A selection is always one
  rectangle.
- **Active cell.** The cell where the selection starts is the active one; for a whole column or row,
  it is the first cell in it that is visible. The formula bar shows the active cell, and typing
  changes only this cell.
- **Clearing.** The Delete key clears all selected cells in one undo step; on iPhone and iPad, there
  is also a button in the formula bar. Styles stay. Change handlers are called once, with all
  cleared cells in their range. Cells that were empty before are not among them.

**Format panel**

- **Where.** On macOS, the inspector shows it for a sheet (see
  [Window on macOS](#window-on-macos)). On iPhone and iPad, it is a panel next to Tables and
  Programs, which the button Format shows. On the iPhone it is a sheet, like the other two, but with
  half the height, so that the cells stay visible.
  ⌘B, ⌘I and ⌘U also work without the panel; they are in the menu Format.
- **Text.** Font, size, bold, italic, underline, strikethrough, color.
- **Cell.** Background, horizontal and vertical alignment, wrapping, borders (all, outside, inside,
  or single edges, with color and width, and a button that clears all).
- **Value.** Automatic, number, percent, scientific, currency, date or checkbox, with decimals,
  thousands separators, currency and date pattern, and a preview with the active cell. Checkbox only
  sets the format; empty cells stay empty.
- **What it shows.** How the selected cells look, including the defaults of their row, column, sheet
  and workbook. If they differ in a property, it is shown as mixed.
- **What it changes.** Only the property that the user touches. For cells, this is their own style;
  for whole columns, rows or the whole sheet, it is the default style.
- **Resetting.** Going back to the default color, font, size, alignment or number format, and Clear
  Format for all properties, always give the plain look, also if the row, column, sheet or workbook
  has a value. Only in this case is it stored that the property is automatic. If the user later changes
  the column, the cell changes, too, since the last change wins.
- **A column crosses a formatted row.** The last change wins. The style of a row wins over that of
  its column, so if a row is blue and the user then makes a column red, the app also sets the color
  in their common cell. `range-style-update!` does the same.
- **Borders between two cells.** Two neighbors share the edge between them, and its border is drawn
  once, centered on the edge, instead of the gray line of the grid. Setting or removing the right
  border of a cell does the same with the left border of the next cell, also in programs. If only a
  default of one cell has a border at this edge, or if the defaults differ, the wider border is
  drawn. If a removed border would still come from a default, the cells get a border with the width
  0, which hides it.
- **Undo.** Each change is one step. Trying out colors in the color picker counts as one change.
- **While a program runs.** The change is applied when the program has ended. Otherwise, the changes
  of the program would have to be discarded.

**Column widths and row heights**

- **On the Mac.** The user drags the border between two names at the top or left. The pointer changes
  its shape there, and the border is highlighted.
- **On iPhone and iPad.** A selected whole column or row has a handle for this at its name.
- **Several at once.** If the column or row belongs to a selection of whole ones, all of them get the
  same size.
- **Fitting columns.** A double click, or a double tap on the handle, fits the width to the content
  once. Empty columns get the default width.
- **Automatic row heights.** A row without a height in the document is as high as its highest cell
  needs, from the default height of 24 points up to 400 points. It follows line breaks, wrapped
  text, the font, images, checkboxes and buttons, and becomes lower again. Cells that are hidden or
  merged across several rows do not count. Changing the height by dragging fixes it, also above 400
  points.
- **Switching.** A double click on the border below a row number, or a double tap on the handle,
  makes the row automatic again. "Automatic Height" in the context menu of the row numbers does the
  same, and if it is checked, it fixes the row at its current height. It is about all selected rows
  if the row is one of them, and is checked if all of them are automatic. Hidden rows are left out.
  Each switch is one undo step.
- **While typing**, only the text field grows. The row follows when the input is finished.
- **Scrolling.** If rows above the visible ones get another height, what is visible stays in place.
- **Not in the document.** The computed heights are not saved, are no undo step, and do not change
  the document. `RowHeights` keeps them. It measures a cell again only if its content, result,
  format or width has changed, and text in one line of a normal size is never measured. The visible
  rows are measured at once, and if there are many others, they follow in the background. While the
  user drags the border of a column, only the visible rows follow.

**Inserting and deleting columns and rows**

- **Menu.** The context menu of the names inserts columns before or after, and rows above or below.
  In the menu of a selected column or row, the commands are about all selected ones: with the
  columns C to E selected, "Insert 3 Columns Before" and "Insert 3 Columns After" insert three
  columns next to the selection, and "Delete Columns C–E" deletes all three. In the menu of another
  column or row, they are about this one only.
- **Format.** As in Google Sheets, new columns and rows get the format of the selected one next to
  them: "Insert Row Above" copies the first selected row, "Insert Row Below" the last. This includes
  the formats of single cells, borders, the width of a column and a fixed height of a row, but
  neither contents nor merged cells. Programs insert columns and rows without a format.
- **Selection.** After inserting, the new columns or rows are selected.
- **Undo.** Each command is one undo step.

**The size of a sheet**

- **Fixed size.** A new sheet has 26 columns and 200 rows. The grid, the arrow keys and selections end
  at the last cell. The field beside the formula bar refuses cells that the sheet does not have.
- **Adding.** The button "+" after the last name of the columns, and the one below the last number of
  the rows, ask how many to add. On macOS, the menu Insert has "Add Rows…" and "Add Columns…", too.
  Adding is one undo step.
- **Inserting and deleting** changes the size, so no content gets behind the end. At least one column
  and one row remain.
- **Growing.** If pasted cells do not fit, or if a program writes, merges or formats cells behind the
  end, the sheet gets exactly the missing columns and rows, in the same undo step. Formulas can refer
  to cells behind the end, which are empty. This does not make the sheet larger.
- **Limits.** A sheet has at most 18,278 columns, up to `ZZZ`, and 1,048,576 rows.
- **Tables** from files are not in the grid, so the size does not matter for them.

**Hidden columns and rows**

- **Hiding.** The context menu of the names has "Hide Columns C–E", which is about all selected columns
  or rows if the name is one of them. At least one column and one row stay visible. They keep their
  sizes and contents, and formulas use them as before. Each command is one undo step.
- **Marker.** Two small arrows between the names show that something is hidden. A click shows all of
  it again and selects it. The marker is centered on the border between the names. Since it covers
  the border of the column names, dragging it changes the size of the column before it. At the edge
  of the fixed columns or rows, it is beside the slider; at the end of the sheet, it is before the
  button "+".
- **Menu.** The menu of the names beside a marker, or of a selection around it, has "Unhide Columns
  C–E". "Unhide All Columns" is there if more are hidden.
- **Selecting.** The arrow keys skip hidden cells. A selection across them contains them, so copying,
  clearing, formatting and deleting is about them, too; only changing sizes leaves them out. The
  field beside the formula bar can select a hidden cell without showing it. The marker is then
  highlighted.
- **Fixed columns and rows.** The number of fixed ones includes hidden ones.
- **Merged cells** become narrower or lower. They show their content also if their first column or
  row is hidden.
- **Inserting and deleting.** Columns or rows that are inserted between hidden ones are visible. If
  only hidden ones are left after deleting, all of them are shown.

**Fixed columns and rows**

- **Sliders.** The first columns and rows can stay fixed while the others scroll. One slider is at the
  end of the fixed column names, the other below the fixed row numbers. With nothing fixed, both are
  at the corner between the names. While the user drags a slider, a line shows the new edge, which is
  always between two columns or rows. The change applies at the end of the drag.
- **Always the first ones.** When the drag starts, the sheet scrolls back to column A or row 1.
- **Menu.** The context menu of the names has "Freeze up to Column C" and "Unfreeze Columns", and the
  same for rows.
- **Small windows.** A third of the grid always scrolls. If more columns or rows are fixed than fit,
  only the first ones that fit stay fixed. The number in the document does not change.
- **Inserting and deleting** columns or rows before the edge moves the edge.
- **Clicks** on fixed cells go through to the scroll view, which finds the cell. So the grid can be
  scrolled everywhere, but views in cells cannot react to clicks themselves.

Not part of this step: conditional formats, named styles, and editing the default style of the
workbook.

### Typing in cells

*This section is implemented.*

- **Where.** On the Mac, the user types into the cell itself, and the formula bar shows the same text.
  A click into the bar continues there, and then the cell shows what is typed. On iPhone and iPad,
  the user always types into the bar, and the cell shows the text.
- **Formula bar.** The field for the content has the same height and shape as the one for the selected
  cells beside it, and as those of the find bar. While the user types there, it grows with the text up
  to six lines, and then scrolls. It covers the cells below it, so nothing in the sheet moves. Without
  the focus, it has one line, which ends with an ellipsis if there is more text. The buttons beside it
  are as high as one line, and stay beside the first one.
- **Start.** Typing replaces the content of the active cell. Return, F2 or a click on the selected
  cell opens its content.
- **Size.** The text field covers the cell. It grows with the text, and at the edge of the grid
  downwards; in cells with wrapping only downwards. Nothing in the sheet moves.
- **Look.** The text has the font, the colors and the wrapping of the cell. This format is about the
  value, so a formula does not have it: it has the default look from the first `=` on, and only its
  references have colors.
- **Alignment.** The text is aligned like the value of the cell, and the field grows to the other
  side; if it is in the center, to both sides. Formulas are always at the left.
- **Several lines.** Option-Return starts a new line. The cell shows all lines, with and without
  wrapping. Without it, each line that is too long is cut off. An automatic row makes room for all
  lines. If the height is fixed and too low, the first lines are visible.
- **Arrow keys.** If typing has replaced the content, they put it into the cell and move on. In
  content that the user has opened, they move the cursor. In formulas, they can choose cells (see
  below). F2 or a click into the text switches to moving the cursor.
- **End.** Return and Tab put the text into the cell and move on, and Escape keeps the old content.
  If the text is not valid, the field stays open, and the error is below the grid.
- **Other commands.** Text and numbers are always complete, so every command puts them into the cell
  first. While the user is typing something that starts with `=` or `@`, all commands that would have
  to do this are disabled, also if the formula is complete at the moment. These are Run Programs, the
  commands of the workbook, Back and Forward, the menus and panels that change the sheet or other
  parts of the workbook, and what is not a sheet in the sidebar. Buttons and checkboxes in cells are
  not used. Return and Escape enable everything again.
- **What still works** while typing a formula: sheets can be chosen and added, the inspector and the
  console can be shown and hidden, and a running program can be stopped. Undo and the clipboard are
  about the text.
- **Console.** A click into the console puts a complete formula into its cell. One that is not valid
  stays open, without an error, and expressions run anyway. A click on the text in the cell or in the
  bar continues the formula.
- **Scrolling.** The grid scrolls to the cell when typing starts. The user can scroll away from it
  while typing. A hidden cell is edited in the bar.
- **Undo.** While the user is typing, Undo is about the text. Afterwards, the whole input is one
  step.

The draft belongs to a certain cell of a certain sheet (`CellInput.target`), not to what is
selected. The field on the Mac is a view of AppKit (`CellTextField`), used for both places. SwiftUI
does not know when it has the focus, so `CellInput` keeps track of this. The field in a cell is
inside of the grid, whose key handlers get every key first and leave it to the field.

### Choosing cells for a formula

*This section is implemented.*

While the user is typing a formula, choosing cells inserts a reference to them.

- **Where.** A reference fits at the start of the formula, and after an operator, an opening
  bracket, a comma or a keyword such as `then`. In the syntax of LispKit, it fits after an opening
  bracket, or after a space within brackets. Elsewhere, a click finishes the formula and selects the
  cell.
- **What.** A click inserts `B2`, a drag `B2:B9`, and the names of columns and rows `B*` and `*3`.
  On iPhone and iPad, a tap inserts a cell, and the round handles extend it. Of a merged cell, it is
  the first one. The cell of the formula itself cannot be chosen alone. Buttons and checkboxes are
  not used.
- **Choosing again.** This replaces the reference that was just inserted, until the user types
  something or moves the cursor. The Shift key extends it.
- **Arrow keys.** While the user is typing, they choose a cell where a reference fits, and with
  Shift a range. F2 switches between choosing cells and moving the cursor.
- **Dollar signs.** F4 changes the reference at the cursor: `A1`, `$A$1`, `A$1`, `$A1`.
- **Other sheets.** Where a reference fits, a click on another sheet, among the tabs or in the
  sidebar, shows that sheet, and a click there inserts `Data.B2`. Return goes back to the sheet of
  the formula.
- **New sheets.** A sheet can be added at any time, from every menu. If a reference fits, or if the
  formula is not valid, the formula stays open while the new sheet is shown. Otherwise, it is put into
  its cell first.
- **Colors.** Each reference has a color in the text, and its cells have a frame in the same color.
  References to the same cells have the same one. This also applies to formulas that are opened.
- **Spaces.** Operators of CS need spaces, since `A1*` is a name. If they are missing around the
  operator before a chosen cell, they are added: `=A1*` becomes `=A1 * B2`. An operator that is
  typed directly after a chosen cell gets a space before it.
- **Brackets.** Closing brackets that are missing at the end of a formula are added with Return.

`FormulaText` finds the references in incomplete text, and the places for new ones. It uses the
scanner of LispKitCS for CS, and an own one for the syntax of LispKit. `CellInput` has the cursor,
which both text fields share, and the reference that was inserted last.

### Merged cells

*This section is implemented.*

A merged cell is a rectangle that looks and behaves like its first cell, the one at the top left. The
other cells are covered: they stay in the grid, but they are empty. So formulas and tables need no
special rules, and a table that contains covered cells has missing values there. The layout of a sheet
stores the rectangles.

- **Commands.** Merge Cells and Unmerge Cells are in the menu Format, in the context menu of the
  cells, and in the format panel. Merging needs a rectangle, not whole columns or rows. Merged cells
  in it become part of the new one. Merge Horizontally makes one merged cell of each row of the
  rectangle, and Merge Vertically one of each column; the rules apply to each of them. Each
  command is one undo step.
- **Content.** The first content, row by row, stays. If it was in another cell, it moves to the first
  cell together with its style, and formulas follow it, as after cut and paste. The app asks before
  other contents are deleted. After unmerging, the content stays in the first cell.
- **Look.** All cells get the style of the first one. The borders at the edge stay, those inside
  disappear.
- **Selecting.** A click anywhere selects the whole merged cell. Its name is that of the first cell. A
  selected rectangle grows until it contains each merged cell that it touches. Whole columns and rows
  do not grow: a merged cell belongs to the column and row of its first cell. The arrow keys treat a
  merged cell as one stop. Below a wide one, the column is the same as above it.
- **Inserting and deleting.** Rows and columns that are inserted inside make the merged cell larger;
  at its edge, they stay outside. Deleting makes it smaller, and if only one cell is left, it is a
  normal one. Deleting the row or column of the first cell also deletes the content.
- **Copying.** Merged cells are copied, cut and pasted, with whole columns or rows only if they are
  completely inside. They replace merged cells at the target. If only a part of one would be replaced,
  nothing is pasted, and the app says why. A single cell that is pasted into a merged one keeps it
  merged. The commands of "Paste special" and text from other apps leave merged cells as they are, and
  fail if a covered cell would get content.
- **Sizes.** When a column is fitted to its content, cells that are merged across several columns do
  not count. Cells that are merged across several rows do not count for automatic row heights.
- **Fixed columns and rows.** A merged cell can cross the edge. Each side shows its part.
- **Programs** get an error if they write content into a covered cell. `range-fill!` leaves these
  cells out. Merging with `range-merge!` follows the same rules, but does not ask.
- **Change handlers** are called for contents that were moved or deleted, not for merging itself.

### Moving columns and rows

*This section is implemented.*

The user drags the names of selected columns or rows. They leave their old place, the others close
the gap, and they are inserted where the user drops them. Nothing is overwritten, and the move is one
undo step.

- **Dragging.** Dragging a name that is already selected moves all selected columns or rows; dragging
  any other name selects. A translucent block follows the pointer, and a line shows the new place.
  The sheet scrolls if the pointer is near the edge of the grid. Escape cancels. Afterwards, the moved
  columns or rows are selected.
- **On iPhone and iPad**, the same applies: tap a name, then drag it. Holding a finger on it opens the
  menu. The handle for the height of a row only covers the right half of its number, so that the
  left half can be dragged.
- **VoiceOver.** The names have the actions "Move Left" and "Move Right", or "Move Up" and "Move Down".
- **Formulas** in all sheets still refer to the same cells, also with `$`, as after cut and paste. A
  range becomes smaller if a column leaves it, and larger if one is dropped inside. A column that
  is dropped at its edge belongs to it only if it came from there, so reordering columns within a
  range never changes it. If all of the range is moved, it follows. References in programs do not
  change.
- **Sizes and styles** move along, including borders. The neighbors keep their side of a border that
  they share with a moved column or row.
- **Fixed columns and rows.** What is dropped among the fixed ones becomes fixed, and the others stay
  fixed. Dragging one out makes the number smaller.
- **Hidden columns and rows** in the selection stay hidden. What is dropped where others are hidden
  goes directly behind the visible one before them.
- **Merged cells** adapt like ranges. Their content stays with them, even if their first column or row
  leaves. If a merged cell would cover other content or overlap with another merged cell, nothing
  moves, and the app names the cells.
- **Tables** that are regions adapt like ranges, too. The row with the names of the columns stays the
  first one: if it would move without the whole table, nothing moves, and a row that is dropped above
  it does not belong to the table.
- **Change handlers** are not called. While a program runs, the move waits until it has ended.
- **Programs** use `columns-move!` and `rows-move!`.

`IndexMove` holds which indices move and where, and what this means for ranges. `MovePlan` adds the
merged cells of the sheet. The document and the interpreter get the moved cells like after sorting.

### Sorting

*This section is implemented.*

- **Commands.** The context menu of the column names has the submenu "Sort". It sorts by the column
  whose menu was opened, from A to Z or from Z to A. The items name the rows, e.g. "Sort Rows 2–48,
  A to Z". If several rows are selected and the selection contains the column, there are items for the
  selected cells, too, e.g. "Sort B5:E20, A to Z". A selection of several whole columns sorts just
  these columns; a single whole column is not treated as a selection. The menu of the cells has the
  same submenu. It is about the clicked cell on macOS, and about the active one on iOS.
- **Several columns.** "Sort by Several Columns…" opens a dialog with a list of columns, each from A
  to Z or from Z to A. The first one is the most important. The dialog also lets the user choose
  between the sheet and the selection, and tell whether the first row is a header. While the
  workbook is open, it remembers the last columns of each sheet.
- **Rows.** Frozen rows stay. If there are none, the first row with content stays if it holds the names
  of the columns of a table, or if it contains only text and there is a number, a date or a boolean
  directly below one of its cells. The last row is the last one with content. The same applies to
  selections. Hidden rows stay with their contents and are not sorted.
- **Order.** From A to Z, there are first numbers, then dates, text, and booleans. Upper and lower case
  make no difference, and digits in text are numbers: "Item 2" is before "Item 10". Text is compared
  as it is usual in the language of the workbook. Z to A is the reverse. Other values such as images,
  then errors, and then empty cells are at the end in both directions. Rows with equal values stay in
  their order.
- **Formulas** count with their results, and those that are pending are computed first. If a formula in
  one of the columns was stopped, or if the workbook is not trusted, nothing is sorted, and the app
  says why.
- **References.** A formula that moves keeps its meaning within its row: relative references to sorted
  rows move with it, as after copying. References to other cells stay, and so do ranges that contain
  all sorted rows, e.g. `B2:B48`. In a range such as `C$2:C5`, only the relative end moves. If only
  some of the columns are sorted, a reference that is not completely inside of them stays. Formulas
  outside of the sorted cells do not change.
- **Styles** move with the cells, but borders stay. Whole rows take their heights and default styles
  along.
- **Merged cells** within a row move with it. If a merged cell has several rows, or if only a part of it
  would be sorted, nothing is sorted, and the app names it.
- **Tables** that are regions keep their area. If the names of the columns would move, nothing is
  sorted.
- **Undo.** Sorting is one undo step. It does not call change handlers, since no content is new. The
  rows are not sorted again when values change.
- **Programs** use `range-sort!`, which sorts exactly the given cells and does not look for a header.

`SortPlan` holds which row goes where. The document and the interpreter get the moved cells like after
pasting, so only the formulas that depend on them are computed again.

### Sheet views

*This section is implemented.*

A sheet can have any number of views. A view has a name and defines which rows are shown: by a row
invariant, which is an expression in CS or LispKit that evaluates to a procedure, as for
[tables](#tables), by filters on columns, or by both. It also has its own hidden columns and rows.
It does not move or change any cell. There is a
[mockup](https://claude.ai/artifact/TCJmvB53z9pQUs2zMWXwFU).

**Managing views**

- **Sidebar.** On the Mac, views are subcomponents of their sheet, like the initializer and the
  tables, and are listed below them. There, they are created, renamed, duplicated, deleted and put
  in order. "New Sheet View" is in the menu of a sheet, and in the menu "+" beside "Sheets" for the
  visible sheet. Selecting a view shows the sheet through it, selecting the sheet shows it without
  a view. A symbol marks views with an error.
- **Menu.** To the right of the button "+" for new sheets, a menu shows the name of the active view,
  or "No View", and lists the views of the sheet to switch between them. It also works when the
  sidebar is hidden. On iPhone and iPad, which have no sidebar, it also has the commands to create,
  edit, duplicate and delete views.
- **No View** is always there and cannot be changed. It shows the sheet without the rows and columns
  that are hidden in the sheet itself. Each sheet starts with it when the workbook opens. Which view
  is active is not part of the document, like the selected sheet, so switching is not an undo step.
- **Changes** of views are saved with the sheet. Creating, changing and deleting a view is one undo
  step each. Deleting the active view switches to "No View". Duplicating a sheet copies its views.
- **Inspector.** While a view is active, the inspector has two tabs with a button each in the
  [toolbar](#window-on-macos) above it: "Format" for the selected cells, as without a view, and
  "View" for the definition of the view, with its name, the columns with filters and the row
  invariant, in this order. Selecting a view in the sidebar and "Edit View…" show the tab "View".
  Otherwise, the inspector keeps the tab that the user has chosen, also after a click into the
  cells. With "No View", there is only the button "Format".
- **Used in.** Below the definition, the tab "View" lists the cells whose formulas use the rows of
  the view with `filtered` or `view-rows`, in all sheets. Neighbors are one entry, e.g. `E2:E36`.
  Choosing an entry selects the cells. Since this is what the formulas have read when they were
  computed, it includes names that come from a cell. Cells that only depend on these, and programs,
  are not listed. Without any entry, there is no such section.
- **Hidden columns and rows** belong to the view. A new view starts with those that are hidden at
  this time, in the sheet or in the active view. From then on, hiding and unhiding only affects the
  active view, or without one the sheet. All of them follow when columns or rows are inserted, moved
  or deleted. The procedures for programs, e.g. `rows-hide!`, are about the sheet.
- **Editing.** The grid follows while the user types. A new view has no filters. On iPhone and iPad,
  the panel for the format has the same two tabs.
- **Rows.** A view is about the rows below the header, found as for sorting: frozen rows stay, and
  the last row is the last one with content. Without frozen rows, the first row is also a header if
  it looks like one in a column that the view uses, so there can be something else beside it, e.g. a
  limit in `G1`. If all columns only have text, the header has to be frozen. The definition can
  restrict it to certain rows, e.g. to leave out a row with totals below.

**Row invariant**

- **Expression.** The row invariant is any expression whose value is a procedure. It can be the name
  of a procedure that is defined elsewhere, e.g. in the initializer of the sheet, a call that
  returns a procedure, or a function written in place.
- **Switch.** A switch next to the heading "Row invariant" in the inspector turns it on and off.
  While it is off, all rows that meet the column filters are shown, and the inspector hides the
  settings of the row invariant, but keeps them. In a new view, it is off. An empty expression has
  no effect.
- **Arguments.** The inspector has a list of columns. The procedure is called for each row with the
  values of these columns, by position. The names of its parameters do not matter, and the app
  neither shows nor needs them. "Add Argument" is a menu of the columns that are not in the list
  yet. The user can drag the columns into another order and remove them. As for sorting, a column is
  shown with its header and letter, e.g. "Product (C)", or as "Column C" without a header. This is
  only a label: after moving the column and changing its header, it is "Item (F)", and the view
  stays the same. Changing the list never changes the expression.

```
large-order?
at-least(G1)
(region, amount) => region != "South" and amount >= G1
```

```scheme
large-order?
(at-least G1)
(lambda (region amount)
  (and (not (equal? region "South")) (>= amount G1)))
```

- **What it can use.** Everything that formulas of the sheet can use: definitions of the
  initializers and libraries, functions such as `count-if`, other cells, sheets and tables. So a
  view can depend on a cell in which the user types a limit, or use `is-overdue?` from the
  workbook's initializer. If a definition changes, the view follows. A blank cell has the same value
  as in a formula, so `??` can give it a default. The row invariant cannot change anything.
- **Moved and inserted columns** change nothing in what a view shows. A view remembers the columns
  themselves, not their letters or positions: if "Region" moves from B to D, the procedure still
  gets its values as the first argument. References to cells in the expression are adjusted as in
  formulas, e.g. `G1` becomes `H1`. As everywhere, this does not apply to references in the code of
  initializers and libraries.
- **Deleted columns.** Deleting a column that the view does not use has no effect on it. If the
  column is an argument of the row invariant, its position is kept and marked as deleted, since the
  values after it would move to other positions otherwise. The row invariant is then not applied:
  the view shows all rows that meet the column filters, together with an error, until the user
  removes it from the list, and adds another column if needed. The same applies if the expression
  refers to a deleted cell. Undoing the deletion restores the view.
- **Errors.** If the expression fails, or its value is not a procedure that accepts as many
  arguments as there are columns, the row invariant is not applied, and the app shows the error.
  While the expression has a syntax error, the rows stay as they were. A row for which the procedure
  fails is not shown, as it is not valid in a table. The app says how many there are, and shows the
  first error with its row.
- **Where errors are shown.** A view that does not work as defined has a red triangle in the
  sidebar, like code, and a red name in the menu for views. A deleted argument is found at once in
  all views. Whether an expression fails is only known after its view was active; the mark stays
  until the definition changes or the view is shown again.
- **Trust.** Row invariants are part of the code that the user is asked to trust. Before, a view
  with a row invariant cannot be selected. Views with only column filters can, unless they need
  formulas that were not computed.

**Column filters**

- **Columns.** The definition of a view lists the columns that can be filtered. The user adds and
  removes them there. Their order has no meaning, so they are shown in the order of the sheet. The
  list only shows which columns can be filtered, not how. Removing a column removes its filter.
- **Funnels.** While a view is active, the listed columns, and only those, have a funnel in their
  name, filled if the filter leaves out something. There, the funnels stay in sight while the rows
  scroll, cover no content, and also work without a header. If the column is too narrow, only the
  funnel is shown, instead of the letter. A click opens the panel of the column.
- **Changed columns.** The filters follow when columns are moved or others are inserted. Inserted
  columns are not in the list. Deleting a listed column removes it from the list together with its
  filter, and the rest of the view still applies.
- **Panel.** It has either a list of the values with checkboxes, their numbers of rows and a search
  field, or one condition. For numbers and dates: equal, not equal, greater, less, between. For
  text: is, is not, contains, does not contain, starts with, ends with. For all: is blank, is not
  blank. Values of another type do not meet a comparison. Everything else is a case for the row
  invariant.
- **Switching** between "Values" and "Condition" keeps both choices, also in the document. Only the
  selected one is applied.
- **List of values.** It is in the order of sorting, and as there, upper and lower case make no
  difference. Dates are grouped by day. Blank cells, errors, and values without an order, such as
  images, are one entry each. The list only has the values of rows that the rest of the view shows,
  and at most 1,000 entries. If the user unchecks some, values that appear later are shown. If the
  user starts with "None", they are hidden.
- **Menu of the cells.** The submenu "Filter" has "Show Only “North”", "Hide “North”" and "Filter by
  Column B…". These add the column to the list if needed. With "No View", they create a new view.
- **Combination.** A row is shown if it meets all column filters and the row invariant is true.

**While a view is active**

- **Look.** The numbers of the rows are blue. The markers between them are only for rows that the
  user has hidden, not for those that the filters leave out. A capsule at the bottom of the grid
  shows "15 of 36 rows", errors, and the button "Edit View…".
- **The view follows changes** of cells, formulas and definitions by itself, like tables do. The
  only exception are rows in which the user has edited a cell: they stay until the user clicks
  "Reapply" in the capsule or switches the view, so no row disappears while the user works on it.
- **Commands only change visible rows.** Copying, clearing, formatting, filling, replacing,
  inserting images and deleting rows leave out what the view hides. The sum of the selection does,
  too. Pasting goes into the visible rows, one after the other. This is different for rows that the
  user has hidden, which still belong to a selection.
- **Cutting and moving** need all rows. If the view hides some of the selected ones, the app says so
  and changes nothing.
- **Sorting** changes only the order of the visible rows, as for hidden ones.
- **Finding** leaves out the other rows, but the bar shows the number of matches in them.
- **Hidden rows.** A row is visible if neither the user has hidden it in this view nor the filters
  leave it out. Unhiding rows does not show those that the filters leave out.
- **Frozen columns and rows** and all sizes belong to the sheet and are the same in all views.
- **Inserted rows** count as edited ones, so they stay visible.
- **Merged cells.** All rows of a merged cell have its value in this column.
- **Change handlers** are not called when views change.

**Formulas and programs**

- **`filtered`** returns the values of a range in the rows that a view shows: `sum(filtered(E2:E36,
  "Large orders"))`. It names the view, so the result does not depend on which one is active, and
  edited rows count as they are. Only the filters and the row invariant matter: the header does not
  belong to the rows, and those that the user has hidden in the view do. Blank cells are part of the
  result, so the values of two columns correspond, as `sum-if` needs it. It is always up to date.
- **Errors.** `filtered` fails if the view does not exist, or if its row invariant cannot be
  applied, e.g. because one of its columns was deleted. If the view needs the formula itself, this is
  a circular reference. A formula beside the header can use the view, since finding the header needs
  no results of formulas: they do not count as text.
- **New names.** Renaming a view changes its name in formulas and row invariants, as for assets,
  where it is an argument of `filtered` or `view-rows` for this sheet. The app lists the code of
  programs that still contains the old name in quotes.
- **Views of programs.** Like commands, views can be added by code, with a procedure as row
  invariant:

```scheme
(add-view! "Overdue" '("C" "F")
  (lambda (due paid)
    (and (not (eq? paid #t)) (date-time<? due (now)))))
```

| Procedure | Description |
| --- | --- |
| `(add-view! name columns proc [sheet])` | Adds or replaces a view of a program |
| `(views [sheet])` | The names of all views of the sheet, in the order of the menu |
| `(view-rows name [sheet])` | The indices of the rows that the view shows. A command can go through them, and formulas can use them |
| `(remove-view! name [sheet])` | Removes a view of a program. Returns `#f` if there is none with this name |

- **Lifetime.** As for commands: these views are not saved, and Run Programs starts without any. In
  the menu, they are in a section of their own. The user can switch to them, but only the program
  can change them, so they have no funnels, and neither the sidebar nor the inspector shows them.
  They have the hidden columns and rows of the sheet. If the user has a view with the same name,
  adding one fails. A view stays active when the programs run again, if they add it again. Its
  columns do not follow when others are inserted, like the ranges of change handlers.
- **Commands** get all rows, as before: procedures that name a range, such as `range-clear!`, are
  about all of its cells.

**Model**

```swift
struct SheetView: Identifiable, Hashable, Sendable {
  let id: ViewID
  var name: String                         // unique in its sheet
  var rows: ClosedRange<Int>?              // nil for all below the header
  var rowInvariant: RowInvariant?
  var filters: [Int: ColumnFilter]         // by column, which are the ones with a funnel
  var hiddenColumns: IndexRanges           // instead of those of the sheet
  var hiddenRows: IndexRanges
}

struct RowInvariant: Hashable, Sendable {
  enum Argument: Hashable, Sendable {
    case column(Int)
    case deleted(String)                   // with its last header, for the inspector
  }
  var isOn: Bool                           // the rest is kept while it is off
  var columns: [Argument]                  // by position
  var predicate: String                    // an expression whose value is a procedure
  var syntax: CSSyntax
}

struct ColumnFilter: Hashable, Sendable {
  enum Values: Hashable, Sendable {
    case only(Set<FilterValue>)            // new values are hidden
    case except(Set<FilterValue>)          // new values are shown; empty for all
  }
  var values: Values
  var condition: FilterCondition?          // nil until the user has entered one
  var usesCondition: Bool                  // the other choice is kept, but not applied
}
```

`WorkbookSheet` gets `views`, saved in a new field of `Sheet`. `EngineView` computes the rows in the
background and records what they depend on. It applies the row invariant to all rows in one call, as
`EngineTable` does, and both share this code. Which view is active and which rows were edited is
state of the window. `GridGeometry` and the commands get the rows that the filters leave out from
there. A `SheetSnapshot` has them in its layout, together with the hidden ones of the view.
`VisibleRows` maps the rows of a selection to those that a command may change.

For `filtered` and `view-rows`, the rows of a view are the result of a formula that belongs to no
cell of the sheet. `EngineSheet` computes it when code needs it, and keeps it until something changes
that it has read, so any number of formulas can use a view. Dependencies and circular references work
as for cells. `ProgramHooks` holds the views of programs, and `ViewReference` finds the names of views
in formulas.

Not part of this: views with their own order or styles, and views of tables in the inspector.

### Finding and replacing

*This section is implemented.*

A bar above the formula bar finds text in cells while the user types it, and replaces it. Everything
that changes while the user goes through the matches is below the bar.

- **Commands.** The menu Edit has the submenu "Find": ⌘F opens the bar, ⌥⌘F with the field for
  replacing, ⌘G and ⇧⌘G go to the next and previous match, and ⌘E searches the content of the active
  cell. If a program or the output of the console has the focus, the commands are about its text. On
  iPhone and iPad, the toolbar has a button for the bar. While the user is typing a formula, the bar
  is disabled.
- **The bar** looks similar to the one for text in Mac apps: the text with the number of matches, the
  buttons for the previous and next match, where to search, "Done" and "Replace", which shows a second
  field below the text. If there is little space, only the buttons for the matches stay beside the
  text, and the others are below it. The text field keeps its length while the user goes through the
  matches. Messages, e.g. how many cells were replaced, are beside "Replace All", or below it if there
  is too little space.
- **What matches.** A cell matches if its content or the text that it shows contains the text. So
  `1,250` and `1250` both find a price that is shown as `1,250.00`, and `#ERROR` finds errors. The
  source of formulas is only searched with the button "Formulas", their results always. Images and
  checkboxes, programs and definitions of tables are not searched.
- **Options** are in the menu of the magnifying glass: Ignore Case, Wrap Around, and one of
  Contains, Starts With, Full Word, Whole Cell and Regular Expression. "Starts With" is about the start
  of a word, not of the cell. A regular expression defines itself which part of a cell has to match, so
  it cannot be combined with the others. The text field shows a symbol for it. Accents always make a
  difference.
- **Recent searches.** The same menu has the last 15 searches and the last 15 replacements of all
  workbooks. A search gets there when the user goes to a match, replaces something or closes the bar,
  not while typing. It remembers everything that the user has chosen, except for where to search, i.e.
  the button "Formulas" and the selector beside it. Searching the same text with other options
  replaces the old entry, but a regular expression and plain text are different. A replacement is
  shown as "From → To", or "From → (nothing)" if the text was removed. Choosing it restores both texts
  and all options of the menu, but does not replace anything yet.
- **Where.** What defines where to search is outside of the menu: the button "Formulas", which has the
  symbol ƒ(x), and the selector beside it. The bar searches the visible sheet, the cells that were
  selected when the user chose "Selection", or all sheets. Matches in hidden columns and rows are left
  out, but the bar shows their number.
- **Matches** are yellow, and the current one is orange. If only the shown text matches, there is a
  frame instead. The current match is the active cell. After the last match, the first one follows,
  unless "Wrap Around" is off. Return and Shift-Return go through them, and Escape closes the bar. The
  result follows when the workbook changes.
- **Replacing** changes all occurrences in a cell. "Replace" then goes to the next match, "Replace All"
  changes all cells and shows how many. The new text is read as if the user had typed it, so `a12`
  without the `a` becomes a number. But text never becomes a formula, and text with an apostrophe
  stays text. In regular expressions, `$1` is the first group, and `\n` a new line.
- **What stays.** If only the shown text matches, there is nothing to replace. A formula that would
  have a syntax error does not change. The bar counts both.
- **Undo and change handlers.** A replacement is one undo step, also in several sheets, and calls
  change handlers like pasting. While a program runs, it waits.
- **Programs** use `range-find` and `range-replace!` of `(lispsheets workbook)`, with the same rules and
  options. `range-find` computes the formulas that it needs and returns cell identifiers;
  `range-replace!` returns the number of changed cells. Both also search hidden columns and rows, since
  a program names exactly the cells. All code can call `range-find`, and formulas depend on the range
  that they search. As it also finds the text that cells show, the engine has the document with its
  formats while a job runs. Formulas are not computed again when only a format changes.

`CellSearch` has the rules and does not need the interface. `CellFinder` holds the state of the bar. It
searches a snapshot of the sheets outside of the main thread and stops when the user types on.
`SearchHistory` keeps the recent searches and replacements in the user defaults.

### Cut, copy and paste

*This section is implemented.*

The commands are in the menu Edit with the usual shortcuts, and in the context menu of the cells and
of the names of columns and rows. On iPhone and iPad, a long press on the selection opens it. In the
formula bar and in other text fields, the commands apply to the text.

**Copy**

- **Formulas.** Relative references move with the cell, and `$` keeps a column or row fixed. If
  `=A1+$B$1` is copied one row down, it becomes `=A2+$B$1`. A reference that would leave the sheet
  becomes `#REF`.
- **Styles.** The pasted cells look like the copied ones, even if the style came from the default of
  a column or row. What the copied cell does not have is automatic in the pasted one if the target
  would get it from a default.
- **Whole columns and rows** keep their default style and their width or height. They can only be
  pasted into whole columns or rows, or at a cell in the first row or column. The same applies to a
  whole sheet.
- **Other apps** get the text that the cells show, separated by tabs. Lists are written as in
  LispKit CS, e.g. `[1, [a, b], 2]`, and long texts are complete. If a single cell with an image is
  copied, they get the image: as PNG with at most 2048 pixels in each direction, and also the
  original file if the formula just loads it, also with limits for the size.
- **Other workbooks** get everything, including the assets whose names are in the formulas as
  arguments of `image-asset`, `read-asset` or `asset-path`.

**Cut**

- **When.** The cells stay where they are, with a dashed outline, until they are pasted. Escape
  cancels, and so does copying something else or moving the cells by inserting rows or columns.
- **References.** Formulas that refer to moved cells follow them, also to another sheet, and with
  `$`, too. For a range, this requires that all of its cells are moved. Moved formulas still refer to
  the same cells as before; on another sheet, they get the name of the old one: `=A1` becomes
  `=Data.A1`. References in programs do not change.
- **Tables.** If the whole region of a table is moved within its sheet, the table follows.
- **Another workbook.** There, the cells are pasted as a copy, and they are not removed here.

**Paste**

- **Where.** The cells go to the first cell of the selection. If the selection is a multiple of
  the copied range, they are repeated, so one cell can fill all selected ones. Cut cells are pasted
  only once. Empty cells of the range make the cells empty into which they are pasted.
- **Paste special.** "Values only" pastes the results of formulas, "Formula only" values and
  formulas, both without styles, and "Formatting only" just the styles. This is not possible for cut
  cells. If a formula has failed or was not computed yet, "Values only" pastes nothing and says so.
- **Text from other apps.** Tabs and line breaks separate the cells, and each is read as if the user
  had typed it. A formula with a syntax error becomes text.
- **Images from other apps.** The assets get the image, and the cell a formula with `image-asset`.
  An image without a name becomes `Image.png`. Copied files keep their name and format, and several
  files go into cells below each other. "Values only" and "Formatting only" are not possible. If
  the clipboard also contains text, as after copying cells in Excel, the text is pasted.
- **Assets.** An asset that the workbook already has is not stored again. If another one has the
  same name, the new one gets a number, and the pasted formulas refer to it. Undo also removes
  the asset. Clearing the cell does not, since programs may use it.
- **Image files** can also be dropped onto a cell, or chosen with Insert Image. An image can also be
  dragged from the list of the assets; the cell then gets the formula that loads it. Other files
  cannot be dropped onto cells; tables can be made from them in the list of the assets.
- **Sizes.** Columns do not grow when an image is pasted. A double-click on the border between two
  names fits them to the image. Automatic rows make room for the image in the width of its column.
- **Undo and change handlers.** Pasting is one undo step, and also moving cells. Change handlers
  are called once, with all cells of their range that have changed, including those that are empty
  now. Formulas that only follow moved cells are not among them.
- **While a program runs.** The cells are pasted when the program has ended.

### Filling cells

*This section is implemented.*

Cells can be continued in the ones next to them: formulas are copied as with copy and paste, and values
with a pattern become a series.

- **Square on macOS.** The selection has a small square at its bottom right corner, unless whole columns,
  whole rows or the whole sheet are selected. Dragging it fills cells below, above, or to one side, but
  only in one direction per drag. A dashed frame shows the new cells, and a label the last value. The
  grid scrolls at its edge. The drag stops at the end of the sheet, which does not grow. Escape cancels,
  and dragging back to the start changes nothing. Afterwards, the old and the new cells are selected.
- **Double-click** on the square fills down as far as the column to the left has content, or the one to
  the right if there is nothing to the left. Hidden columns do not count. It stops before a cell that
  already has content.
- **Autofill** in the menu Edit and in the menu of the cells is the way on iPhone and iPad, and it works
  without a mouse. The first rows with content are the start, and the rest of the selection is filled.
  If all rows have content, this applies to the columns.
- **Fill Down (⌃D) and Fill Right (⌃R)** copy the first row or column of the selection into the rest of
  it. They never make a series. While the user edits text, ⌃D deletes the next character as usual.

When filling down or up, each column is looked at by itself, and otherwise each row:

| Selected cells | New cells |
| --- | --- |
| Formulas | Copies. Relative references move, and `$` keeps a column or row fixed |
| Numbers with the same step | They continue. Fractions stay exact, and 0.1, 0.2 continues with 0.3 |
| A single number | Copies |
| A single date | The following days |
| Dates with the same step in days, months or years | They continue, also at the end of months: after 31 January and 28 February, there are 31 March and 30 April |
| Texts with the same start that end in a number | The number continues and keeps its zeros at the start |
| Names of days or months in the language of the workbook, long or short | The following names |
| Everything else, also formulas next to values | The cells are repeated in their order |

- **Backwards.** Up and to the left, a series runs backwards.
- **Option** does the opposite: a single number counts up by 1, and a series is not continued but copied.
- **Styles** are copied as when pasting, including borders and number formats.
- **Existing content** in the new cells is replaced, also in hidden columns and rows among them.
- **Merged cells** in the selection are repeated if there is room for whole copies. If another merged
  cell is in the way, nothing is filled, and the app names it.
- **Undo and change handlers.** Filling is one undo step. Change handlers are called once, with all
  cells of their range that have changed. While a program runs, filling waits until it has ended.
- **Programs** use `range-autofill!`, with the cells to start from and the cells to fill.

`FillPlan` holds which cells are filled, and `FillSeries` finds the pattern. The document gets the cells
like after pasting.

### Tables

A table is a definition; its rows come from its source. LispKit programs see it as a data frame of
`(lispkit data-frame)`.

```swift
struct TableDefinition: Identifiable, Sendable {
  let id: TableID
  var name: String                 // e.g. Sales; unique in its sheet. In sheet Data, formulas use Data.Sales
  var columns: [TableColumn]       // name and type
  var invariant: TableInvariant?   // row invariant: predicate and the columns it receives
  var tableInvariant: WholeTableInvariant?   // predicate that receives the whole table
  var source: TableSource
}

enum ColumnType { case automatic, integer, double, boolean, string, date, data, array, object }

struct TableInvariant: Sendable {
  var isOn: Bool                   // it is kept while it is off
  var columns: [String]
  var predicate: String            // e.g. (amount, units) => amount >= 0 and units > 0
  var syntax: CSSyntax
}

struct WholeTableInvariant: Sendable {
  var isOn: Bool
  var isOnRequest: Bool            // it is not checked when the table is loaded
  var predicate: String            // e.g. table => unique-column-values(table, "Name")
  var syntax: CSSyntax
}
```

The row invariant names the columns that its predicate receives. That is how `data-frame-filter` calls
predicates, so no new calling convention is needed. Missing values arrive as `#f`, as they do there.

**Valid rows.** Every table has an additional last column `valid?` of type `boolean`, which the app
computes when it loads the table. It is true if all values fit their column types, the row invariant
returns true, and the table invariant does not list the row. A row invariant that fails with an
error makes the row invalid, and the app shows the first error with its row. A value that does not
fit its type is read as missing. The row invariant is not called for a row if it needs such a value,
since the row is not valid anyway. A value that is missing in the source fits every type.

```
self.Sales.valid?                        // the property of all rows
self.Sales.valid?[3]                     // the property of one row
table-filter(self.Sales, r => r[2])      // the valid rows of a table with two columns
```

In Scheme, `(data-frame-ref sales 3 "valid?")` reads it. Programs cannot set it, it is not saved,
and the row invariant does not receive it. The name `valid?` is reserved, so a source column of that
name needs another name, for example with `AS` in a query.

**Table invariant.** A table can also have one invariant for the table as a whole, e.g. that each name
appears only once. Its predicate receives the table as a data frame. The column `valid?` already has
the results for the types and the row invariant. The app calls it each time it loads the table, so
after each change of the table and of anything else that the predicate reads.

| Result | Meaning |
| --- | --- |
| true, or an empty list | The table satisfies the invariant |
| A list of rows, counted from 0 | These rows violate it. They are not valid, and are marked like other such rows |
| false | The table violates it as a whole. The outline of the table in the sheet is orange, and the inspector and the sidebar say so, and the table view in red below the rows |
| An error, a row that does not exist, or anything else | The app shows the error. No rows are marked |

- **Marks only.** As for row invariants, the app never refuses an input. Otherwise, the user could not
  swap two names, since one of them appears twice in between.
- **`table-valid?`** is false in all cases but the first one, also if each row is valid.
- **One invariant.** Since it is code, it can check several conditions. `unique-column-values`
  checks that no value appears more than once, and `merge-invariant-results` combines results. Both
  are in `(lispsheets workbook)`: see [Workbook.md](Workbook.md).
- **Checks on request.** A table invariant can take long, e.g. if it compares all pairs of rows. So the
  user can choose for each table that the app only checks it on request: with _Check Now_ in the
  inspector and the table view, or _Check Table Invariant_ in the menus of its cells and in the sidebar.
  Loading the table and editing it never run such a predicate. The check runs in the background, and
  the user can stop it.
  - The result stays until the table, its definition, or anything else changes that the predicate has
    read. Then, the app discards it and removes the marks. It is not saved, and a check is no step for
    undo.
  - Without a result, `valid?` only covers the types and the row invariant, and `table-valid?` is false.
    This is no error, so the sidebar shows no symbol; the inspector and the table view say that the
    invariant is not checked.
  - A check makes everything pending that depends on the table, before and after the predicate runs. So
    a predicate that reads cells that depend on its table fails with a circular reference, like when
    the table is loaded. Otherwise, the result would change these cells and so discard itself.
  - If the user changes something else while the check runs, it starts again. If the change affects the
    table, it ends without a result.
- **Equality by type.** The type of a column determines which of its values are the same, e.g. dates
  that are the same point in time. Code gets this comparison as a procedure with `column-equality`. It
  and `unique-column-values` compare the same keys, so they always agree.
- **Names of columns** are text in the predicate. If the user renames a column, the app does not change
  them, but shows that the old name still appears there.
- **The table itself.** The predicate cannot use the table by its name, such as `Data.Sales`. This is a
  circular reference, since the table is still being loaded.

**Columns.** A table without declared columns has all columns of its source, with the types that fit
most of the values. A declared column can also have the type `automatic`, which means the same: the
type is found each time the table is loaded. The app shows the found type. A declared column that
the source does not have is an error, except in JSON and YAML, where objects may lack keys. Columns
of the source that are not declared are ignored.

**Conversions.** Files cannot write all types, so some values are converted:

| Source | Converted |
| --- | --- |
| CSV, TSV | Everything is text. Numbers, `true` and `false`, dates in ISO 8601 format, Base64 data, and JSON for arrays and objects are recognized. An empty field is a missing value. Text such as `007` is not taken for a number unless the column is declared so |
| JSON, YAML | Dates and Base64 data are text. In JSON, `2.0` is an integer, since JSON has only one type for numbers |
| SQLite | Dates are text, booleans are 0 and 1, arrays and objects are JSON |
| Region, program | Nothing. A cell with an error does not fit any type |

In all sources, an integer fits a column of type `double`, and a number without decimals a column of
type `integer`.

| Source | Stored in the definition | Editable in the app | Read again when |
| --- | --- | --- | --- |
| CSV, TSV, JSON or YAML asset | Asset name and format options | Yes, saved to the asset (not YAML) | The asset changes |
| Region of the sheet | Area; its first row holds the column names. Empty rows at its end are ignored | Yes, as cells | A cell of the region changes |
| Program | Source text whose last value is a data frame | No | Anything it read from sheets or tables changes, or on request |
| SQLite table | Asset name, name of the database table | Planned, saved to the database | The database asset changes, or on request |
| SQLite query | Asset name, SQL text, parameters | No | The database asset changes, or on request |

**Data frames of initializers.** The program of a table can use the definitions of the initializers.
If the workbook's initializer defines the variable `squares`, the program `squares` makes this data
frame a table:

```scheme
(define squares
  (make-table '("x") (map (lambda (i) (list (* i i))) '(1 2 3))))
```

Such a table is only computed again when the initializers run again. If the data depends on cells,
the initializer should define a function, which the program of the table calls, as in
`multiples(A1)`. The app then knows which cells the table needs.

If the setting `tableRefresh` is manual, tables are not read again when their source changes. The
app marks them as outdated until the user refreshes them. Tables from regions are an exception: they
always follow their cells, which can contain formulas. A formula in the region cannot use the table,
since this is a circular reference.

A YAML asset must contain a list of mappings, one per row, with the column names as keys.
`(lispkit data-frame)` has no YAML reader, so the app reads the file with YamlKit, the Swift library
behind `(lispkit yaml)`, and builds the data frame from the result. Reading a file this way does not
need the interpreter.

**SQLite.** To load a table, the app opens the database in memory, or its [live
file](#programs-and-asset-files) if there is one, for reading only. A query is a single `SELECT`
statement. Programs can read and write every database asset. The difference between the two SQLite
sources only concerns editing in the app, which is not implemented yet. For a database table, the
app can know which record each row comes from (by its `rowid` or primary key), so it can change, add
and delete records. If the database rejects a change, for example because of a constraint, the row
keeps its old values and the app shows the error. The rows of a query can come from several tables
or be computed, so there is not always a record to change. Views are treated like queries.

Further sources, such as a web address, can be added to `TableSource` later. An older app keeps a
source it does not know, and shows the table as unavailable.

### Working with tables

*Everything except the part "Databases" is implemented. This part is a proposal.*

Every table is edited where its rows are stored: in the cells of the sheet, in the file, or in the
database. Edits of a file are first [changes of the table](#unsaved-changes-of-a-table), until the
user saves them. There is a [mockup](https://claude.ai/artifact/DNNE3WRHDeDthm1UCUgfmk).

| Source | Values | Rows | Columns |
| --- | --- | --- | --- |
| Region of the sheet | Editable, except for formulas | Add, delete | Rename |
| CSV, TSV | Editable | Add, delete | Insert, rename, delete |
| JSON | Editable, except for lists and objects | Add, delete | No |
| SQLite table | Editable | Add, delete | No |
| YAML, SQLite view, SQLite query, program | No | No | No |

The type of a column belongs to the definition of the table, so it can be changed for every source.
YAML files stay read only, since writing them could lose comments and layout.

**Tables from assets**

- **Files first.** The user adds the files of a workbook to its assets, by dropping them or with "Add
  Files…", and then makes tables from them. "New Table" is in the context menu of CSV, TSV, JSON,
  YAML and SQLite files in the assets. The menu Insert, the menus of the sidebar and the one of
  the panel Tables have a submenu "Table from Asset" with the paths of all such files.
- **No copy.** The table refers to the file, which does not change, so this also works with locked
  files. Several tables can use the same file, each with its own delimiter and columns.
- **Result.** There is no dialog. The sheet that is visible, or was last, gets the table with the name
  of the file, and the app opens it. The inspector has the delimiter and the other settings. Of a
  database, it is the first table, and the user can choose another one in the inspector.
- **Delimiter.** For a new table from a CSV or TSV file, the app reads the first records with a tab, a
  vertical bar, a semicolon and a comma. It takes the delimiter that gives nearly all records the same
  number of fields, and more than one. If several fit equally well, the order above decides, since a
  comma is often part of numbers. If none fits, it is a comma, or a tab for a TSV file. The delimiter
  is saved with the table and does not change by itself, not even when the file is replaced. In the
  inspector, the user can choose another one, or type any single character.
- **Changes of the file.** If the file is renamed, moved or replaced, its tables follow. Before a file
  that tables use is deleted, the app asks. The tables then show an error until the file is back.
  Deleting a table keeps its file unless the user chooses "Delete Table and File".
- **Import.** "Table from File…" stays for files that are not in the workbook yet. It adds the file
  to the assets and makes the table in one step.

**Tables in a sheet**

- **Creating.** "New Table from Selection…" is in the context menu of the cells if several are
  selected, and in the menu Insert. A small dialog asks for the name and whether the first row
  contains the names of the columns, and shows the columns with the types that it has found. They
  stay automatic until the user chooses a type. Without such a row, the columns are called `column1`,
  `column2` and so on, and get other names in the inspector. The cells do not change.
- **Outline.** A thin line in a muted color surrounds each table. If the active cell is in the table,
  a tag with its name is above it, or beside it at the top of the sheet, and a handle at the lower
  right corner changes its area. A click on the tag selects the table. A value that does not fit the
  type of its column has an orange background, and rows that are not valid have a mark at the outline.
  Nothing else of the sheet looks different, and the outline is not printed or copied.
- **Inspector.** If the active cell is in a table, the toolbar offers "Table" beside "Format", like
  "View" for an active view. The tab has the definition of the table. The context menu of a cell in a
  table can open the table, change the type of the column, and remove the table. The cells stay.
- **Growing.** A value that the user types or pastes into the empty row directly below a table extends
  the table by this row, in the same undo step. Formulas do not, so a row with totals can follow. A
  column is added with the handle, or by inserting one inside the table. Until such a column has a
  name or content, it does not belong to the table. Programs do not extend tables by writing cells.
- **Names of columns.** If the user changes the cell with the name of a column, the column gets the
  new name in the definition and the row invariant, and in formulas that mention it after the table,
  such as `Data.Sales.amount`. The app shows where else the old name appears.
  If names only change their places, or if a formula computes them, nothing is renamed.
- **No overlap.** Two new tables cannot share cells, so a table in cells cannot be duplicated. Workbooks
  that already have tables with the same cells still work.

**Table view**

- **Look.** The table view looks like a sheet and uses all the space of the window. The names and
  types of the columns stay at the top, the numbers of the rows at the left, numbers are on the
  right, and booleans are checkboxes. A value that does not fit is shown as it is in the source,
  with an orange background. For formulas, it is missing. Rows are numbered from 0, as in formulas.
- **Widths.** The user drags the border of a column, or double-clicks it to fit the content. Widths
  are saved with the table by the names of its columns. They follow when a column is renamed, and two
  tables from the same file have their own. Changing a width does not load the table again. Columns
  without one fit their first rows.
- **Columns.** A click on a name opens a menu for changing the type, renaming the column, and removing
  it from the table. A column of a region cannot be removed, since it is a part of the cells. For CSV
  and TSV files, the submenu "Column in File" inserts, renames and deletes columns of the file. Each
  of these opens a dialog that names the file and the other tables with it that this concerns.
- **Rows.** The last line is for a new row. The context menu deletes rows.
- **Status bar.** Below the rows are two lines.
  - The first has the name of the table, its source with a lock that a click opens or closes,
    "Save" and "Discard" if the table is modified, the number of rows and of those that are not
    valid, and a menu for showing all, only the valid or only the invalid rows. A choice without any
    rows is disabled. The source of a
    region is its area. In a narrow window, the number of rows is the title of this menu. On iPhone
    and iPad, there is also a menu for adding and deleting rows.
  - The second has a message, and how formulas refer to the table; a click copies this. The message
    is the most important one: an error, a warning, or in gray the reason why the table cannot be
    edited. If there are more, a number shows how many, and a click shows all of them in full.
  - With a filter, a row that the user edits stays visible until the user chooses a filter again. If
    there is no other such row, all rows are shown after the edit. New rows are only possible with
    all rows.
  - If rows violate the table invariant, they are marked and the message names them. If the table
    violates it as a whole, or the invariant fails, there is only the message, in red.
- **Keys and clipboard** work as in a sheet: arrow keys, Return, Tab, Delete, copy and paste. Pasting
  more rows than the table has adds rows. Pasting more columns is refused, and nothing is cut off.
  Values, rows, columns or the whole table can also be copied into a sheet, where they stay numbers,
  dates and so on. Cut, Paste and Delete are disabled if the selected values cannot be changed.
- **iPhone and iPad** have the same view in the panel Tables.

**Editing a region in the table view**

Every change is an edit of the cells, with one undo step, so formulas, change handlers and the size of
the table follow as in the sheet. There is no lock and nothing to save. What is not possible has a
reason, which is shown below the rows.

- **Values.** Cells with formulas are read only, and formulas cannot be typed here. A value that does
  not fit its column is accepted and marked. If the user has chosen the type Text for the column, all
  input is text, also `42`. With an automatic type, input is read as in the sheet, so that it can
  change the type.
- **New rows** use the first empty row of the area, or the one below it. If this row has content, no
  row can be added. Nothing is pushed down.
- **Deleting rows** moves only cells in the columns of the table up, with their styles. Cells beside and
  below the table stay, and the area gets smaller. References to a deleted cell become `#REF`.
  References to cells that move, and ranges that start or end among them, follow. Other ranges stay as
  they are, such as one that goes beyond the end of the table. It is refused if merged cells are in the
  way, if a sheet view hides some of the rows, or if a range starts or ends among the cells that move
  and also contains cells beside the table.
- **Without rows**, the table keeps its names, or one empty row if it has no names.
- **Menu.** A right click on a value or on the number of a row opens a menu with "Delete Row", or for
  example "Delete 3 Rows" if the selection touches several ones. On a number outside of the selection,
  it selects this row first. The menu Edit has the same command. Dragging over the numbers, or a click
  with the Shift key, selects several rows.
- **No rows in between.** There is no command for inserting a row between others. New rows follow after
  the last one, since tables have no commands for the order of their rows.

**Columns of files and databases**

- **Mapping.** For each column of the table, the inspector shows the name, the type, and the column of
  the source from which it gets its values. All three can be changed.
- **Names.** A column can have another name in the table than in the source. Renaming it changes the
  definition, the row invariant and formulas, but not the source.
- **Choosing columns.** "Add Column" offers the columns of the source that the table does not use.
  Removing a column from the table does not delete it from the source. Dragging changes the order.
- **No column twice.** Two columns of a table cannot get their values from the same column of the
  source. The menu shows those that are used, but they are disabled. Older documents can have such
  columns. They still load, and the inspector marks them until the user has chosen others.
- **Missing columns.** If the source no longer has a column, for example after the file was replaced,
  the table fails to load, as before. The inspector marks the column, and the user chooses another one.
  The name and the type stay. The button "Use Columns of Source" discards all columns of the table
  instead, so that it has those of its source.
- **Changes of the source.** If the user chooses another delimiter, another table of the database or
  another query, and some columns of the table then do not exist, the app asks first. If the user
  agrees, the names, types, order and widths of the columns are discarded in the same undo step, and
  the table gets all columns of its source. Otherwise, the old setting is back. If no column is lost,
  there is no question.
- **Names in the first row.** If the user turns this on or off, the columns stay, since the app knows
  their positions in the file. It asks only if a column has no name there.
- **Invariants that need a missing column** are turned off by these changes, so that the user can adapt
  them. The question mentions this. For the table invariant, the app looks for the names as strings in
  its code.
- **Files without names** in the first row have the columns 1, 2 and so on.

**Where rows come from.** For each row, the app knows its place in the source: the row of the sheet, the
position of the record in the file, or the key of the record in the database, which is its `rowid`, or
the primary key if the table has none. Rows of views, queries and programs have no such place. The
following parts need it.

**Editing files**

- **Only what changes is written.** When the user saves the table, the app replaces the changed field in the text. All other
  characters stay, including quotes, line ends, and columns that the table does not declare.
- **Values.** The file gets what the user has typed, e.g. `2.50`. Values that do not fit the type of
  the column or that an invariant rejects are accepted and marked. Only what the format cannot hold
  is refused. An automatic type [follows when the table is saved](#unsaved-changes-of-a-table), e.g.
  from Integer to Text.
- **CSV and TSV.** A field gets quotes only if it contains a delimiter, a quote or a line break, or
  starts or ends with a space. Existing quotes stay. A record that is too short gets the missing
  delimiters. A new row has as many fields as the file has columns, and the line end of the others. If
  the file does not end with a line end, this stays so. Deleting a row removes only its record.
- **JSON.** Clearing a value writes `null`, since other programs may expect the key. If the object
  does not have the key, nothing changes. A value for a key that is missing adds it where other
  objects have it. A new object only has the keys with values, with the order and spaces of the
  others. If the type of a column is Text, `42` becomes text, too. Text that does not fit another
  type is written as a string. Lists and objects can only be changed in the text of the file. An
  object that has the same key twice cannot be edited.
- **Change handlers** do not run, since no cell changes.
- **Programs.** While a program changes the workbook, saving is refused. If a program uses the file
  through `live-asset-path`, the changes are saved in the current content of the live file, so that nothing
  is lost. Then the rule for [changes by the user](#programs-and-asset-files) applies: the app says
  that the programs have to run again.
- **Other users of the file**, such as other tables, formulas and the text editor, follow when the
  table is saved, even if tables are only refreshed on request.
- **Several tables with the same file** can be in different sheets, and can have different columns,
  delimiters and settings for the names.
  - **Edits.** Only one of them can have unsaved changes. Until they are saved or discarded, the
    others and the text editor are read only, and a message names the modified table. After saving,
    all tables with this file load again. The place of a record is only valid for the table that has
    read it, since another delimiter can lead to other records.
  - **Undo** of saving restores the file, and so all of its tables, in one step.
  - **Columns.** Inserting, renaming or deleting a column in the file concerns every table that uses
    it. Tables find columns by their names in the file. If a column is renamed in the file, the
    other tables use its new name as the source, and keep their own names. Without names in the
    file, they find columns by position, so the positions after an inserted or deleted column
    change in all definitions, as part of the same undo step. The table in which the user renames a
    column also uses the new name, and its formulas follow, unless it has its own name for the
    column. The last column of a file cannot be deleted. Before a column is deleted, the app
    lists the other tables that use it. They then show that it is missing.
  - **Tables with another delimiter** do not know the columns in the same way. Their definitions stay
    as they are, and the app names these tables before it changes columns of the file.
- **Locked files**, including databases, cannot be edited in a table or in the text editor. A double
  click in the table opens no field. Both say in gray that the file has to be unlocked. The user can
  still rename, move, replace and delete it. New files are [locked](#assets).

#### Unsaved changes of a table

Writing a file for each edit would be expensive: the file is copied, and all tables and formulas that
use it load again. So the edits of a table from a file belong to the workbook until the user clicks
"Save" or "Discard" below the table.

- **Who sees them.** Only this table. Formulas, other tables and programs use the saved rows.
- **Saving the workbook** in any way, also automatically, stores the changes in the workbook, but never
  writes the file of a table. After closing the workbook or after a crash, the table is still modified.
- **Checks.** The types and both invariants apply to the unsaved rows, and mark them as in a saved
  table. Invalid rows can be saved.
  - The types are checked with the edit. The invariants follow in the background, so typing never
    waits for them: the row invariant only for the rows that have changed, and then the table
    invariant for the whole table. If the user edits more meanwhile, the check starts again with the
    new rows. Until there is a new result, the last one stays visible.
  - If the table invariant is checked on request, "Check Now" checks the unsaved rows. The next edit
    discards the result.
  - If something else changes that an invariant has read, such as a cell, the check is repeated.
- **Types.** The app finds the types of automatic columns only when a table is loaded, so also when
  it is saved, but not for an edit, a new row, or a changed invariant. Until then, a value that does
  not fit the type is marked, as if the user had chosen this type. After saving, the column can have
  another type, e.g. Text, and the mark is gone. A column without any value has no type yet, so it
  accepts everything.
- **Settings.** While a table is modified, only its invariants and the widths of its columns can be
  changed, since they do not change how the file is read. A changed invariant is checked for all
  rows, and the unsaved changes stay, also with undo. The rest of the inspector, the menus of the
  columns and the commands for columns of the file are disabled.
- **Lock.** Before the file is locked, a dialog asks whether to save or discard the changes, or to
  cancel. The same happens before the file is replaced, or the file, the table or its sheet is
  deleted. Renaming or moving the file keeps the changes.
- **Newer files.** A program or another device can change the file meanwhile. The program does not fail,
  the changes stay, and a message says so. They still belong to the version that the user has edited,
  so the workbook keeps this version. "Save" asks whether to replace the newer file or to discard the
  changes. If the older version is lost, they can only be discarded.
- **Undo.** Each edit, saving and discarding is one undo step. For older versions of the file, the
  memory has only the parts that differ.
- **Representation.** `TableChanges` contains the new values by the position of the record in the
  file and the name of the column in the source, the new rows, and the deleted records. It does not
  contain positions of bytes, so that a database can use the same with one transaction for saving.
  `ModifiedTable` puts them together with the loaded rows.
- **Speed.** In a file with 100,000 rows and 5 columns, an edit takes 1 to 7 ms, and the first one after
  saving 16 ms for CSV and 25 ms for JSON. Saving takes 5 to 8 ms, and the tables then load in the
  background in 0.4 s for CSV and 0.8 s for JSON.

**Databases**

- **Choosing tables.** "New Table from Database…" lists the tables and views of a database in the
  assets, or of a new file. For the selected one, it shows the columns with their types and
  constraints, and the first rows. The user can add several tables at once. The inspector of the
  database asset has the same list, and the one of a table shows its schema.
- **Queries.** The same dialog takes an SQL query and shows its first rows. There is one field for each
  parameter. It takes a value or a formula, such as `=B1`, so the rows follow the cells. Such a query
  is only run in a trusted workbook.
- **Editing.** The app finds a record by its `rowid`, or by its primary key if the table has none. Each
  edit is one transaction. A new record is written when the user leaves its row, since its columns may
  depend on each other. If the database rejects an edit, the error is shown and nothing changes.
  Triggers and cascades of the database run as usual, and undo also takes back what they have changed.
- **Live files.** If a program uses the database through `live-asset-path`, edits go to this file.
  If the program has changed the file since an edit, this edit cannot be undone any more, since this
  would discard what the program has written.
- **Not in the app:** changing the schema. Programs can do this.

**Format.** A region has the information that it has no row with names, and an invariant that it is
off. A column gets an optional width and the name of its source column if it differs, and a parameter
of a query can be a formula.

**Steps.** Each one is a pull request:

1. Tables in a sheet: creating, outline, inspector, growing, renaming columns (implemented)
2. The new table view with column widths, the mapping of columns, and editing tables that are
   regions (implemented)
3. Editing CSV, TSV and JSON files (implemented)
4. Databases: choosing tables, parameters with formulas, editing records

Not part of this: procedures with which programs change the rows of a table, sheet views for tables,
and sorting in the table view.

### Assets

Assets are files that are stored in the workbook bundle, in its folder assets, with subfolders if
the user wants them. Copying or sending the workbook includes them. To save memory, the document
model does not contain their data, only a catalog with the name, size and digest of each file. The
contents are loaded from the bundle when a table or a program asks for them. Only new assets stay in
memory, and removed ones, so that the user can undo this. The app also adds an asset when the user
imports a file as a table, or pastes an image.

**Managing assets in the app.** The sidebar on macOS, and the panel Assets on iPhone and iPad,
list the files with their folders. Each change is one undo step.

- **Folders.** The name of an asset is its path, such as `Images/Logo.png`. Folders can be empty,
  and stay when their last file is moved or deleted. A folder and a file cannot have the same path.
  New folders and files get into the selected folder, or to the top level if nothing is selected. A
  click next to the rows or the Escape key removes the selection.
- **Adding.** Files and folders can be chosen or dropped onto a folder of the list. Hidden files are
  left out. If another file has the same name, the new one gets a number.
- **Renaming and moving.** The user edits the name in the list, including the extension, and drags
  files and folders to other folders. What is dropped onto a file gets into its folder. Formulas
  follow if the name is a literal argument of `image-asset`, `read-asset` or `asset-path`, and so do
  tables, which keep their file type. The text of programs
  does not change, since the app cannot know what a name means there. It shows where the old name
  still appears in quotes. Change handlers are not called.
- **Duplicating** copies a file, or a folder with everything in it, in the same folder. The copy gets
  a number.
- **Copy Path** copies the name with its folders, as the procedures for assets expect it.
- **Replacing.** A file can get new content under its old name. What uses it is computed again.
- **Deleting.** If the workbook uses the file, the app lists the places and asks first. The user can
  still delete it; formulas and tables that use it then fail.
- **Locking.** Programs cannot change or delete a locked asset. The user can still rename, move,
  replace and delete it, but has to unlock it before editing its text or its tables. A lock symbol in
  the list marks it. All files that the user adds are locked at first, also imported tables and
  pasted images. Files that programs create are not. Copies are locked if the original is, and a
  replaced file stays as it was.
- **Exporting** saves a copy outside of the workbook.
- **Uses.** For the selected file, the app shows the formulas, tables and programs that contain
  its name in quotes. It cannot find names that code computes, as in `=image-asset(A1)`.

If a program contains the name of a file that has changed, the app says that the programs have to
run again.

## Window on macOS

The window has three parts. iPhone and iPad keep an interface with a grid and panels.

- **Sidebar.** It lists the sheets with their initializers and tables, the programs and libraries,
  and the assets. Each section has a menu for adding something. A symbol marks code whose last run
  has failed, and tables with an error or with rows that are not valid. The arrow keys move through
  all sections.
- **Main view.** It shows one item: a sheet with the formula bar and the grid, all rows of a table,
  the source of a program, or the text of an asset. The tabs of the sheets are visible only below a
  sheet. Selecting an asset without text does not change the main view.
- **Inspector.** It belongs to what is selected: the format of the selected cells of a sheet, the
  definition of a table, the settings of a program, or an asset. A click into the main view brings
  its inspector back.
- **Buttons of the inspector.** The toolbar above it has a button for each thing that the inspector
  can show, as in Pages: "Format" and "View" for a sheet with an active view, otherwise only one
  with a symbol for the format, the table, the program or the asset. A click shows the inspector,
  and a click on the highlighted button hides it. There is no separate button for the inspector.
- **Tables in the inspector.** There is no button for saving. What the user types applies when the
  user leaves the field or presses Return, and other changes at once. Each one is an undo step. If
  something is not valid, it stays in its field with an error, and the table does not change. A
  dialog appears only for new tables.
- **Assets in the inspector.** It has a preview by Quick Look, the kind and size, a switch for
  locking, the encoding of text, the uses, and buttons for replacing, exporting and deleting.
- **Text of assets.** Files with at most 1 MB of text, such as CSV, JSON or Scheme, can be edited.
  The app takes over the text when the user pauses typing, and computes again what uses the file.
  Images and PDF files only have a preview.
  - The text has line numbers and fills the window like a table. A new line ends like the others in
    the file.
  - The text of a locked file can be scrolled, selected and searched, but not changed until the user
    unlocks it.
  - The status bar looks like the one of tables. The first line has the symbol and the name of the
    file, the lock, and the path of the asset; a click copies the path. The second line has the most
    important message, or else the number of lines, how they end and the encoding, and the position of
    the cursor.
- **Encoding of text.** The app detects the encoding of a file: by a byte order mark, then UTF-8 if
  the bytes are valid, and otherwise the encoding that fits best. In the inspector, the user can
  choose one of the most common encodings instead. This only says how the file is read and written,
  so it never changes the bytes, and it is also possible for a locked file. It is an undo step, and
  it is stored with the asset if it is not "Automatic".
  - The text, tables from CSV, TSV, JSON and YAML files, programs for `load`, and the search for uses
    of names read a file with the same encoding. `read-asset`, `asset-path` and `live-asset-path`
    return the bytes as they are. `write-asset!` writes a string in UTF-8, and the encoding is
    automatic again. With a bytevector, the choice stays.
  - Edits of the text and of tables are written with the encoding of the file, and a byte order mark
    stays. If the new data would seem to have another encoding, e.g. without its only umlaut, the
    encoding is stored with the asset.
  - If the encoding does not have a character, the file is not written. The text stays in the editor
    with an error, and a button converts the file to UTF-8. A table refuses the value. The button is
    also in the inspector.
  - While a table has unsaved changes, the encoding of its file cannot be changed.
- **Symbols of files.** Plain text, also CSV and TSV, has `text.document`, Markdown `text.page`, rich
  text such as RTF, Word and Pages `richtext.page`, and ZIP archives `zipper.page`. Databases have a
  cylinder. Programs, images and folders have the symbols that they also have elsewhere.
- **Code editor.** Programs, libraries and assets that `load` accepts also have syntax colors
  and marked brackets. The bar above a program shows the first syntax error. New lines are
  indented: in Scheme from the open bracket, in CS from its line. Undo is the one of the document,
  in steps of what was typed until the user paused. An interpreter of its own analyzes the code, so
  that this works while programs run; it never runs code.
- **Console.** A workbook has one console. It is below the main view and ends at the inspector. The
  toolbar and the menu View show and hide it. It has two pages:
  - **Output** is in the order of time: what programs have printed, and the expressions with their
    values and errors. Running the programs again adds a gray line and keeps this text.
  - **Errors** are those that the workbook has now, by sheet: of initializers, tables and cells, and
    before them those of the initializer and the libraries of the workbook. A click shows the place.
    An error of a program that an initializer loads belongs to this initializer.
- **Expressions in the console** are in the language that the menu behind the input shows, LispKit
  or CS. The menu in front of the input shows in the environment of which sheet they run, and can
  choose another one. Opening a sheet, or an initializer or table of a sheet, switches to this
  sheet. Definitions stay until the programs run again. An expression can change the workbook like a
  command: in one undo step, and not at all if it fails. The up and down arrow keys bring back
  earlier expressions.
- **Renaming.** Sheets, tables and programs get a new name in the sidebar, in the context menu or
  with the Return key, and tables in the inspector, too. The text stays where it is when it becomes
  editable. All formulas follow, in both syntaxes. The text of programs and of program tables does
  not change, since the app cannot know what a word means there. The app shows where the old name
  still appears. The name of a library is part of its source.
- **Moving.** The user drags sheets, programs and libraries in the sidebar to change their order, and
  tables within their sheet. Initializers stay first. The order has no effect on what is computed.
- **Duplicating.** The copy of `Data` is after it and is called `Data_2`. It has the cells, the
  styles, the initializer and the tables. Its formulas refer to its own cells, except for those that
  contain the name `Data`, which still means the original. Tables, programs and libraries can be
  duplicated in the same way. The copy of a table reads the same file or the same cells. The copy of
  the library `(my tax)` defines `(my tax_2)`, since two libraries cannot have the same name.
- **Selecting cells by name.** The field beside the formula bar shows the selected cells. Another
  name selects other ones, such as `B3`, `B2:C9`, `B:D`, `3:5` or `Data.B3`.
  If they are not visible, the sheet scrolls so that they are in the center.
- **Sums.** If several cells are selected, the sum and the average of their numbers and the number of
  cells that are not empty are in a glass bubble at the bottom right of the sheet, together with the
  name of the selection. They have the format of the first cell. Numbers with more than 16 characters
  get fewer decimals or an exponent. Clicks go through the bubble to the cells below it.
- **Back and Forward** go through the items that the main view has shown. Deleted ones are left out.
  If the visible item is deleted, the last sheet appears, and Undo brings the item back.
- **Commands** run in the visible sheet, or in the one whose initializer or table is visible.
  Otherwise, it is the last one of these.
- **Menu bar.** The commands of the toolbar are in the menus Insert, View and Programs, too.

The inspector is the one of SwiftUI, outside of the `NavigationSplitView`, so that it has the full
height of the window. On macOS 27.0, this combination is
[reported to crash](https://developer.apple.com/forums/thread/836901) while the sidebar is resized.
On macOS 27.2.1, tests with simulated drags did not show this.

## Programs and evaluation

Each open workbook has one LispKit context of its own, with these environments:

- **One workbook environment**, in which the workbook's initializer runs.
- **One environment per sheet**, in which the sheet's initializer, formulas and table programs run.

Loaded libraries belong to the context, so all sheets share a library and its internal state. Two
open workbooks share nothing.

Each sheet has its own LispKit environment, so two sheets can define a function of the same name.
LispKit environments have no parent, so the app copies the definitions made by the initializer, and
by the programs it loads, into each sheet's environment. A variable that a workbook program
reassigns later with `set!` is therefore not updated in the sheets; shared mutable state belongs in
a hash table or a box.

### Opening a workbook

1. Read the document and show the last known results.
2. If the code is not trusted, stop here and ask the user.
3. Register the workbook's libraries. LispKit loads each one when it is first imported, so their
   order does not matter. Then create the workbook environment, bind the sheets, and run the
   initializer.
4. For each sheet, create its environment, copy the workbook definitions, bind the sheets, and run
   the sheet's initializer with this sheet as `self`, which is `(current-sheet)` in LispKit syntax.
5. Call `populate` of each sheet that has not been populated yet, if its initializer defines this
   procedure and has not failed. It fills a new sheet and runs only once. The tables are loaded
   before, so that `populate` can read them.
6. Load the tables that are not loaded yet and check their invariants.
7. Compute the formulas, each in the environment of its sheet.

In a workbook that is not trusted, the app still loads tables from assets, since this runs no code.
It does not check their invariants and says so.

A changed program or library starts again at step 3, with all workbook libraries registered again
and new environments, so definitions that were removed really disappear.

### Sheet population process

Steps 4 and 5 are the population process of a sheet: create its environment, run its initializer,
and call `populate` if the sheet has not been populated yet. It runs in these cases:

- **The workbook opens.** The process runs for every sheet. All initializers run before the first
  `populate`, so `populate` can read cells of other sheets whose formulas need the definitions of
  those sheets.
- **The user adds a sheet while the workbook is open.** The process runs for this sheet only. The
  new sheet is then available by name in the environments of the workbook and of all other sheets.
- **A sheet is duplicated.** The copy gets its own environment and runs its initializer. It takes
  over `isPopulated` from the original, so `populate` does not overwrite the copied cells.

`populate` is a programmatic template for an empty sheet. So a sheet in which a cell has content is
not populated, even if it never was before. Styles do not count.

### Loading tables

LispKitCS asks a sheet for a table while a formula is being evaluated, and no code may run inside
that request. If the table is not loaded, the evaluation fails at once, and the app ignores what it
has computed since the request. It then loads the table and repeats the evaluation. So the order in
which tables are loaded does not matter, and a table can depend on formulas that need other tables.
Usually, nothing has to be repeated, since the app loads the tables before the formulas.

- **Program tables** are evaluated like a formula, which records the cells, ranges and tables they
  read. The app uses those dependencies to decide when to load the table again. Invariants are
  evaluated in the same way, so they can read cells, too.
- **Region tables** consist of the results of their cells. Formulas in the region are computed
  first. The app then converts the columns to their declared types and adds the column `valid?`.
- **Circular references.** A table that needs itself, through other tables or formulas, is reported
  as a circular reference.
- **Initializers** cannot read tables, since these are loaded afterwards.
- **Stopping.** If the user stops a table that takes too long, it fails until it is refreshed or its
  definition changes.

### Writing cells

LispKitCS only offers reading, because every formula must see an unchanged sheet while it is
computed. Writing is therefore a library of the app, `(lispsheets workbook)`, which works only while
a program may write.

| Code | Reads | Writes |
| --- | --- | --- |
| Formulas, invariants, table programs | Yes | Error |
| Initializers of the workbook and its sheets, and programs they load | Yes | Error |
| `populate` procedure of a sheet | Yes | Yes |
| Commands started by the user: menu, button, console; change handlers | Yes | Yes |

- A write takes effect at once, and later reads of the same program see it. Formulas that depend on
  the cell become pending.
- All writes of one run are a single undo step. The document gets them when the run has ended. If the
  run fails or is stopped, nothing changes.
- If a program that may write reads a pending formula, that formula still cannot write.
- **Editing meanwhile.** While such a program runs, the user cannot edit cells. If the workbook
  changes in another way, for example because the user adds a sheet, the writes of the program are
  discarded, and the app says so.
- **Tables.** All tables are loaded before the program starts. No other code can run while the program
  runs, so a table that depends on changed cells can only be read again if this needs no code: it is a
  region without pending formulas and without invariants. Reading another changed table is an
  error. All tables are up to date again after the run.

### Library `(lispsheets workbook)`

A `sheet` argument of `#f` means the current sheet. A `cell` is a cell identifier or a name such as
`"B3"`; a `range` is a range or a name such as `"A1:C9"`.

| Area | Procedures |
| --- | --- |
| Workbook | `workbook-sheets`, `workbook-sheet` |
| Cells | `cell-set!`, `cell-clear!`, `cell-formula`, `cell-formula-set!`, `cell-input`, `cell-input-set!` |
| Ranges | `range-set!` (a list of rows), `range-clear!`, `range-fill!`, `range-autofill!`, `range-sort!`, `range-find`, `range-replace!` |
| Merged cells | `range-merge!`, `range-unmerge!`, `merged-ranges`, `cell-merged-range` |
| Rows, columns | `rows-insert!`, `rows-delete!`, `columns-insert!`, `columns-delete!`, `rows-move!`, `columns-move!`, `row-count`, `column-count`, `rows-add!`, `columns-add!`, `column-width`, `column-width-set!`, `row-height`, `row-height-set!`, `columns-hide!`, `columns-unhide!`, `hidden-columns`, `rows-hide!`, `rows-unhide!`, `hidden-rows`, `frozen-columns`, `frozen-columns-set!`, `frozen-rows`, `frozen-rows-set!` |
| Styles | `cell-style` (own), `cell-effective-style` (with the defaults), `cell-style-set!`, `cell-style-update!`, `range-style-update!` |
| Tables | `table-names`, `table-schema`, `table-valid?`, `table-invalid-rows`, `table-refresh!`, `unique-column-values`, `column-equality`, `merge-invariant-results` |
| Assets | `asset-names`, `asset-exists?`, `read-asset`, `image-asset`, `asset-path`, `live-asset-path`, `write-asset!`, `delete-asset!` |
| Buttons | `button`, `button-cell`: see [Buttons in sheets](#buttons-in-sheets) |
| Views | `add-view!`, `views`, `view-rows`, `remove-view!`: see [Sheet views](#sheet-views) |
| Commands | `add-command!` (a name for the menu and a procedure without arguments); procedures for listing and removing commands, and for change handlers: see below |

The user alone sets up the structure of a workbook. Programs cannot add, rename or delete sheets, and
they cannot create, change or delete table definitions.

Reading cells, ranges and tables stays with `(lispkit cs)`: `A1`, `cell-ref`, `range-values`,
`Data.Sales`. Styles are association lists, and changing a style recomputes nothing, since formulas
do not depend on styles. Styles and sizes can only be read by programs that may write.
[Workbook.md](Workbook.md) describes all procedures.

The menu Commands lists the commands of the workbook and those of the selected sheet. A command
of the workbook runs with the selected sheet as the current sheet, a command of a sheet with its own
sheet.

```scheme
(define (populate sheet)
  (range-set! sheet "A1:B1" '(("Region" "Total")))
  (range-style-update! sheet "A1:B1" '((bold . #t) (background . "#DDEBF7")))
  (cell-formula-set! sheet "B2" "sum(self.Sales.amount)"))

(add-command! "Mark large totals"
  (lambda ()
    (if (> (cell-ref #f 1 1) 1000)
        (cell-style-update! #f "B2" '((color . "#C00000"))))))
```

### Change handlers

Formulas and tables already follow changed cells, but they cannot write. A change handler is a
procedure that may write and that the app calls after the user has edited cells, for example to
enter the date in column C when someone fills in column B. Usually, an initializer adds it:

```scheme
;; `cells` is the list of the changed cells
(define (enter-date sheet cells)
  (for-each (lambda (cell)
              (cell-set! sheet (cell-id sheet 2 (cell-id-row cell)) (date-time)))
            cells))

(add-change-handler! #f "B*" enter-date)
```

| Procedure | Description |
| --- | --- |
| `(add-change-handler! sheet range proc)` | Adds a handler and returns its identity, an integer. Several handlers can cover the same cell |
| `(change-handlers sheet [cell])` | An association list of the handlers that a change of this cell triggers, or of all handlers of the sheet. It maps identities to pairs of a range and a procedure, in the order in which the handlers run |
| `(remove-change-handler! sheet id)` | Removes a handler. Returns `#f` if there is none with this identity |

- **Who can call them.** Initializers and programs that may write, so a command can switch a handler
  on or off. Formulas can only call `change-handlers`.
- **Lifetime.** Handlers belong to the running programs and are not saved. Run Programs and opening
  the workbook start without handlers, so an initializer does not add them twice. Handlers that a
  command has added are gone then. Deleting a sheet removes its handlers.
- **Identities** are unique in the workbook and are not used again until the programs run again.
- **Changes by a handler.** If a handler adds or removes handlers, this takes effect with the next
  edit. If a command or handler fails, the handlers are as before. Undo does not change them.

Rules:

- **What triggers it.** Only direct edits: the user types into cells of the range, clears them,
  pastes into them, fills them, replaces text in them, or moves cells out of it or into it. Changes
  by a program are not direct edits, even if the user has started it, such as a command. New results
  of formulas, changed styles, inserted or deleted rows and columns, undo and redo do not trigger it.
- **No chains.** Changes by handlers, commands and `populate` do not trigger handlers, so handlers
  cannot call each other endlessly.
- **One call per edit.** The handler gets two arguments: the sheet, and a list of the changed cells
  in its range. So the same procedure can be a handler of several sheets. If several handlers match,
  they run in the order in which they were added.
- **Level.** A handler always belongs to one sheet, which is the current sheet while it runs. The
  workbook's initializer can add handlers to several sheets with a loop over `(workbook-sheets)`.
- **Writing.** A handler can do what a command can, with the same limits.
- **Undo.** The edit and everything that its handlers write are one undo step. The exception are
  several edits before the handlers can run, e.g. while the initializers run: then, what the handlers
  write are separate steps.
- **Errors.** If a handler fails or is stopped, the writes of all handlers of this edit are
  discarded. The edit stays, and the app shows the error.
- **Trust.** Handlers do not run in a workbook that is not trusted.
- **Typing while a handler runs.** The app accepts further edits, shows them at once, and applies
  them when the handler has ended. Then, they can trigger handlers, too.
- **Indicator.** If a handler takes longer than a moment, the formula bar shows a progress
  indicator. Stop ends the handler.
- **Moved ranges.** The range is text in a program, so it does not follow when the user inserts or
  deletes rows or columns, like all other references in programs. Whole columns avoid most problems.
- **Old contents.** The handler does not get what the cells contained before the edit. This can be
  added later as an optional third argument.
- **New sheets.** A loop in the workbook's initializer does not reach sheets that the user adds
  later. The user has to run the programs again.

### Managing commands

Commands get procedures like those for change handlers. The name of a command is its identity, so
adding a command with a name that exists replaces it.

| Procedure | Description |
| --- | --- |
| `(add-command! name proc [sheet])` | Adds or replaces a command |
| `(commands [sheet])` | An association list of names and procedures, in the order of the menu |
| `(remove-command! name [sheet])` | Removes a command. Returns `#f` if there is none with this name |

- **Level.** With a sheet, they apply to the commands of this sheet. Without one, they apply to the
  level of the running program: the workbook for its initializer and its commands, otherwise the
  sheet to which the program belongs.
- **Who can call them.** As for handlers: initializers and programs that may write; `commands` can be
  called by all code. So a command can add others or remove itself, e.g. after a setup.
- **Lifetime.** As for handlers: commands are not saved, and Run Programs starts without any.

### Buttons in sheets

*This section is implemented.*

A button is the result of a formula, like an image. So it can depend on other cells, it is copied,
moved and saved like every formula, and the format of the document has nothing special for it.

| Formula | What a click does |
| --- | --- |
| `=button("Mark large totals")` | Runs the command with this name |
| `=button("Approve", "Approve order")` | Runs the command “Approve order” |
| `=button("Next month", => move-month(1))` | Calls a procedure without parameters. The menu needs no command for this |
| `=button("Approve", "Approve order", "#2F6FDE")` | The same as the second one, but the button is blue |
| `=if D3 == "open" then button("Approve", approve) else "Done"` | The button only exists while the order is open |

- **Rules of a run.** They are those of commands: the program can write, everything is one undo
  step, and a failure changes nothing. Change handlers are not called.
- **Which command.** The name is looked up when the user clicks. A command of the sheet with the
  button comes before one of the workbook, and that sheet is the current one.
- **Which button.** `(button-cell)` returns the identifier of the cell with the button, so one
  command can serve the buttons of many rows. It is `#f` if the program was started in another way,
  and in formulas.
- **Clicks.** The grid handles them (`SheetGrid.useControl`), as frozen cells do not get any. A
  click runs the program and does not select the cell. While a program that can write runs, clicks do
  nothing, so a double click runs a slow command only once. A quick one has ended before the second
  click and runs twice, as with other buttons of the system. What the user is typing is entered
  first; if the button depends on it, it is computed before it runs.
- **Dimmed buttons.** A button is dimmed if there is no such command, if the document cannot be
  edited, or while a program runs for longer than a moment. In the first two cases, a click selects
  the cell, so that the user can look at the formula.
- **Selecting the cell.** On the Mac with the arrow keys, by dragging, with Option-click, or by
  name; a right click opens the menu for the cell. On iPhone and iPad by holding a finger on the
  button.
- **Keyboard and VoiceOver.** The space bar presses the button in the active cell. VoiceOver reads
  the title, and has an action for selecting the cell.
- **Style.** The button fills its cell, also a merged one, except for a small margin, where the
  background of the cell is visible. Font, color and alignment apply to the title, which is in the
  center by default. The border of the button has the color of the title.
- **Color.** The third argument is the color of the button: a string such as `"#2F6FDE"`, also
  without `#`, or a color object, e.g. `color(0.2, 0.4, 0.9)`, if an initializer imports
  `(lispkit draw)`. The same is possible for the colors of styles in programs. Without the argument,
  or with `#f`, the button is gray. It does not depend on the background of the cell.
- **Trust.** In a workbook that is not trusted, the cell shows the title as text.
- **Inserting.** Insert > Button… and the menu of the cells ask for a command and a title, and enter
  the formula into the active cell.
- **Copying.** Other apps get the title. "Values only" is not possible, since a cell cannot contain
  a button as a value.

### Checkboxes in sheets

*This section is implemented.*

A checkbox is a format for booleans, not another kind of cell. So formulas and programs work with
`true` and `false`, e.g. `=count-if(C2:C20, true)` or `=all-true(C2:C20)`.

| Content of a cell with the format `checkbox` | What it shows |
| --- | --- |
| A boolean | A checkbox that the user can change |
| A formula with a boolean as its result | A dimmed checkbox, which the user cannot change |
| Nothing | Nothing |
| Anything else, or an error | The same as without the format |

- **Look.** The checkbox is in the center of the cell unless the style aligns it. Its size and color
  follow the font. Without the format, booleans are shown as `true` and `false`, also in the center.
- **Clicks.** A click on the box changes it and selects the cell. A click on the rest of the cell
  only selects it. Option-click, or holding a finger on the box, selects the cell without a change.
- **Keyboard.** The space bar changes the checkbox in the active cell. If the cell is empty, it gets
  a checked one. If several cells are selected, all of their checkboxes get the new value of the
  active one, as one undo step. The Delete key makes cells empty, but they keep the format.
- **An ordinary edit.** Changing a checkbox is like typing `true` or `false`. It can be undone,
  formulas are computed again, and change handlers run. It needs no trust. While a program is
  writing, it is refused, like other edits.
- **Inserting.** Insert > Checkboxes and the menu of the cells give the selected cells the format, and
  put unchecked checkboxes into the empty ones, as one undo step. Whole columns and rows only get the
  format.
- **Programs.** `(range-style-update! sheet "C2:C20" '((format . checkbox)))` sets the format.
- **VoiceOver** reads “Checked” or “Unchecked”, and its default action changes the checkbox.
- **Older versions of the app** show `true` and `false`, and keep the format when they save.

### Programs and asset files

Code works with the data of assets or with private copies, never with the files in the document.
`read-asset` and `image-asset` return the data. `write-asset!` and `delete-asset!` change assets, and
need a program that may write.

**Files.** Many procedures of LispKit need a file. `(asset-path name)` copies an asset into a private
folder and returns the path, as in `(open-database (asset-path "Shop.sqlite"))`. Only the assets that
code asks for are copied, so a workbook with many assets does not start more slowly. The folder is
not LispKit's current directory. Otherwise, `(load-csv-data-frame "Products.csv")` would only work if
other code had called `asset-path` before.

- **Programs that may write** get a file that they can change, or create if there is no such asset.
  When the program ends successfully, changed and new files become assets. The app compares the size
  and date of the files first, and reads only those that differ. Changes of a file also become
  visible to `read-asset`, tables and formulas that the program reads before it ends. If the program
  removes a file, the asset stays, since only `delete-asset!` deletes it.
- **Formulas, initializers and all other code** get a copy that is only for reading. It is kept until
  the asset changes, so it is copied only once.

**One step.** The assets change together with the cells when the program succeeds, in one undo step.
If it fails, nothing changes. What uses a changed asset is computed again. Change handlers are not
called.

**Live files.** With `asset-path`, a command copies a database each time, and cannot leave it open.
`(live-asset-path name)` returns a file that all programs share. It is copied once and stays until
the programs run again. Initializers can call it, too, so they can open a database that all commands
use. Formulas cannot.

| | `asset-path` | `live-asset-path` |
| --- | --- | --- |
| Copying into the private folder | In each program that uses it | Once |
| Database can stay open between commands | No | Yes |
| Changes get into the workbook | When the program succeeds | When the workbook is saved |
| Undo, and taking changes back if the program fails | Yes | No |
| Old versions stay in memory for undo | Yes | No |
| Locked asset | Copy that is only for reading | Copy that is only for reading |

- **Current data.** While there is a live file, tables, formulas and `read-asset` read this file. The
  app compares its size and date after each program, and computes again what depends on it.
- **Saving.** The system only saves a workbook if there is something to undo. So a program that only
  changes a live file adds an undo step, which has no effect on the file. Undoing other steps keeps
  the current data of such assets, too.
- **Locked databases.** If a program leaves a transaction open that locks the whole database, the app
  cannot read it. The workbook is still saved, with an earlier version of this asset, and the app
  shows a message. The next program that ends adds an undo step, so that the system saves again. The
  user cannot lock, move or delete the asset until the transaction has ended.
- **Changes by the user.** If the user locks, renames, moves, replaces or deletes the asset, the
  workbook keeps the changes made so far, and ignores later ones. The app says that the programs have
  to run again.
- **Not the file in the document.** Programs never get the path of the file in the document. The
  system replaces the document when it saves, so changes of an open database could be lost, and it
  could copy a database in the middle of a transaction. New assets have no file before the first
  save.

**Locked assets.** `write-asset!` and `delete-asset!` fail if the user has locked the asset, and
`asset-path` and `live-asset-path` return a copy that is only for reading, for programs that may
write, too. This copy never gets back into the assets. Since new files are locked, the console says so
when `live-asset-path` returns such a copy for the first time.

**Running programs again.** If a program writes an asset with the extension `.scm` or `.lcs`, the app
says that the programs have to run again, as after a change by the user. For other assets, it does
not, since the program itself knows what it has changed.

## Bundle format

A workbook is a folder that Finder and Files show as one file. Its type,
`net.objecthub.lispsheets.workbook`, is exported by the app and conforms to `com.apple.package`.
Programs, libraries and assets are ordinary files. Everything else is stored as [protocol
buffers](https://protobuf.dev). Unordered content is sorted, so saving an unchanged part gives the
same bytes.

```
Sales.lispsheets/
  workbook.pb                   format version, order of sheets, list of programs, settings, and
                                the folders of the assets that are empty, and the
                                names of the locked assets
  programs/
    p-7f3a.lcs, p-c81d.scm      the initializer and the other programs (.lcs or .scm)
  libraries/
    l-2b9e.sld                  one file per workbook library
  sheets/
    s-91c2/
      sheet.pb                  name, layout, cells, styles, table definitions, isPopulated
      initializer.lcs           the sheet's initializer; can be empty
  assets/
    Orders.csv                  under the names the user gave them
    Shop.sqlite
  edits/
    t-5d10.pb                   unsaved changes of a table, and if the file has changed since, its
                                earlier version
  cache/
    s-91c2.pb                   last shown results; can be deleted at any time
```

### Schema

The schema is the file [`Format/WorkbookFormat.proto`](../Format/WorkbookFormat.proto). This is the
part about cells, shortened:

```proto
message Sheet {
  string name = 1;
  bool is_populated = 2;
  // ... layout, default styles
  repeated Style cell_styles = 11;   // the distinct styles of the cells
  repeated Row rows = 12;            // only rows that have cells
  repeated Table tables = 13;
  uint32 column_count = 15;          // the size of the sheet
  uint32 row_count = 16;
  repeated IndexRange hidden_columns = 17;
  repeated IndexRange hidden_rows = 18;
}

message Cell {
  uint32 column = 1;
  optional uint32 style = 2;         // an index into cell_styles
  oneof content {
    Value value = 3;
    Code formula = 4;                // source and syntax
  }
  optional string input = 5;         // what the user typed, if it differs
  repeated Object objects = 6;       // the objects to which the value refers
}

message Value {
  oneof kind {
    bool boolean = 2;
    sint64 integer = 3;
    double real = 6;
    string string = 9;
    string symbol = 10;
    List list = 13;
    uint32 object = 14;              // an index into objects
    string date_time = 15;           // ISO 8601 with time zone
    // ... one field for each other kind of LispKit value
  }
}

message Object {
  oneof kind {
    string string = 1;
    bytes bytevector = 2;
    string uninterned_symbol = 3;
    Vector vector = 4;               // its elements are values, so they can refer to objects
    HashTable hash_table = 5;
    bytes bitset = 6;
  }
}
```

The Swift code for reading and writing is generated from the schema and checked in, so building the
app does not need the generator. It uses Apple's
[SwiftProtobuf](https://github.com/apple/swift-protobuf) package.

### Serializing cell values

A value and the objects to which it refers are stored in the same `Cell` message. Values refer to
objects by their index in the list `objects`, so a vector or hash table can contain itself, and an
object that occurs twice is still one object after reading the document.

| Part of a value | Where it is stored |
| --- | --- |
| Numbers, booleans, characters, symbols, date-times, JSON values, lists | In the value itself, since they have no identity that has to be kept |
| Vectors and hash tables | Always in the list of objects |
| Strings, bytevectors, bitsets and uninterned symbols | In the value itself, or in the list of objects if the value refers to them more than once |

A vector whose first element is 1 and whose second element is the vector itself is stored like this:

```
value   { object: 0 }
objects { vector { elements { integer: 1 }  elements { object: 0 } } }
```

**Writing.** An object gets its index when the encoder reaches it for the first time. The content of
vectors and hash tables is written later, when the index is already known, so a reference back to
an object ends there and does not start an endless recursion. The entries of hash tables are sorted
by their encoded keys, so equal values give the same bytes. Two cell values are compared by these
bytes.

**Reading** takes three steps:

1. Create all objects. Vectors and hash tables are still empty.
2. Fill the vectors and hash tables. All objects exist now, so every index can be resolved.
3. Copy the result into the cell value. This checks the limits, computes the buckets of the hash
   tables, since their keys are complete only now, and makes those tables immutable that were
   immutable before.

**Copying** a value for a cell or for a program works the same way: it creates the copy of a vector
or hash table empty, remembers it, and fills it later. Two cells never share an object.

**Difference from LispKit's `serialize`.** Both keep a list of objects. LispKit writes CBOR that only
LispKit can read, and its structure follows LispKit's internal types. The app has its own schema, so
documents stay readable when LispKit changes. It accepts the same types of values.

### Why not JSON

The first version of the format used JSON. It is readable, shows small differences under version
control, and can be repaired by hand. It has no form for most LispKit values, though, so these would
need an encoding of their own inside JSON. With protocol buffers, one schema describes values and
document, fields that an older app does not know are kept without extra code, and files are smaller.
Programs and libraries, for which differences matter most, stay text files.

### Compatibility

- **Newer documents.** `version` is the version that wrote the file, `minimum_reader` the oldest one
  that can read it. An app below `minimum_reader` refuses to open the document and names the version
  needed.
- **Unknown parts.** Unknown files, and unknown fields of all larger messages, are kept and written
  back. A cell with an unknown kind of content is shown as unavailable and also written back.
- **Damaged parts.** `workbook.pb` must be readable. Any other damaged file is reported and shown as
  unavailable, and its original bytes are kept when saving, so one bad sheet does not make the
  workbook unusable.
- **Names.** Asset names are compared without regard to case and Unicode normalization, and may not
  contain `/`, `:` or start with a period, so a bundle works on every file system. Paths that lead
  out of `assets/` and symbolic links are rejected.
- **Changes of the schema.** The number, type and meaning of a field never change, and numbers of
  removed fields are not used again. A change that older apps must not ignore raises
  `minimum_reader`. The format does not depend on LispKit's own serialization, so LispKit can change
  that freely. A test with stored files of the first version guards this.

### Details

- **Dates.** A date is stored as ISO 8601 text, with the name of its time zone if it has one:
  `2026-07-01T08:30:00+02:00[Europe/Zurich]`.
- **Digests.** The digest of an asset is computed when its data is first read, not when the workbook
  opens.
- **Asset names.** Names are compared without regard to case. A name cannot be used for both a file
  and a folder.
- **Damaged parts.** A damaged part is reported and its file is not overwritten. If `sheet.pb` is
  damaged, the sheet counts as populated, so `populate` cannot overwrite its cells.
- **New interpreter for each run.** When the programs run again, the workbook gets a new LispKit
  context, not just new environments. Removed libraries and their internal state disappear this way,
  too.
- **Assets with programs.** `load` accepts assets with the extension `.scm` or `.lcs`. Their content
  is part of the code that the user is asked to trust.
- **Typed dates.** A date typed in ISO 8601 format, such as `2026-12-25`, gives a LispKit date-time.
  Without a time, it is midnight in the current time zone. `'2026-12-25` stays text.
- **Changed parts.** The model does not record them. Saving compares the workbook with the version
  that was read or written last, and encodes the parts that differ.
- **Unreadable files.** The app shows the reason and never overwrites such a file. If the file of an
  open workbook becomes unreadable, the workbook stays open. It can still be saved, unless a newer
  version of the app wrote the file.
- **Undo.** Changes of cells remember only these cells. All other changes remember the previous
  version of the workbook.

## Reading and writing the bundle

`WorkbookBundle` is the only code that knows the layout. It works on a `FileWrapper` tree and uses
neither the interpreter nor SwiftUI, so it can be tested with folders on disk.

```swift
struct WorkbookBundle {
  enum Part: Hashable, Sendable {
    case manifest
    case program(ProgramID), library(LibraryID)
    case sheet(SheetID), sheetInitializer(SheetID)
    case asset(String)
    case results(SheetID)
  }

  init()                                             // an empty bundle
  init(_ root: FileWrapper) throws                   // reads the manifest only

  // Reading
  var parts: [Part] { get }
  func manifest() throws -> WorkbookManifest
  func sheet(_ id: SheetID) throws -> WorkbookSheet
  func data(of part: Part) throws -> Data
  func workbook() throws -> (workbook: Workbook, problems: [BundleProblem])

  // Writing
  mutating func update(_ parts: Set<Part>, from workbook: Workbook,
                       assets: AssetStore?) throws
  mutating func setData(_ data: Data, of part: Part) throws
  mutating func remove(_ part: Part)
  var root: FileWrapper { get }                      // unchanged files are reused
}
```

### Reading

| When | What is read |
| --- | --- |
| Opening | Manifest, programs, libraries, sheets, results, and the names of the assets |
| Running code | The assets that the code asks for |
| Showing a table from an asset in an untrusted workbook | That asset only; no code runs |
| Quick Look or a list of workbooks | Manifest and one sheet, or its results |

### Saving

Saving compares the workbook with the version that was read or written last. Editing a cell rewrites
the file of its sheet; the files of the other sheets and all assets stay as they are.

1. On the main actor, take a snapshot of the workbook, which is a value and cheap to copy.
2. In the background, start from the bundle that was last read or written, encode the changed parts,
   and reuse every other file as it is.
3. Hand the new tree to the system, which replaces the document in a coordinated way.
4. Remember the snapshot as the last version.

Save As and duplicates get every part. Unchanged parts are not encoded again, though the system may
still copy their files.

**Databases.** SQLite may keep recent changes in a second file, so copying only the main file can
lose data. The app therefore copies a database that a program has changed with SQLite's backup
function, and never stores `-wal`, `-shm` or `-journal` files.

**Autosave during a program.** The snapshot comes from the model, not from the interpreter. It holds
the state before the run, and never half of a program's writes.

### Connecting to the app

```swift
@Observable final class WorkbookDocument: Document {
  static let readableContentTypes: [UTType] = [.lispSheetsWorkbook]
  private(set) var model: WorkbookModel?

  func reader(configuration: sending ReadConfiguration)
    -> sending FileWrapperDocumentReader<WorkbookSnapshot>
  func writer(configuration: sending WriteConfiguration)
    -> sending FileWrapperDocumentWriter<WorkbookSnapshot>    // gets the previous wrapper
  @MainActor func snapshot(contentType: UTType) async throws -> sending WorkbookSnapshot
  @MainActor func apply(snapshot: sending WorkbookSnapshot,
                        previous: sending WorkbookSnapshot?) async throws
}
```

[`FileWrapperDocumentWriter`](https://developer.apple.com/documentation/swiftui/filewrapperdocumentwriter)
receives the wrapper of the last read or write, which is what step 2 of saving needs. SwiftUI only
autosaves after an [undo action was
registered](https://developer.apple.com/documentation/swiftui/writabledocument), so every change of
the model has to register one, including those made by programs.

`apply` takes the previous snapshot, so SwiftUI presumably also calls it when the file changed
elsewhere, for example through iCloud. Apple's documentation does not say so, and this needs a test.
If a program is running, it is stopped first. Two devices that edited the same workbook offline
produce a conflict of the whole document; the first version will let the user pick one and not
merge.

## Connection with LispKitCS

`EngineSheet` is a subclass of `CSSheet` and provides what `CSGridSheet` does: pending formulas,
clearing dependent results, circular references, and moving cells. The LispKitCS building blocks for
this are `CSFormula`, `CSReference.adjusted`, `CSArea.adjusted` and `CSDependency.includes`.

### Limits of LispKitCS

The design works around these; small additions to LispKitCS would remove the workarounds later.

- **Is a formula being computed?** The app must know this to refuse writes, and LispKitCS does not
  say. `WorkbookRun` tracks it from the pending cells that `EngineSheet` hands out and the results it
  gets back.
- **Renaming a sheet.** `CSFormula.references` finds `Old.A1` but not the table reference
  `Old.Sales`. So `NameChange` goes through the tokens of a formula itself.

## Order of implementation

All steps are done, except for the later steps of [working with tables](#working-with-tables).

1. **Model and bundle:** `Workbook` and `WorkbookBundle` with tests for round trips, partial writes,
   unknown content and damaged files.
2. **Engine sheets:** `EngineSheet`, environments per sheet, and `WorkbookModel` on top of them.
3. **Document app:** `WorkbookDocument`, `DocumentGroup`, the file type, undo and autosave.
4. **Values and file format:** LispKit values in cells, input with `@`, and protocol buffers instead
   of JSON.
5. **Tables:** sources, schemas, invariants and refresh.
6. **Writing from programs:** `(lispsheets workbook)`, `populate`, commands and styles.

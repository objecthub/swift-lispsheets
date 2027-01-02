# Library `(lispsheets workbook)`

With this library, programs change the workbook to which they belong. All code of a workbook can use
it without an import. Reading cells, ranges and tables stays with the library `(lispkit cs)`, e.g.
with `A1`, `cell-ref`, `range-values` or `Data.Sales`.

## When programs can write

Only these programs can change cells and assets:

- the procedure `populate` of a sheet, which the initializer of the sheet can define. It is called
  once, with the sheet as its argument, to fill a new sheet. A sheet that already has contents is
  not populated.
- [commands](#commands), which the user starts from the menu Commands or with a [button](#buttons)
- procedures that a [button](#buttons) calls
- [change handlers](#change-handlers), which are called after the user has edited cells

For all other code, i.e. formulas, invariants, programs of tables and the top level of initializers,
this is an error. This also applies to a formula that is computed because a command reads it.

A program sees its own changes at once. The document gets them when the program has ended, as a
single undo step. If the program fails or is stopped, nothing changes.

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

## Arguments

- _sheet_: a sheet, or `#f` for the current sheet. In a command or change handler of a sheet, this is
  that sheet; in a command of the workbook, it is the sheet that the user sees.
- _cell_: a name such as `"B3"`, or a cell identifier of `(lispkit cs)`
- _range_: a name such as `"A1:C9"`, `"B*"` (a column) or `"*3"` (a row), or a range of
  `(lispkit cs)`
- _row_, _column_: a number, counted from 0. A column can also have a name, e.g. `"B"`.

A cell identifier or range contains its sheet, so _sheet_ has to be the same sheet or `#f`.

## Workbook

| Procedure | Description |
| --- | --- |
| `(workbook-sheets)` | A list of all sheets |
| `(workbook-sheet name)` | The sheet with this name, or `#f` |

Programs cannot add, rename or delete sheets.

## Cells

| Procedure | Description |
| --- | --- |
| `(cell-set! sheet cell value)` | Sets a cell to a value. A string stays text, even if it starts with `=`. The void value makes the cell empty. A value that cannot be stored, e.g. a procedure, is an error |
| `(cell-clear! sheet cell)` | Makes a cell empty; its style stays |
| `(cell-formula sheet cell)` | The source of the formula without `=`, or `#f` |
| `(cell-formula-set! sheet cell source [syntax])` | Sets a cell to a formula. _syntax_ is `cs` (default) or `lispkit`. A syntax error leaves the cell unchanged |
| `(cell-input sheet cell)` | The text for editing the cell, or `#f` if it is empty or cannot be edited as text |
| `(cell-input-set! sheet cell input)` | Sets a cell as if the user typed _input_, e.g. `"=A1 + 1"` or `"2026-12-25"` |

A formula that calls `cell-formula` or `cell-input` is not computed again when that cell changes.

## Ranges

| Procedure | Description |
| --- | --- |
| `(range-set! sheet range rows)` | Sets cells to the values in _rows_, a list of rows, which are lists or vectors. The numbers of rows and columns have to match. If _range_ is a single cell, it is the first cell |
| `(range-clear! sheet range)` | Makes the cells empty; their styles stay |
| `(range-fill! sheet range value)` | Sets all cells to _value_. This needs a range with an end |
| `(range-autofill! sheet source range)` | Continues the cells of _source_ in _range_, like Autofill in the app. _range_ is next to _source_ or contains it. Both need an end |
| `(range-sort! sheet range columns)` | Sorts the rows of the range by the values in _columns_, of which the first one is the most important |
| `(range-find sheet range text option ...)` | The cells that contain or show _text_: a list of cell identifiers, row by row |
| `(range-replace! sheet range text replacement option ...)` | Replaces all occurrences of _text_ in the contents of the cells. Returns the number of cells that have changed |

`range-autofill!` fills down, up, right or left. When filling down or up, each column is looked at by
itself, and otherwise each row. Numbers and dates with a constant step, texts that end in a number, and
the names of days and months continue as a series; a single number and everything else is repeated, and
formulas are copied with their relative references. Styles are copied, too:

```scheme
(range-set! #f "A1:A2" '(("Week 1") ("Week 2")))
(range-autofill! #f "A1:A2" "A3:A52")
```

`range-sort!` takes a list of columns, or of pairs of a column and `ascending` or `descending`:

```scheme
(range-sort! #f "A2:D48" '(("C" . descending) ("A" . ascending)))
```

It sorts exactly the given cells, so the range should not contain a header. Hidden rows stay where they
are. Whole rows, such as `"*2:*48"`, take their heights and default styles along. The order of values is
the same as in the app: numbers, dates, text, `#f`, `#t`; then other values, errors, and empty cells,
which are at the end in both directions. Rows with equal values stay in their order. Relative references
of the formulas move with their row. It is an error if a merged cell with several rows would be sorted, or
the names of the columns of a table.

`range-find` and `range-replace!` work like Find in the app. If _range_ is `#f`, they search the whole
sheet. An empty _text_ is never found. The options are symbols or strings:

| Option | Meaning |
| --- | --- |
| `contains` | _text_ can be anywhere in the cell. This is the default |
| `starts-with` | A word in the cell starts with _text_ |
| `full-word` | The cell contains _text_ as a full word |
| `whole-cell` | The cell contains nothing but _text_ |
| `regular-expression` | _text_ is a regular expression |
| `match-case` | Uppercase and lowercase letters are different |
| `formulas` | The source of formulas is searched, too |

Only one of the first five can be used.

```scheme
(range-find #f "A*" "tea")
(range-find #f #f "#ERROR" 'whole-cell)
(range-replace! #f "B2:B99" "^(\\w+), (\\w+)$" "$2 $1" 'regular-expression)
```

The last call changes `Doe, Jane` into `Jane Doe`. `range-find` also finds what a cell shows, e.g.
the result of a formula, `1,250.00` for the number 1250, or `#ERROR`. It computes the formulas of the
range that have no result yet. `range-replace!` only changes contents. The new text is read as if the
user had typed it, so that a cell can become a number, but text never becomes a formula. With the
option `formulas`, formulas that would have a syntax error stay as they are. Other than in the app,
both procedures include hidden columns and rows. Checkboxes are not searched.

All code can call `range-find`. A formula that uses it is computed again when a cell of the range
changes, but not when only a format changes. The range must not contain the formula itself. Like all
procedures that change cells, `range-replace!` needs a program that can write, and it does not call
change handlers.

```scheme
=length(range-find(false, "B*", "open", "full-word"))
```

## Merged cells

A merged cell is a range that looks like its first cell, the one at the top left. The other cells of the
range are empty. Setting one of them to a value or a formula is an error; `range-fill!` leaves them out.

| Procedure | Description |
| --- | --- |
| `(range-merge! sheet range [direction])` | Merges the cells. _direction_ is `all` (default), `horizontal` for one merged cell in each row, or `vertical` for one in each column. The first content, row by row, stays and gets into the first cell; formulas follow it. All other contents are deleted. Merged cells that _range_ touches become part of the new one. This needs a range with an end and at least two cells in the direction |
| `(range-unmerge! sheet range)` | Splits all merged cells that _range_ touches. Their contents stay in the first cells |
| `(merged-ranges sheet)` | A list with the names of all merged ranges, e.g. `("A1:D1" "B3:B4")` |
| `(cell-merged-range sheet cell)` | The name of the merged range to which the cell belongs, or `#f` |

## Rows and columns

A new sheet has 26 columns and 200 rows. If a program sets, formats or merges cells behind the end, the
sheet gets the missing columns and rows. It can have at most 18,278 columns and 1,048,576 rows, and at
least one of each remains.

| Procedure | Description |
| --- | --- |
| `(rows-insert! sheet row [count])`, `(columns-insert! sheet column [count])` | Inserts rows or columns before _row_ or _column_. Formulas follow the moved cells |
| `(rows-delete! sheet row [count])`, `(columns-delete! sheet column [count])` | Deletes rows or columns |
| `(rows-move! sheet row target [count])`, `(columns-move! sheet column target [count])` | Moves rows or columns before _target_, which is counted before the move. Formulas refer to the same cells as before. For example, `(columns-move! #f "C" "H" 2)` moves the columns C and D before column H, and `(rows-move! #f 4 1)` moves row 5 before row 2 |
| `(row-count sheet)`, `(column-count sheet)` | The number of rows or columns of the sheet |
| `(rows-add! sheet count)`, `(columns-add! sheet count)` | Adds rows at the bottom or columns at the right end |
| `(column-width sheet column)` | The width in points, or `#f` for the default width |
| `(column-width-set! sheet column width)` | Sets the width; `#f` is the default width |
| `(row-height sheet row)` | The height in points, or `#f` if the row follows its content. The height that it then has is not known to programs |
| `(row-height-set! sheet row height)` | Fixes the height; with `#f`, the row follows its content again |
| `(columns-hide! sheet column [count])`, `(rows-hide! sheet row [count])` | Hides columns or rows. They keep their sizes and contents. At least one column and one row stay visible |
| `(columns-unhide! sheet column [count])`, `(rows-unhide! sheet row [count])` | Shows them again |
| `(hidden-columns sheet)`, `(hidden-rows sheet)` | A list with the indices of the hidden columns or rows, counted from 0 |
| `(frozen-columns sheet)`, `(frozen-rows sheet)` | How many of the first columns or rows stay fixed while the others scroll |
| `(frozen-columns-set! sheet count)`, `(frozen-rows-set! sheet count)` | Sets this number; 0 fixes none |

## Styles

A style is an association list. A hash table works, too.

| Property | Values |
| --- | --- |
| `font`, `size` | The name of the font; the size in points |
| `bold`, `italic`, `underline`, `strikethrough`, `wrap` | `#t` or `#f` |
| `color`, `background` | A color, see below |
| `align` | `left`, `center` or `right` |
| `valign` | `top`, `middle` or `bottom` |
| `format` | `number`, `percent`, `scientific`, `currency`, `date` or `checkbox`; or a list with one of these and its properties `decimals`, `grouping`, `currency` and `pattern`, e.g. `(number (decimals . 2) (grouping . #t))`, `(currency (currency . "CHF"))` or `(date (pattern . "dd.MM.yyyy"))` |
| `borders` | A list with `top`, `left`, `bottom`, `right` or `all`, and for each `#t` or a list with `color` and `width`, e.g. `((top . #t) (bottom . ((color . "#C00000") (width . 2))))`. A border with the width 0 hides that of a default. Two neighbors share the border between them, so changing it in one cell also changes it in the other |

A color is a string with hexadecimal digits, `"#RRGGBB"` or `"#RRGGBBAA"`, where `#` can be left out, or
a color object of `(lispkit draw)`, e.g. `(color 0.2 0.4 0.9)` or `blue`. `cell-style` always returns
strings.

The value `default` removes a property, so that the cell gets it from its row, its column, the sheet or
the workbook. The value `automatic` hides what these have, so that the cell looks as if nobody had set
the property, e.g. `((color . automatic))`. It also works for `borders` and each of their edges.

| Procedure | Description |
| --- | --- |
| `(cell-style sheet cell)` | The properties that the cell itself has, also those that are `automatic` |
| `(cell-effective-style sheet cell)` | How the cell looks, including the defaults |
| `(cell-style-set! sheet cell style)` | Replaces the style of a cell |
| `(cell-style-update! sheet cell style)` | Changes the properties in _style_ and keeps the others |
| `(range-style-update! sheet range style)` | Does this for all cells. For whole columns or rows, it changes their defaults. The last change wins: where a column crosses a row with another style, the common cell gets the new property, too |

Only programs that can write can also read styles and sizes.

## Tables

| Procedure | Description |
| --- | --- |
| `(table-names sheet)` | The names of the tables of a sheet |
| `(table-schema sheet name)` | An association list with the names and types of the columns, without `valid?` |
| `(table-valid? sheet name)` | Are all rows valid, and does the table satisfy its table invariant? It is `#f` while an invariant that is only checked on request is not checked |
| `(table-invalid-rows sheet name)` | The numbers of the rows that are not valid, counted from 0 |
| `(table-refresh! sheet [name])` | Loads a table, or all tables of the sheet, again when the program has ended |
| `(unique-column-values table column [same?])` | `#t` if no value appears more than once in _column_ of _table_, a data frame. Otherwise, the numbers of all rows with such values |
| `(column-equality table column)` | The procedure that compares two values of a column by the rules of its type |
| `(merge-invariant-results result ...)` | Combines results of table invariants |

A table invariant is a procedure that receives the table and returns `#t`, `#f`, or a list of the rows
that violate it, counted from 0. The last three procedures help to write one. This invariant allows each
name only once, and at most 100 rows:

```
table => merge-invariant-results(unique-column-values(table, "Name"), table-size(table) <= 100)
```

- **`unique-column-values`** takes the name of a column, its number counted from 0, or a list of
  them, as in `unique-column-values(table, ["First", "Last"])`. For a list, rows are only the same if they
  agree in all of these columns. Rows with a missing value in one of them are ignored. The result
  contains all rows with the same value, also the first one. By default, the type of the column
  determines which values are the same:

  | Type | Two values are the same if |
  | --- | --- |
  | Integer, number | Their numeric values are |
  | Text | They have the same characters, in the same case |
  | Date | They are the same point in time |
  | Data | They have the same bytes |
  | Array, object | Their elements or members are. The order of the members does not matter |

  The optional procedure _same?_ compares two values instead. For example, `string-ci=?` ignores the
  case of text, and `(a, b) => abs(a - b) < 0.01` finds prices that are almost the same:

  ```
  table => unique-column-values(table, "Name", string-ci=?)
  ```

  It is called once for each pair of rows, for a list of columns with the values of each column. For
  large tables, this is slow: twice as many rows take four times as long. This does not apply to
  `string-ci=?` and `string=?` for text, `equal?` for integers, text, booleans and data, and the result
  of `column-equality`. In LispKit syntax, it also does not apply to `=` for numbers. These are as fast
  as the default.
- **`column-equality`** returns the procedure that `unique-column-values` uses by default, for own
  comparisons. _column_ is a name or a number. The two values can come from rows, from `table.Name`, or
  from procedures such as `data-frame-ref`. Two missing values are the same, and no other value is the
  same as a missing one. Both `void` and `#f` are missing values, but in a column of booleans, `#f` is
  false. Values that do not have the type of the column are not the same as any value. For example,
  this is the number of changes of the price from one row to the next:

  ```
  same := column-equality(Data.Sales, "Price")
  prices := Data.Sales.Price
  length([i for i from 1 below table-size(Data.Sales) if not(same(prices[i - 1], prices[i]))])
  ```
- **`merge-invariant-results`** returns all rows of the given lists in ascending order, each one once.
  If there are no rows, the result is `#f` if one of the results is `#f`, and otherwise `#t`. An empty
  list means the same as `#t`. So if there are rows, they replace `#f`, since they say more.

If a table invariant is only checked on request, `valid?` and `table-invalid-rows` contain its result
from the check until the next change. Programs cannot start such a check.

Programs cannot create, change or delete the definitions of tables. If a program changes cells on
which a table depends, it cannot read this table any more until it has ended, unless the table is a
region of a sheet without formulas that have to be computed, and has no invariants or only a table
invariant that is checked on request.

## Assets

| Procedure | Description |
| --- | --- |
| `(asset-names)` | The names of all assets |
| `(asset-exists? name)` | Is there an asset with this name? |
| `(read-asset name)` | The data of an asset as a bytevector |
| `(image-asset name)` | The image in an asset |
| `(image-asset name max-width max-height)` | The same image, scaled down if it is larger than one of the limits in points. _max-height_ is optional, and `#f` means no limit |
| `(write-asset! name content)` | Adds an asset or replaces its data. _content_ is a bytevector, or a string, which is stored as UTF-8. Missing folders are created |
| `(delete-asset! name)` | Deletes an asset. The folder that contains it stays |
| `(asset-path name)` | The path of a private file with the data of an asset, for procedures that need a file |
| `(live-asset-path name)` | The path of a file that all programs share and whose changes count at once, e.g. for a database that stays open |

A cell shows the image that its formula returns, e.g. `=image-asset("Logo.png")`. The app enters
such a formula when the user pastes an image. `=image-asset("Logo.png", 200, 100)` shows it at most
200 points wide and 100 points high, and `=image-asset("Logo.png", false, 100)` only limits the
height. The procedures of `(lispkit draw)` can change images and make drawings, which cells show,
too. A limit can be in another cell, but this must not be empty.

`write-asset!` and `delete-asset!` need a program that can write. It sees its own changes at once, and
tables and formulas that use a changed asset are computed again. Change handlers are not called.

```scheme
(write-asset! "Export/Sales.csv" (data-frame->csv (table-ref (current-sheet) "Sales")))
```

`asset-path` copies an asset into a private folder. LispKit does not look for files there, so programs
always need `asset-path`:

```scheme
(load-csv-data-frame (asset-path "Products.csv"))
(save-drawing (asset-path "Reports/Chart.pdf") chart (size 400 300))
(define db (open-database (asset-path "Shop.sqlite")))
```

- **Programs that can write** can change the file. They also get the path of a file that does not
  exist yet if there is no such asset, and can create it. When the program has succeeded, all changed
  and new files become assets. For SQLite databases, this includes all changes that are committed, even
  if the database is still open. If the program deletes a file, the asset stays. The files are
  removed when the program has ended, so each run has to call `asset-path` again. A command that
  uses a database opens it each time, and should close it at the end. For a database that stays open,
  use `live-asset-path`.
- **All other code** gets a file that is only for reading. It is replaced when the asset changes.

### Live files

`live-asset-path` copies an asset only once. All programs get the same file, which stays until the
programs run again or the workbook is closed. So an initializer can open a database that all commands
use:

```scheme
(define db (open-database (live-asset-path "Shop.sqlite")))

(add-command! "Add order"
  (lambda ()
    (process-statement (prepare-statement db "INSERT INTO orders VALUES (1, 'Tea')"))))
```

- Initializers and programs that can write can call it. If there is no such asset, they can create the
  file.
- Changes count at once, even if the program fails later. Undo does not take them back. Changes of an
  open transaction do not count until it is committed.
- All code reads the current content of the file. Tables and formulas that use the asset are computed
  again when the program has ended, or when the program reads them.
- The workbook gets the changes when it is saved. A command that only changes a live file is still an
  undo step, since the system would otherwise not save the workbook. Undoing it has no effect on the
  file.
- Commands should end their transactions. While one is open that locks the whole database, as with
  `BEGIN EXCLUSIVE`, the app cannot read the file. If the workbook is saved then, it gets an earlier
  version of the database, and the app shows a message. The next save after the `COMMIT` is complete.
- While an asset has a live file, `write-asset!` and `delete-asset!` fail for it, and `asset-path`
  returns the live file to programs that can write. A program that has already changed an asset, or
  has called `asset-path` for it, cannot get a live file for it.
- If the user locks, renames, moves, replaces or deletes the asset in the app, the workbook keeps the
  changes made so far, and ignores later ones. The programs have to run again.

### Locked assets

Files that the user adds to a workbook are locked until the user unlocks them in the app. Files that
programs create with `write-asset!` are not locked. Programs cannot change or delete a locked asset:
`write-asset!` and `delete-asset!` fail, and `asset-path` and `live-asset-path` return a file that is
only for reading, which never gets back into the assets. So before a program can change a database that
was added to the workbook, the user has to unlock it.

Programs and formulas do not see the changes of a table that the user has not saved yet.

## Commands

A command has a name, and a procedure without parameters, which can change the workbook. The commands
of the workbook are always in the menu Commands, and those of a sheet while this sheet is selected.

| Procedure | Description |
| --- | --- |
| `(add-command! name procedure [sheet])` | Adds a command. It replaces one with the same name at the same level |
| `(commands [sheet])` | An association list of names and procedures, in the order of the menu |
| `(remove-command! name [sheet])` | Removes a command. Returns `#f` if there is none with this name |

With _sheet_, these procedures apply to the commands of this sheet. Without it, they apply to the level
of the running program: to the workbook for its initializer and its commands, and otherwise to the
sheet to which the program belongs.

Only initializers and programs that can change cells can add or remove commands. All code can call
`commands`. Commands are not saved: when the programs run again, the workbook starts without any. If a
program fails, the commands are as before; undo does not change them.

## Buttons

A cell shows the button that its formula returns. A click on it runs a command or calls a procedure,
which can change the workbook.

| Procedure | Description |
| --- | --- |
| `(button title [action [color]])` | Returns a button. _action_ is the name of a command, or a procedure without parameters. Without it, _title_ is also the name of the command. _color_ is a color as in [styles](#styles); without it, or with `#f`, the button is gray |
| `(button-cell)` | The identifier of the cell with the button that has started the running program, or `#f` |

```
=button("Approve", "Approve order")
=button("Next month", => move-month(1))
=button("Delete", "Delete order", "#F4B6B6")
=button("Ship", "Ship order", color(0.7, 0.9, 0.7))
=if D3 == "open" then button("Approve", "Approve order") else "Done"
```

The procedure `color` needs `(import (lispkit draw))` in an initializer. This can also define colors for
many buttons, e.g. `(define accent (color 0.2 0.4 0.9))`.

With `button-cell`, one command can serve the buttons of many rows:

```scheme
;; Enters the date in column E of the row with the button
(add-command! "Approve order"
  (lambda ()
    (let ((cell (button-cell)))
      (if cell
          (cell-set! #f (cell-id (cell-id-sheet cell) 4 (cell-id-row cell)) (date-time))))))
```

- The name of the command is looked up when the user clicks: first among the commands of the sheet
  with the button, then among those of the workbook. If there is none, the button is dimmed.
- The current sheet is the one with the button.
- `button-cell` returns the cell in which the button was when the user clicked, also after the
  program has inserted or deleted rows or columns.
- The style of the cell applies to the title. The color of the text is also that of the border of the
  button. The background is that of the cell and not of the button.
- On the Mac, a click with the Option key selects the cell instead. On iPhone and iPad, hold a
  finger on the button.

## Change handlers

A change handler is a procedure that is called after the user has edited cells, and that can change the
workbook:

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
| `(add-change-handler! sheet range procedure)` | Adds a handler for the cells in _range_ and returns its identity, an integer. _procedure_ gets the sheet and a list of cell identifiers. Several handlers can cover the same cell |
| `(change-handlers sheet [cell])` | An association list of the handlers that an edit of _cell_ calls, or of all handlers of the sheet, in the order in which they are called. It maps identities to pairs of a range and a procedure |
| `(remove-change-handler! sheet id)` | Removes a handler. Returns `#f` if the sheet has none with this identity |

- Only direct edits call handlers: the user types into a cell, clears cells, pastes or fills
  cells, or moves them. If several cells change at once, a handler is called once, with those in its range whose
  content is different now. Changes by programs, new results of formulas, changed styles, inserted or deleted rows and
  columns, undo and redo do not call handlers.
- An edit and everything that its handlers write are one undo step. If a handler fails or is stopped,
  the edit stays, but the changes of all of its handlers are discarded.
- If the user edits several cells before the handlers can run, e.g. while the initializers run, what
  the handlers write are separate undo steps.
- What the user enters while a handler is running is put into the sheet when it has ended, and then
  calls handlers, too. Stop ends the handlers of one edit.
- The range does not follow when rows or columns are inserted or deleted.

The rules for adding and removing commands also apply to handlers.

## Views

A program can add views to a sheet, with a procedure that is true for the rows that the view shows.
They are in the menu for views, in a section of their own.

```scheme
(add-view! "Overdue" '("C" "F")
  (lambda (due paid)
    (and (not (eq? paid #t)) (date-time<? due (now)))))
```

| Procedure | Description |
| --- | --- |
| `(add-view! name columns procedure [sheet])` | Adds a view. _columns_ is a list of columns, whose values the _procedure_ gets for each row, by position. It replaces a view of a program with the same name. It is an error if the user has made one with this name |
| `(views [sheet])` | The names of all views of the sheet, in the order of the menu |
| `(view-rows name [sheet])` | A list of the rows that a view shows, counted from 0. It is an error if there is no such view, or if its row invariant cannot be applied |
| `(remove-view! name [sheet])` | Removes a view of a program. Returns `#f` if there is none with this name |

- Without _sheet_, or with `#f`, these procedures are about the current sheet. The initializer of the
  workbook has none.
- The rules for adding and removing commands also apply to views: they are not saved, and if a program
  fails, they are as before.
- The procedure must not change anything, as in the row invariant of other views. Rows for which it
  fails are not shown.
- `views` and `view-rows` are about the views of the user, too. The rows are those that meet the column
  filters and the row invariant. The header does not belong to them, and rows that the user has
  hidden do. It does not matter which view is active.
- Other procedures are always about all rows. A command that should only change what a view shows goes
  through its rows:

```scheme
(add-command! "Send reminders"
  (lambda ()
    (for-each (lambda (row) (cell-set! #f (cell-id (current-sheet) 6 row) #t))
              (view-rows "Overdue"))))
```

- The columns do not follow when columns are inserted or deleted.

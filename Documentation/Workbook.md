# Library `(lispsheets workbook)`

With this library, programs change the workbook to which they belong. All code of a workbook can use
it without an import. Reading cells, ranges and tables stays with the library `(lispkit cs)`, e.g.
with `A1`, `cell-ref`, `range-values` or `Data.Sales`.

## When programs can write

Only two kinds of programs can use the procedures whose names end with `!`:

- the procedure `populate` of a sheet, which the initializer of the sheet can define. It is called
  once, with the sheet as its argument, to fill a new sheet.
- commands, which initializers define with `define-command`, and which the user starts from the menu
  Commands

For all other code, i.e. formulas, invariants, programs of tables and the top level of initializers,
writing is an error. This also applies to a formula that is computed because a command reads it.

A program sees its own changes at once. The document gets them when the program has ended, as a
single undo step. If the program fails or is stopped, nothing changes.

```scheme
(define (populate sheet)
  (range-set! sheet "A1:B1" '(("Region" "Total")))
  (range-style-update! sheet "A1:B1" '((bold . #t) (background . "#DDEBF7")))
  (cell-formula-set! sheet "B2" "sum(self.Sales.amount)"))

(define-command "Mark large totals"
  (lambda ()
    (if (> (cell-ref #f 1 1) 1000)
        (cell-style-update! #f "B2" '((color . "#C00000"))))))
```

## Arguments

- _sheet_: a sheet, or `#f` for the current sheet. In a command that the initializer of a sheet has
  defined, this is that sheet; in other commands, it is the sheet that the user sees.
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

## Rows and columns

| Procedure | Description |
| --- | --- |
| `(rows-insert! sheet row [count])`, `(columns-insert! sheet column [count])` | Inserts rows or columns before _row_ or _column_. Formulas follow the moved cells |
| `(rows-delete! sheet row [count])`, `(columns-delete! sheet column [count])` | Deletes rows or columns |
| `(column-width sheet column)`, `(row-height sheet row)` | The size in points, or `#f` for the default size |
| `(column-width-set! sheet column width)`, `(row-height-set! sheet row height)` | Sets the size; `#f` is the default size |

## Styles

A style is an association list. A hash table works, too.

| Property | Values |
| --- | --- |
| `font`, `size` | The name of the font; the size in points |
| `bold`, `italic`, `underline`, `strikethrough`, `wrap` | `#t` or `#f` |
| `color`, `background` | `"#RRGGBB"` or `"#RRGGBBAA"` |
| `align` | `left`, `center` or `right` |
| `valign` | `top`, `middle` or `bottom` |
| `format` | `number`, `percent`, `scientific`, `currency` or `date`; or a list with one of these and its properties `decimals`, `grouping`, `currency` and `pattern`, e.g. `(number (decimals . 2) (grouping . #t))`, `(currency (currency . "CHF"))` or `(date (pattern . "dd.MM.yyyy"))` |
| `borders` | A list with `top`, `left`, `bottom`, `right` or `all`, and for each `#t` or a list with `color` and `width`, e.g. `((top . #t) (bottom . ((color . "#C00000") (width . 2))))` |

The value `default` removes a property, so that the cell gets it from its row, its column, the sheet or
the workbook.

| Procedure | Description |
| --- | --- |
| `(cell-style sheet cell)` | The properties that the cell itself has |
| `(cell-effective-style sheet cell)` | How the cell looks, including the defaults |
| `(cell-style-set! sheet cell style)` | Replaces the style of a cell |
| `(cell-style-update! sheet cell style)` | Changes the properties in _style_ and keeps the others |
| `(range-style-update! sheet range style)` | Does this for all cells. For whole columns or rows, it changes their defaults, and the cells that have a style |

Only programs that can write can also read styles and sizes.

## Tables

| Procedure | Description |
| --- | --- |
| `(table-names sheet)` | The names of the tables of a sheet |
| `(table-schema sheet name)` | An association list with the names and types of the columns, without `valid?` |
| `(table-valid? sheet name)` | Are all rows valid? |
| `(table-invalid-rows sheet name)` | The numbers of the rows that are not valid, counted from 0 |
| `(table-refresh! sheet [name])` | Loads a table, or all tables of the sheet, again when the program has ended |

Programs cannot create, change or delete the definitions of tables. If a program changes cells on
which a table depends, it cannot read this table any more until it has ended, unless the table is a
region of a sheet without an invariant and without formulas that have to be computed.

## Assets

| Procedure | Description |
| --- | --- |
| `(asset-names)` | The names of all assets |
| `(asset-exists? name)` | Is there an asset with this name? |
| `(asset-read name)` | The data of an asset as a bytevector |

## Commands

`(define-command name procedure)` adds a command to the menu Commands. _procedure_ has no parameters.
Only initializers, and the programs that they load, can define commands. The commands of a sheet are
only in the menu while this sheet is selected.

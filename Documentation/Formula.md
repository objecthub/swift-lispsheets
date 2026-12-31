# Spreadsheet functions

Formulas can call the functions below without defining them in a script, both in CS syntax,
`=sum(B2:B9)`, and in Scheme syntax, `@=(sum B2:B9)`. They belong to the Scheme library
`(lispsheets formula)`, which is defined in
[Formula.sld](../LispSheets/Libraries/Formula.sld) and imported into the environment of every
workbook.

## Blanks, text and errors

Most functions accept *collections*: ranges (`B2:B9`, `B*`), lists, vectors and columns of
tables (`self.Orders.quantity`).

| | In a collection | As an argument of its own |
|---|---|---|
| **Blank cell** | skipped | skipped |
| **Text** in a numeric function | skipped | an error |
| **Boolean** or **date** in a numeric function | skipped | an error |
| **Error** | the result is this error | the result is this error |

- A reference to a single cell is an argument of its own: if `B5` holds text, `sum(B5, 1)` is
  an error, and `sum(B5:B5, 1)` is 1.
- A column of a table has a single type. Values of another type are missing in the table, so
  functions skip them like blank cells. The column `valid?` is false for their rows.
- `if-error` and `try` catch errors: `if-error(sum(B2:B9), 0)`.
- Without any numbers, `sum` is 0 and `product` is 1. `min`, `max`, `average`, `median`,
  `average-if`, `large` and `small` raise an error, and so do `stdev` and `variance` for
  fewer than two numbers.
- Results that are not integers are decimal numbers, never fractions: `average([1, 2])` is
  1.5.
- Positions are counted from 0, like all positions in CS and LispKit.

## Conditions

`sum-if`, `count-if` and `average-if` take a condition, which is one of:

- a value, e.g. `10` or `"pen"`, which matches equal values. The case of text does not matter.
- text with a comparison: `">10"`, `">=10"`, `"<10"`, `"<=10"`, `"=pen"` or `"<>pen"`.
  Comparisons with a number match only numbers, and comparisons with text only text; `"<>"`
  matches everything that is not equal.
- a function, e.g. `x => x > B1`. It is called with every value that is not blank, including
  text.

Blank cells never match a condition. Wildcards such as `"pen*"` are not supported.

## Math

| Function | Result |
|---|---|
| `sum(x, …)` | The sum of the numbers in the arguments |
| `product(x, …)` | The product of the numbers |
| `min(x, …)`, `max(x, …)` | The smallest and the largest number |
| `round-to(x)`, `round-to(x, digits)` | `x` rounded to `digits` decimal places (by default 0); halves are rounded away from zero. Negative `digits` round to tens, hundreds, … |
| `round-up(x)`, `round-up(x, digits)` | Rounded away from zero |
| `round-down(x)`, `round-down(x, digits)` | Rounded toward zero |
| `sum-if(range, condition)` | The sum of the numbers in `range` that meet the condition |
| `sum-if(range, condition, values)` | The sum of those `values` whose counterparts in `range` meet the condition |

LispKit's own `round` takes no `digits` and rounds halves to the even neighbor: `round(2.5)`
is 2.0, `round-to(2.5)` is 3.0.

## Statistics

| Function | Result |
|---|---|
| `count(x, …)` | How many of the values are numbers |
| `count-all(x, …)` | How many of the values are not blank |
| `count-blank(x, …)` | How many cells are blank |
| `count-if(range, condition)` | How many values meet the condition |
| `average(x, …)` | The mean of the numbers |
| `average-if(range, condition)`, `average-if(range, condition, values)` | Like `sum-if`, for the mean |
| `median(x, …)` | The middle number, or the mean of the two middle numbers |
| `stdev(x, …)`, `variance(x, …)` | The standard deviation and variance of a sample |
| `large(range, k)`, `small(range, k)` | The `k`-th largest or smallest number; `k` is 1 for the largest or smallest |
| `rank(x, range)`, `rank(x, range, ascending)` | The rank of the number `x` in `range`: 1 for the largest number, or for the smallest if `ascending` is `true` |

## Logic

| Function | Result |
|---|---|
| `all-true(x, …)` | `true` unless one of the booleans is `false` |
| `any-true(x, …)` | `true` if one of the booleans is `true` |
| `if-error(value, fallback)` | `value`, or `fallback` if computing `value` fails |
| `if-blank(value, fallback)` | `value`, or `fallback` if `value` is blank |

`if-error` and `if-blank` compute `fallback` only when it is needed. They are syntax, so they
cannot be passed to other functions. In CS, `if … then … else`, `&&` and `||` cover the rest.

## Text

Numbers and other values are converted to text as `&` does it; a blank cell is empty text.

| Function | Result |
|---|---|
| `left(text)`, `left(text, n)` | The first `n` characters (by default 1) |
| `right(text)`, `right(text, n)` | The last `n` characters (by default 1) |
| `mid(text, start, n)` | `n` characters from position `start`, counted from 0 |
| `trim(text)` | `text` without spaces at its ends and with single spaces between words |
| `upper(text)`, `lower(text)` | `text` in uppercase or lowercase |
| `join-text(separator, x, …)` | All values that are not blank, with `separator` between them |
| `substitute(text, old, new)` | `text` with every `old` replaced by `new` |
| `to-number(text)` | The number written as `text`; an error if it is not a decimal number |

LispKit counts UTF-16 code units, so an emoji counts as two or more characters.

## Dates

| Function | Result |
|---|---|
| `today()`, `now()` | The start of the current day; the current date and time |
| `date(year, month, day)` | A date in the current time zone, at 00:00 |
| `year(date)`, `month(date)`, `day(date)` | The parts of a date |
| `weekday(date)` | The day of the week, from 1 for Monday to 7 for Sunday |
| `days-between(from, to)` | The number of calendar days from `from` to `to`, whatever the time of day |
| `add-months(date, n)` | The date `n` months later; January 31 plus one month is the last day of February |

`date-time-add(date, n)` of LispKit adds `n` days. Formulas with `today` and `now` are not
recomputed on their own when time passes.

## Lookup

| Function | Result |
|---|---|
| `lookup(key, keys, values)`, `lookup(key, keys, values, default)` | The element of `values` at the position of `key` in `keys` |
| `match-index(key, range)`, `match-index(key, range, default)` | The position of `key` in `range`, counted from 0 |
| `cell-at(range, row)`, `cell-at(range, row, column)` | The value of a cell of `range`; `row` and `column` are counted from the top left cell of the range, starting at 0. No other cell is read |

- Lookups search for an equal value, ignoring the case of text, and return the first match.
  Without `default`, it is an error if there is none.
- In a whole column, `match-index` counts from the first row that the sheet uses, and
  `cell-at` from row 1.
- `lookup`, `sum-if` and `average-if` accept whole columns (`A*`) only together with whole
  columns of the same sheet.

## Views

| Function | Result |
|---|---|
| `filtered(range, view)` | The values of the cells of `range` in the rows that a view of its sheet shows, row by row |

```
sum(filtered(E2:E36, "Large orders"))
sum-if(filtered(B*, "Large orders"), "South", filtered(E*, "Large orders"))
```

- It does not matter which view is active. The rows are those that meet the column filters and the row
  invariant of the view. The header does not belong to them, and rows that the user has hidden do.
- The result is a list, in which blank cells are void. Other cells of `range` are not read, so their
  errors do not matter.
- It is an error if the sheet has no such view, or if its row invariant cannot be applied. If the view
  needs the result of the formula, this is a circular reference.
- When a view gets a new name, formulas follow if they contain the old name in quotes.

`view-rows` and `views` return the rows and the names of views: see
[Workbook.md](Workbook.md#views).

## Scripts

A script can define a function with the name of one of these functions; formulas then call
the function of the script.

The library replaces `min` and `max` of `(lispkit base)`, which accept only numbers. The
libraries that workbooks use by default need no import in a script. If a script imports
`lispkit.base` anyway, it has to import `lispsheets.formula` after it, or `min` and `max`
no longer accept ranges.

;;; LispSheets Formula Library
;;;
;;; Library `(lispsheets formula)` contains the spreadsheet functions that every formula
;;; can call, in CS and in Scheme syntax: math, statistics, logic, text, dates and lookup.
;;; `FormulaLibrary.swift` registers it. Documentation/Formula.md describes the functions
;;; and how they treat blank cells, text and errors.
;;;
;;; A *collection* is a range, a list, a vector or a column of a table. Reading a range reads
;;; its cells, so an error in a cell is raised in the function that reads the range.

(define-library (lispsheets formula)

  (export ;; Math
          sum product min max round-to round-up round-down sum-if
          ;; Statistics
          count count-all count-blank count-if average average-if median stdev variance
          large small rank
          ;; Logic
          all-true any-true if-error if-blank
          ;; Text
          left right mid trim upper lower join-text substitute to-number
          ;; Dates
          today now date year month day weekday days-between add-months
          ;; Lookup
          lookup match-index cell-at
          ;; Views
          filtered)

  (import (except (lispkit base) min max)
          (prefix (only (lispkit base) min max) base-)
          (lispkit gvector)
          (lispkit date-time)
          (lispkit cs)
          (only (lispsheets workbook native) cells-in-rows)
          (only (lispsheets workbook view) view-rows))

  (begin

    ;; Collections

    (define (collection? x)
      (or (cell-range? x) (list? x) (vector? x) (gvector? x)))

    ;; Returns the elements of collection `coll` as a list, including void for blanks. The
    ;; iterator of a range returns pairs of cell identifiers and values, and then an end
    ;; marker.
    (define (elements coll)
      (cond ((cell-range? coll)
              (let ((next (make-iterator coll)))
                (let loop ((acc '()))
                  (let ((cell (next)))
                    (if (and (pair? cell) (cell-id? (car cell)))
                        (loop (cons (cdr cell) acc))
                        (reverse acc))))))
            ((list? coll) coll)
            ((vector? coll) (vector->list coll))
            ((gvector? coll) (gvector->list coll))
            (else (error "$0 is not a range, list or vector" coll))))

    ;; Calls `f` for the values in `args`, the arguments of function `name`. Of the elements
    ;; of a collection, only those that satisfy `pred` are used. An argument that is not a
    ;; collection is skipped if it is blank, and otherwise it has to satisfy `pred`.
    (define (for-each-value name pred kind f args)
      (for-each
        (lambda (arg)
          (cond ((collection? arg)
                  (for-each (lambda (x) (if (pred x) (f x))) (elements arg)))
                ((pred arg)
                  (f arg))
                ((not (void? arg))
                  (error "$0: $1 is not a $2" name arg kind))))
        args))

    ;; Returns the numbers in `args`
    (define (numbers name args)
      (let ((res '()))
        (for-each-value name real? 'number (lambda (x) (set! res (cons x res))) args)
        (reverse res)))

    ;; Like `numbers`, but it is an error if there are fewer than `n` of them
    (define (numbers-at-least n name args)
      (let ((xs (numbers name args)))
        (if (< (length xs) n)
            (if (= n 1)
                (error "$0: there are no numbers" name)
                (error "$0: at least $1 numbers are needed" name n))
            xs)))

    ;; Spreadsheets show decimal numbers, not fractions
    (define (decimal x)
      (if (and (exact? x) (not (integer? x))) (inexact x) x))

    (define (check-integer name x)
      (if (exact-integer? x) x (error "$0: $1 is not an integer" name x)))

    ;; Math

    (define (add xs)
      (let loop ((xs xs) (acc 0))
        (if (pair? xs) (loop (cdr xs) (+ acc (car xs))) acc)))

    (define (sum . args)
      (decimal (add (numbers 'sum args))))

    (define (product . args)
      (let loop ((xs (numbers 'product args)) (acc 1))
        (if (pair? xs) (loop (cdr xs) (* acc (car xs))) (decimal acc))))

    (define (min . args)
      (let ((xs (numbers-at-least 1 'min args)))
        (fold-left base-min (car xs) (cdr xs))))

    (define (max . args)
      (let ((xs (numbers-at-least 1 'max args)))
        (fold-left base-max (car xs) (cdr xs))))

    ;; Rounding. `mode` rounds a non-negative number to an integer.

    ;; A floating-point number that was scaled by a power of 10 may be off by a rounding
    ;; error: 1.1 * 100 is 110.00000000000001. This returns the integer or the half
    ;; that `x` stands for, if there is one.
    (define (snap x)
      (let ((twice (round (* 2.0 x))))
        (if (<= (abs (- (* 2.0 x) twice)) (* 1e-15 twice)) (/ twice 2.0) x)))

    (define (round-half-up x)
      (let ((n (floor x)))
        (if (>= (- x n) 1/2) (+ n 1) n)))

    (define (round-with mode name x digits)
      (check-integer name digits)
      (cond ((not (real? x))
              (error "$0: $1 is not a number" name x))
            ((exact? x)
              (let* ((scale (expt 10 (abs digits)))
                     (y (mode (if (negative? digits) (/ (abs x) scale) (* (abs x) scale))))
                     (res (if (negative? digits) (* y scale) (/ y scale))))
                (decimal (if (negative? x) (- res) res))))
            ((or (not (finite? x)) (> (abs digits) 300))
              (if (and (finite? x) (negative? digits)) 0.0 x))
            (else
              (let* ((scale (inexact (expt 10 (abs digits))))
                     (y (if (negative? digits) (/ (abs x) scale) (* (abs x) scale))))
                (if (and (>= digits 0) (>= y 9007199254740992.0))
                    x   ; `x` has no more than `digits` decimal places
                    (let* ((n (mode (snap y)))
                           (res (if (negative? digits) (* n scale) (/ n scale))))
                      (if (negative? x) (- 0.0 res) res)))))))

    (define round-to
      (case-lambda
        ((x) (round-with round-half-up 'round-to x 0))
        ((x digits) (round-with round-half-up 'round-to x digits))))

    (define round-up
      (case-lambda
        ((x) (round-with ceiling 'round-up x 0))
        ((x digits) (round-with ceiling 'round-up x digits))))

    (define round-down
      (case-lambda
        ((x) (round-with floor 'round-down x 0))
        ((x digits) (round-with floor 'round-down x digits))))

    ;; Conditions

    ;; Equality of cells: like `==`, but the case of text does not matter
    (define (same? a b)
      (if (and (string? a) (string? b)) (string-ci=? a b) (cs-equal? a b)))

    ;; Returns the operator at the start of condition `str` and the text after it
    (define (split-condition str)
      (let loop ((ops '("<=" ">=" "<>" "<" ">" "=")))
        (cond ((null? ops)
                (cons "=" str))
              ((string-prefix? str (car ops))
                (cons (car ops) (substring str (string-length (car ops)) (string-length str))))
              (else
                (loop (cdr ops))))))

    ;; Returns the predicate for a condition: a procedure is a predicate itself, text such
    ;; as ">10" is a comparison, and any other value matches equal values
    (define (condition->predicate condition)
      (cond ((procedure? condition)
              condition)
            ((string? condition)
              (let* ((parts (split-condition condition))
                     (op (car parts))
                     (text (string-trim (cdr parts)))
                     (operand (or (parse-number text) text))
                     (comparable? (if (string? operand) string? real?))
                     (order (lambda (test)
                              (lambda (x)
                                (and (comparable? x)
                                     (if (string? x)
                                         (test (string-downcase x) (string-downcase operand))
                                         (test x operand)))))))
                (cond ((string=? op "=") (lambda (x) (same? x operand)))
                      ((string=? op "<>") (lambda (x) (not (same? x operand))))
                      ((string=? op "<") (order cs-less?))
                      ((string=? op "<=") (order cs-less-equal?))
                      ((string=? op ">") (order cs-greater?))
                      (else (order cs-greater-equal?)))))
            (else
              (lambda (x) (same? x condition)))))

    ;; Whole columns and rows extend over the used area of their sheet
    (define (unbounded? x)
      (and (cell-range? x) (not (and (cell-range-column1 x) (cell-range-row1 x)))))

    ;; The elements of two unbounded ranges correspond only if both ranges have the same
    ;; kind and belong to the same sheet
    (define (check-aligned name a b)
      (if (and (or (unbounded? a) (unbounded? b))
               (not (and (unbounded? a)
                         (unbounded? b)
                         (eq? (cell-range-sheet a) (cell-range-sheet b))
                         (eq? (not (cell-range-row1 a)) (not (cell-range-row1 b))))))
          (error "$0: the cells of $1 and $2 do not correspond" name a b)))

    ;; Returns the elements of `values` whose corresponding element of `coll` is not blank
    ;; and meets `condition`
    (define (select name coll condition values)
      (check-aligned name coll values)
      (let ((pred (condition->predicate condition))
            (keys (elements coll))
            (vals (elements values)))
        (if (not (= (length keys) (length vals)))
            (error "$0: $1 and $2 have different sizes" name coll values))
        (let loop ((keys keys) (vals vals) (acc '()))
          (cond ((null? keys)
                  (reverse acc))
                ((and (not (void? (car keys))) (pred (car keys)))
                  (loop (cdr keys) (cdr vals) (cons (car vals) acc)))
                (else
                  (loop (cdr keys) (cdr vals) acc))))))

    (define sum-if
      (case-lambda
        ((coll condition) (sum-if coll condition coll))
        ((coll condition values) (sum (select 'sum-if coll condition values)))))

    (define average-if
      (case-lambda
        ((coll condition)
          (average-if coll condition coll))
        ((coll condition values)
          (mean (numbers-at-least 1 'average-if
                                  (list (select 'average-if coll condition values)))))))

    (define (count-if coll condition)
      (length (select 'count-if coll condition coll)))

    ;; Statistics

    ;; Returns the number of values in `args` that satisfy `pred`
    (define (count-values pred args)
      (let loop ((args args) (n 0))
        (cond ((null? args)
                n)
              ((collection? (car args))
                (loop (cdr args) (+ n (length (filter pred (elements (car args)))))))
              (else
                (loop (cdr args) (if (pred (car args)) (+ n 1) n))))))

    (define (count . args)
      (count-values real? args))

    (define (count-all . args)
      (count-values (lambda (x) (not (void? x))) args))

    (define (count-blank . args)
      (count-values void? args))

    (define (mean xs)
      (decimal (/ (add xs) (length xs))))

    (define (average . args)
      (mean (numbers-at-least 1 'average args)))

    (define (median . args)
      (let* ((xs (sort < (numbers-at-least 1 'median args)))
             (n (length xs))
             (upper (list-tail xs (quotient (- n 1) 2))))
        (if (odd? n) (decimal (car upper)) (mean (list (car upper) (cadr upper))))))

    ;; The sample variance of at least two numbers
    (define (sample-variance name args)
      (let* ((xs (map inexact (numbers-at-least 2 name args)))
             (m (mean xs)))
        (/ (add (map (lambda (x) (square (- x m))) xs))
           (- (length xs) 1))))

    (define (variance . args)
      (sample-variance 'variance args))

    (define (stdev . args)
      (sqrt (sample-variance 'stdev args)))

    (define (nth-in-order name before? coll k)
      (let ((xs (sort before? (numbers name (list coll)))))
        (check-integer name k)
        (if (<= 1 k (length xs))
            (list-ref xs (- k 1))
            (error "$0: there is no number $1 among $2 numbers" name k (length xs)))))

    (define (large coll k)
      (nth-in-order 'large > coll k))

    (define (small coll k)
      (nth-in-order 'small < coll k))

    (define rank
      (case-lambda
        ((x coll)
          (rank x coll #f))
        ((x coll ascending)
          (let ((xs (numbers 'rank (list coll)))
                (before? (if ascending < >)))
            (if (not (and (real? x) (memv-number x xs)))
                (error "rank: $0 is not one of the numbers" x))
            (+ 1 (length (filter (lambda (y) (before? y x)) xs)))))))

    (define (memv-number x xs)
      (and (pair? xs)
           (or (= x (car xs)) (memv-number x (cdr xs)))))

    ;; Logic

    (define (booleans name args)
      (let ((res '()))
        (for-each-value name boolean? 'boolean (lambda (x) (set! res (cons x res))) args)
        res))

    (define (all-true . args)
      (not (memq #f (booleans 'all-true args))))

    (define (any-true . args)
      (and (memq #t (booleans 'any-true args)) #t))

    ;; `if-error` and `if-blank` are syntax: `if-error` has to catch the errors of its first
    ;; argument, and the second argument is only evaluated if it is needed
    (define-syntax if-error
      (syntax-rules ()
        ((_ value fallback)
          (guard (e (#t fallback)) value))))

    (define-syntax if-blank
      (syntax-rules ()
        ((_ value fallback)
          (let ((x value))
            (if (void? x) fallback x)))))

    ;; Text. Other values are converted as `&` converts them; blanks are empty text.

    (define (check-count name n)
      (if (and (exact-integer? n) (>= n 0))
          n
          (error "$0: $1 is not a valid number of characters" name n)))

    ;; Returns up to `n` characters of `str` from position `start`
    (define (slice str start n)
      (let ((len (string-length str)))
        (if (>= start len)
            ""
            (substring str start (base-min len (+ start n))))))

    (define left
      (case-lambda
        ((x) (left x 1))
        ((x n) (slice (cs-string x) 0 (check-count 'left n)))))

    (define right
      (case-lambda
        ((x) (right x 1))
        ((x n)
          (let ((str (cs-string x)))
            (check-count 'right n)
            (slice str (base-max 0 (- (string-length str) n)) n)))))

    (define (mid x start n)
      (if (not (and (exact-integer? start) (>= start 0)))
          (error "mid: $0 is not a valid position; positions start at 0" start))
      (slice (cs-string x) start (check-count 'mid n)))

    ;; Removes whitespace at both ends and reduces whitespace between words to one space
    (define (trim x)
      (let loop ((chars (string->list (cs-string x))) (acc '()) (space #f))
        (cond ((null? chars)
                (list->string (reverse acc)))
              ((char-whitespace? (car chars))
                (loop (cdr chars) acc (pair? acc)))
              (else
                (loop (cdr chars)
                      (cons (car chars) (if space (cons #\space acc) acc))
                      #f)))))

    (define (upper x)
      (string-upcase (cs-string x)))

    (define (lower x)
      (string-downcase (cs-string x)))

    (define (join-text separator . args)
      (let ((res '()))
        (for-each-value 'join-text (lambda (x) (not (void? x))) 'text
                        (lambda (x) (set! res (cons (cs-string x) res))) args)
        (string-concatenate (reverse res) (cs-string separator))))

    (define (substitute x old new)
      (let ((str (string-copy (cs-string x)))
            (old (cs-string old)))
        (if (not (string-empty? old))
            (string-replace! str old (cs-string new)))
        str))

    ;; Returns the number written as `str`, or #f. Only plain decimal numbers are accepted,
    ;; not the fractions, radix prefixes and complex numbers of Scheme.
    (define (parse-number str)
      (let ((str (string-trim str)))
        (and (not (string-empty? str))
             (every? (lambda (ch) (memv ch '(#\0 #\1 #\2 #\3 #\4 #\5 #\6 #\7 #\8 #\9
                                             #\. #\- #\+ #\e #\E)))
                     (string->list str))
             (let ((x (string->number str)))
               (and (real? x) x)))))

    (define (to-number x)
      (cond ((real? x) x)
            ((and (string? x) (parse-number x)))
            (else (error "to-number: $0 is not a number" x))))

    ;; Dates

    (define (now)
      (date-time))

    (define (today)
      (let ((d (date-time)))
        (date (year d) (month d) (day d))))

    (define (date year month day)
      (date-time year month day))

    (define (year d) (date-time-year d))
    (define (month d) (date-time-month d))
    (define (day d) (date-time-day d))
    (define (weekday d) (date-time-weekday d))

    ;; The number of days from March 1 of year 0 to a date of the Gregorian calendar
    (define (day-number y m d)
      (let ((y (if (> m 2) y (- y 1)))
            (m (modulo (- m 3) 12)))
        (+ (* 365 y) (floor-quotient y 4) (- (floor-quotient y 100)) (floor-quotient y 400)
           (quotient (+ (* 153 m) 2) 5)
           d)))

    (define (date->day-number d)
      (day-number (year d) (month d) (day d)))

    ;; Compares calendar days, so neither the time of day nor daylight saving time matters
    (define (days-between from to)
      (- (date->day-number to) (date->day-number from)))

    (define (add-months d n)
      (check-integer 'add-months n)
      (let* ((months (+ (* 12 (year d)) (- (month d) 1) n))
             (y (floor-quotient months 12))
             (m (+ (floor-remainder months 12) 1))
             (next (+ months 1))
             (last (- (day-number (floor-quotient next 12) (+ (floor-remainder next 12) 1) 1)
                      (day-number y m 1))))
        (date-time-add d (- (day-number y m (base-min (day d) last)) (date->day-number d)))))

    ;; Lookup

    ;; Returns the position of the first element of `coll` that equals `key`, or #f
    (define (position key coll)
      (let loop ((xs (elements coll)) (i 0))
        (cond ((null? xs) #f)
              ((and (not (void? key)) (same? (car xs) key)) i)
              (else (loop (cdr xs) (+ i 1))))))

    (define match-index
      (case-lambda
        ((key coll)
          (or (position key coll)
              (error "match-index: cannot find $0" key)))
        ((key coll default)
          (or (position key coll) default))))

    ;; Returns the element of `values` that corresponds to the first element of `keys` that
    ;; equals `key`; calls `missing` if there is none
    (define (find-value key keys values missing)
      (check-aligned 'lookup keys values)
      (let ((i (position key keys))
            (vals (elements values)))
        (cond ((not i) (missing))
              ((< i (length vals)) (list-ref vals i))
              (else (error "lookup: $0 has no value for position $1" values i)))))

    (define lookup
      (case-lambda
        ((key keys values)
          (find-value key keys values
                      (lambda () (error "lookup: cannot find $0" key))))
        ((key keys values default)
          (find-value key keys values (lambda () default)))))

    ;; Returns the value of the cell at `row` and `column` of a range, counted from 0; it is
    ;; the only cell that is read
    (define cell-at
      (case-lambda
        ((range row)
          (cell-at range row 0))
        ((range row column)
          (if (not (cell-range? range))
              (error "cell-at: $0 is not a range" range))
          (let ((column1 (or (cell-range-column1 range) 0))
                (row1 (or (cell-range-row1 range) 0)))
            (if (and (exact-integer? row) (>= row 0)
                     (exact-integer? column) (>= column 0)
                     (or (not (cell-range-row2 range))
                         (<= (+ row1 row) (cell-range-row2 range)))
                     (or (not (cell-range-column2 range))
                         (<= (+ column1 column) (cell-range-column2 range))))
                (cell-ref (cell-range-sheet range) (+ column1 column) (+ row1 row))
                (error "cell-at: $0 has no cell at row $1 and column $2"
                       range row column))))))

    ;; Views

    ;; Returns the values of the cells of a range that are in the rows which a view of its sheet
    ;; shows, including void for blanks. Only these cells are read.
    (define (filtered range name)
      (if (not (cell-range? range))
          (error "filtered: $0 is not a range" range))
      (if (not (cell-range-column1 range))
          ;; New columns belong to the range, too
          (range-ref (cell-range-sheet range) #f (cell-range-row1 range)
                     #f (cell-range-row2 range)))
      (map (lambda (cell) (apply cell-ref cell))
           (cells-in-rows range (view-rows name (cell-range-sheet range)))))
  )
)

;;; LispSheets Workbook Library
;;;
;;; Library `(lispsheets workbook)` gives code access to the workbook to which it belongs, beyond
;;; reading cells and tables, which `(lispkit cs)` provides. `WorkbookProcedures.swift` registers
;;; it and defines its native part. Documentation/Workbook.md describes the procedures.

(define-library (lispsheets workbook)

  (export ;; Workbook
          workbook-sheets workbook-sheet
          ;; Cells
          cell-set! cell-clear! cell-formula cell-formula-set! cell-input cell-input-set!
          ;; Ranges
          range-set! range-clear! range-fill! range-autofill! range-sort!
          range-find range-replace!
          ;; Merged cells
          range-merge! range-unmerge! merged-ranges cell-merged-range
          ;; Rows and columns
          rows-insert! rows-delete! columns-insert! columns-delete!
          rows-move! columns-move!
          column-count row-count columns-add! rows-add!
          column-width column-width-set! row-height row-height-set!
          columns-hide! columns-unhide! hidden-columns rows-hide! rows-unhide! hidden-rows
          frozen-columns frozen-columns-set! frozen-rows frozen-rows-set!
          ;; Styles
          cell-style cell-effective-style cell-style-set! cell-style-update! range-style-update!
          ;; Tables
          table-names table-schema table-valid? table-invalid-rows table-refresh!
          column-equality unique-column-values merge-invariant-results
          ;; Assets
          asset-names asset-exists? read-asset image-asset asset-path live-asset-path
          write-asset! delete-asset!
          ;; Commands
          add-command! commands remove-command!
          ;; Buttons
          button button-cell
          ;; Change handlers
          add-change-handler! change-handlers remove-change-handler!
          ;; Views
          add-view! views view-rows remove-view!)

  (import (lispkit base)
          (lispkit data-frame)
          (only (lispkit list) any? every?)
          (only (lispkit cs) cell-id current-sheet range-ref table-ref)
          (lispsheets workbook native)
          (only (lispsheets workbook view) compute-cells views view-rows))

  (begin

    ;; Returns the identifier of the cell with the button that has started the running program, or
    ;; `#f` if the program was started in another way
    (define (button-cell)
      (let ((button (pressed-button)))
        (and button (apply cell-id button))))

    ;; Returns the identifiers of the cells of a range that contain `text`, or that show it. The
    ;; options are symbols. A formula depends on the whole range, like with `range-values`.
    ;; `find-cells` reports circular references, whose errors `compute-cells` hides.
    (define (range-find sheet range text . options)
      (apply range-ref (search-range sheet range))
      (compute-cells (pending-range-cells sheet range))
      (map (lambda (cell) (apply cell-id cell))
           (apply find-cells sheet range text options)))

    ;; Sorts the rows of a range by the values in `columns`: a list of columns, or of pairs of a
    ;; column and `ascending` or `descending`. Errors of formulas also have their place in the
    ;; order.
    (define (range-sort! sheet range columns)
      (compute-cells (pending-sort-cells sheet range columns))
      (sort-range! sheet range columns))

    ;; Tables are read with `table-ref`, so that formulas depend on them

    (define (table-frame sheet name)
      (table-ref (or sheet (current-sheet)) name))

    ;; Returns the columns as an association list of names and types
    (define (table-schema sheet name)
      (let loop ((columns (data-frame-column-types (table-frame sheet name)))
                 (schema '()))
        (cond ((null? columns) (reverse schema))
              ((equal? (caar columns) "valid?") (loop (cdr columns) schema))
              (else (loop (cdr columns) (cons (car columns) schema))))))

    ;; Returns the numbers of the rows that are not valid, counted from 0
    (define (table-invalid-rows sheet name)
      (let ((frame (table-frame sheet name)))
        (let loop ((row (- (data-frame-row-count frame) 1))
                   (rows '()))
          (cond ((< row 0) rows)
                ((data-frame-ref frame row "valid?") (loop (- row 1) rows))
                (else (loop (- row 1) (cons row rows)))))))

    ;; Are all rows valid, and does the table satisfy its table invariant?
    (define (table-valid? sheet name)
      (and (null? (table-invalid-rows sheet name))
           (table-invariant-satisfied? sheet name)))

    ;; Returns `#t` if no value of `column` appears more than once, and otherwise the numbers of all
    ;; rows with such values, counted from 0. `column` is a name, a number counted from 0, or a list
    ;; of them, whose values have to be the same together. Rows with a missing value are ignored.
    ;; `same?` compares two values; by default, the type of the column determines how they are
    ;; compared. An own procedure is called for each pair of rows.
    (define unique-column-values
      (case-lambda
        ((table column)
          (unique-rows table (column-names table column) 'type))
        ((table column same?)
          (if (not (procedure? same?))
              (error "$0 is not a procedure that compares two values" same?))
          (unique-rows table (column-names table column) same?))))

    (define (unique-rows table names same?)
      (let* ((columns (map (lambda (name) (data-frame-column table name (void))) names))
             (rows (or (equal-value-rows table names columns (known-comparison table names same?))
                       (matching-rows (complete-rows table names) columns same?))))
        (or (null? rows) rows)))

    ;; Returns the procedure that compares two values of a column by the rules of its type. It is
    ;; the same procedure for all columns with this type.
    (define (column-equality table column)
      (value-equality table (column-name table column)))

    (define (column-name table column)
      (if (integer? column)
          (let ((names (data-frame-column-names table)))
            (if (and (exact? column) (< -1 column (length names)))
                (list-ref names column)
                (error "the table has no column $0" column)))
          column))

    (define (column-names table column)
      (if (null? column)
          (error "there are no columns to compare"))
      (map (lambda (column) (column-name table column))
           (if (list? column) column (list column))))

    ;; `equal-value-rows` can do these comparisons without comparing all pairs of rows.
    (define (known-comparison table names same?)
      (cond ((eq? same? string-ci=?) 'string-ci=?)
            ((eq? same? string=?) 'string=?)
            ((eq? same? =) '=)
            ((eq? same? equal?) 'equal?)
            ((or (eq? same? 'type)
                 (every? (lambda (name) (eq? same? (value-equality table name))) names))
              'type)
            (else #f)))

    ;; Returns those of the given rows for which `same?` is true with another one. It compares all
    ;; pairs, since nothing is known about `same?`; for example, it may not be transitive.
    (define (matching-rows rows columns same?)
      (let* ((rows (list->vector rows))
             (count (vector-length rows))
             (columns (map (lambda (column)
                             (vector-map (lambda (row) (vector-ref column row)) rows))
                           columns))
             (values (car columns))
             (matched (make-vector count #f)))
        (define (others-match? i j)
          (let loop ((columns (cdr columns)))
            (or (null? columns)
                (and (same? (vector-ref (car columns) i) (vector-ref (car columns) j))
                     (loop (cdr columns))))))
        ;; An error for the type of a column must not depend on which pairs are compared
        (if (> count 0)
            (for-each (lambda (column) (same? (vector-ref column 0) (vector-ref column 0)))
                      columns))
        (let next-row ((i 0))
          (if (fx< i count)
              (let ((value (vector-ref values i)))
                (let compare ((j (fx1+ i)))
                  (cond ((fx= j count)
                          (next-row (fx1+ i)))
                        ((and (same? value (vector-ref values j))
                              (others-match? i j))
                          (vector-set! matched i #t)
                          (vector-set! matched j #t)
                          (compare (fx1+ j)))
                        (else
                          (compare (fx1+ j))))))))
        (let loop ((i (- count 1)) (result '()))
          (cond ((< i 0) result)
                ((vector-ref matched i) (loop (- i 1) (cons (vector-ref rows i) result)))
                (else (loop (- i 1) result))))))

    ;; Returns the numbers of the rows without missing values in the given columns.
    (define (complete-rows table names)
      (let loop ((row (- (data-frame-row-count table) 1)) (rows '()))
        (cond ((< row 0) rows)
              ((any? (lambda (name) (data-frame-missing? table row name)) names)
                (loop (- row 1) rows))
              (else (loop (- row 1) (cons row rows))))))

    ;; Combines results of table invariants, which are `#t`, `#f` or lists of rows. If there are
    ;; rows, the result has all of them, since they say more than `#f`.
    (define (merge-invariant-results . results)
      (let loop ((results results) (satisfied #t) (rows '()))
        (cond ((pair? results)
                (let ((result (car results)))
                  (cond ((boolean? result)
                          (loop (cdr results) (and satisfied result) rows))
                        ((and (list? result) (every? row-number? result))
                          (loop (cdr results) satisfied (append result rows)))
                        (else
                          (error "$0 is not the result of a table invariant" result)))))
              ((null? rows) satisfied)
              (else (without-repetitions (sort < rows))))))

    (define (row-number? x)
      (and (integer? x) (exact? x) (>= x 0)))

    (define (without-repetitions rows)
      (let loop ((rows rows) (result '()))
        (cond ((null? rows) (reverse result))
              ((and (pair? result) (= (car rows) (car result))) (loop (cdr rows) result))
              (else (loop (cdr rows) (cons (car rows) result))))))))

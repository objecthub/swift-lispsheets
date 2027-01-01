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
          duplicate-rows merge-invariant-results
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
          (lispkit hashtable)
          (only (lispkit list) every?)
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

    ;; Returns the numbers of the rows, counted from 0, whose value in `column` appears more than
    ;; once. `column` is a name, a number counted from 0, or a list of them, whose values have to
    ;; be the same together. Rows with a missing value are ignored. With the option `ignore-case`,
    ;; the case of text does not matter.
    (define (duplicate-rows table column . options)
      (define ignores-case
        (and (pair? options)
             (if (and (eq? (car options) 'ignore-case) (null? (cdr options)))
                 #t
                 (error "$0 is not an option; use ignore-case" options))))
      (define names (data-frame-column-names table))
      (define (column-values column)
        (data-frame-column table
                           (cond ((not (integer? column)) column)
                                 ((and (exact? column) (< -1 column (length names)))
                                   (list-ref names column))
                                 (else (error "the table has no column $0" column)))
                           missing))
      (define missing (list 'missing))
      (define columns (map column-values (if (list? column) column (list column))))
      (define (key row)
        (let loop ((columns columns) (key '()))
          (if (null? columns)
              key
              (let ((value (vector-ref (car columns) row)))
                (and (not (eq? value missing))
                     (loop (cdr columns)
                           (cons (if (and ignores-case (string? value))
                                     (string-foldcase value)
                                     value)
                                 key)))))))
      (if (null? columns)
          (error "no columns to find duplicate rows"))
      ;; The rows are visited from the last one to the first one, so the result is sorted
      (let ((last (- (data-frame-row-count table) 1))
            (counts (make-equal-hashtable)))
        (do ((row last (- row 1)))
            ((< row 0))
          (let ((key (key row)))
            (if key
                (hashtable-set! counts key (+ (hashtable-ref counts key 0) 1)))))
        (let loop ((row last) (rows '()))
          (if (< row 0)
              rows
              (let ((key (key row)))
                (loop (- row 1)
                      (if (and key (> (hashtable-ref counts key 0) 1)) (cons row rows) rows)))))))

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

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
          ;; Assets
          asset-names asset-exists? read-asset image-asset asset-path live-asset-path
          write-asset! delete-asset!
          ;; Commands
          add-command! commands remove-command!
          ;; Buttons
          button button-cell
          ;; Change handlers
          add-change-handler! change-handlers remove-change-handler!)

  (import (lispkit base)
          (lispkit data-frame)
          (only (lispkit cs) cell-id cell-ref current-sheet range-ref table-ref)
          (lispsheets workbook native))

  (begin

    ;; Returns the identifier of the cell with the button that has started the running program, or
    ;; `#f` if the program was started in another way
    (define (button-cell)
      (let ((button (pressed-button)))
        (and button (apply cell-id button))))

    ;; Reading cells computes their formulas. Those that fail have an error as the result.
    (define (compute-cells cells)
      (for-each (lambda (cell)
                  (guard (e (#t #f))
                    (apply cell-ref cell)))
                cells))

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

    (define (table-valid? sheet name)
      (null? (table-invalid-rows sheet name)))))

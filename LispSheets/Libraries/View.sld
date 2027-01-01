;;; LispSheets View Library
;;;
;;; Library `(lispsheets workbook view)` finds the rows that the views of a sheet show, for the
;;; procedures `view-rows` and `views` of `(lispsheets workbook)` and the function `filtered` of
;;; `(lispsheets formula)`. The result is kept like that of a formula: `view-cell` returns where,
;;; and reading this cell calls `compute-view` if needed. `WorkbookProcedures.swift` has the native
;;; part.

(define-library (lispsheets workbook view)

  (export compute-cells compute-view view-rows views)

  (import (lispkit base)
          (only (lispkit cs) cell-ref range-ref)
          (lispsheets workbook native))

  (begin

    ;; Reading cells computes their formulas. Those that fail have an error as the result.
    (define (compute-cells cells)
      (for-each (lambda (cell)
                  (guard (e (#t #f))
                    (apply cell-ref cell)))
                cells))

    ;; Returns the rows that a view shows, counted from 0, as a list
    (define view-rows
      (case-lambda
        ((name) (view-rows name #f))
        ((name sheet) (apply cell-ref (view-cell sheet name)))))

    ;; Returns the names of all views of a sheet
    (define views
      (case-lambda
        (() (views #f))
        ((sheet) (apply cell-ref (view-cell sheet #f)))))

    ;; Computes the result for `view-rows` or `views`. The formula that calls this belongs to the
    ;; sheet of the view, and records what the result depends on.
    (define (compute-view index)
      (or (view-names index)
          (guard (e (#t (view-failed index e)))
            (for-each (lambda (range) (apply range-ref range)) (view-ranges index))
            (compute-cells (pending-view-cells index))
            (shown-view-rows index (check-view-rows index)))))))

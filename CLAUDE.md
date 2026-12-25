# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this
repository. See [README.md](README.md) for how to build the app and run its tests.

## Conventions

- **Library names are in the singular**, as is the convention for Scheme and LispKit
  libraries: `(lispsheets formula)`, not `(lispsheets formulas)`, like `(lispkit list)` and
  `(lispkit string)`. A name describes what the library is about: `(lispsheets formula)`
  contains the functions that formulas can call.

# LispSheets

A spreadsheet app for macOS, iOS and iPadOS that combines a Scheme interpreter, based on
[LispKit](https://github.com/objecthub/swift-lispkit), with programmable spreadsheets, based
on [LispKitCS](https://github.com/objecthub/swift-lispkit-cs).

The app is at its very beginning: it starts the interpreter and evaluates Scheme expressions.

## Requirements

- Xcode 27.3 or later (the project uses the `project.xcproj` format)
- macOS 26, iOS 26 or iPadOS 26
- [Carthage](https://github.com/Carthage/Carthage)

## Building

1. Build the dependencies. This is needed after cloning the repository, after changing the
   versions in `Cartfile.resolved`, and after switching to a different Xcode version:

   ```bash
   Scripts/bootstrap.sh
   ```

2. Open `LispSheets.xcodeproj`, or run the tests on the command line:

   ```bash
   xcodebuild test -project LispSheets.xcodeproj -scheme LispSheets -destination 'platform=macOS'
   ```

   ```bash
   xcodebuild test -project LispSheets.xcodeproj -scheme LispSheets -destination 'platform=iOS Simulator,name=iPhone 17'
   ```

To move to newer versions of LispKit and LispKitCS, run `carthage update --no-build` and then
`Scripts/bootstrap.sh`.

## Structure

- `LispSheets`: the app, one target for all platforms. `SchemeEngine.swift` holds the
  interpreter and the workbook of sheets.
- `LispSheetsTests`: the tests
- `Scripts/bootstrap.sh`: builds the dependencies into `Carthage/Build`, which is not under
  version control
- `Documentation/Functions.md`: the spreadsheet functions that formulas can call.
  `LispSheets/Functions.sld` defines them, and `FunctionLibrary.swift` registers them.

## License

LispSheets is available under the [Apache License 2.0](LICENSE).

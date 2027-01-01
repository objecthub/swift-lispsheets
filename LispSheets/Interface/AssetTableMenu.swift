//
//  AssetTableMenu.swift
//  LispSheets
//

import SwiftUI

///
/// A menu with the assets from which a new table can be read
///
struct AssetTableMenu: View {
  let title: LocalizedStringKey
  let assets: AssetCatalog
  let choose: (String) -> Void

  var body: some View {
    let names = TableReader.suitableAssets(self.assets)
    Menu(self.title) {
      ForEach(names, id: \.self) { name in
        Button {
          self.choose(name)
        } label: {
          Text(verbatim: name)
        }
      }
    }
    .disabled(names.isEmpty)
  }
}

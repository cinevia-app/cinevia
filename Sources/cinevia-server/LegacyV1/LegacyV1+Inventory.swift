extension LegacyV1 {
    /// Column names of inventory lists written before 2.0.0, mapped to the current names.
    static let inventoryColumns: [String: String] = [
        "kurzname": "short_name",   // wire-compat for app build 18, remove after 2.0.0
        "titel": "title",           // wire-compat for app build 18, remove after 2.0.0
    ]

    /// Header of an inventory list with old column names replaced.
    static func inventoryHeader(_ header: [String]) -> [String] {
        header.map { inventoryColumns[$0] ?? $0 }
    }

    /// File name of the inventory list in a source before 2.0.0 (`existing.csv` today); still read.
    static let inventoryFile = "bestand.csv"   // wire-compat for app build 18, remove after 2.0.0
}

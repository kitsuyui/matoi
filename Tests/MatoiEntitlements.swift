// SPDX-License-Identifier: GPL-3.0-only
import Foundation

let data = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
let signed = try PropertyListSerialization.propertyList(from: data, format: nil) as? NSDictionary
let expected: NSDictionary = [
    "com.apple.security.app-sandbox": true,
    "com.apple.security.network.client": true,
    "com.apple.security.temporary-exception.files.home-relative-path.read-only": ["/Applications/"]
]
precondition(signed == expected, "Review changes to the app's effective sandbox permissions")

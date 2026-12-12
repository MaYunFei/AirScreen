import Foundation
import CoreGraphics
let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? []
let data = try JSONSerialization.data(withJSONObject: windows)
FileHandle.standardOutput.write(data)

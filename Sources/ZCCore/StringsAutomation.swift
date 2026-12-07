import Foundation

// The texts of what the tool now does by itself (0.4.0). One more table of `Strings`, in a file of its own: the keys are
// in `StringKey`, and the test that keeps both languages in step covers them like every other.

extension Strings {
    static func automation(_ key: StringKey) -> (zh: String, en: String) {
        switch key {
        default: return (key.rawValue, key.rawValue)
        }
    }
}

import Foundation

/// Compares release versions, for the sources' updates and the release notes.
///
/// Upstream's checker also asked GitHub for SideInstaller's newest release and
/// offered it in a banner. The fork doesn't: that release is another app, and
/// installed from here it would only add an upstream copy beside this one.
enum UpdateChecker {

    /// "v1.5.3" → "1.5.3". Nil for an empty tag.
    static func version(fromTag tag: String) -> String? {
        var v = tag.trimmingCharacters(in: .whitespacesAndNewlines)
        if v.first == "v" || v.first == "V" { v.removeFirst() }
        return v.isEmpty ? nil : v
    }

    /// Compare dotted versions numerically, so "0.10.0" > "0.9.0". Anything
    /// after a "-" (e.g. "-beta.1") is ignored.
    static func isNewer(_ lhs: String, than rhs: String) -> Bool {
        func parts(_ v: String) -> [Int] {
            let core = v.split(separator: "-", maxSplits: 1).first ?? ""
            return core.split(separator: ".").map { Int($0) ?? 0 }
        }
        let a = parts(lhs)
        let b = parts(rhs)
        for i in 0..<max(a.count, b.count) {
            let l = i < a.count ? a[i] : 0
            let r = i < b.count ? b[i] : 0
            if l != r { return l > r }
        }
        return false
    }
}

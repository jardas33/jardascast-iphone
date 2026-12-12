import Foundation

/// Small regex helper on top of NSRegularExpression (works on iOS and Linux).
public struct Rx {
    public let re: NSRegularExpression

    public init(_ pattern: String, ignoreCase: Bool = false, multiline: Bool = false) {
        var o: NSRegularExpression.Options = []
        if ignoreCase { o.insert(.caseInsensitive) }
        if multiline { o.insert(.anchorsMatchLines) }
        // Patterns are fixed in the source; a bad one is a programming error.
        re = try! NSRegularExpression(pattern: pattern, options: o)
    }

    public func matches(_ s: String) -> Bool {
        re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
    }

    /// Capture groups of the first match (index 0 = whole match). Missing groups are "".
    public func first(_ s: String) -> [String]? {
        guard let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
        return Rx.groups(m, in: s)
    }

    public func all(_ s: String) -> [[String]] {
        re.matches(in: s, range: NSRange(s.startIndex..., in: s)).map { Rx.groups($0, in: s) }
    }

    /// Matches with ranges, for replacing.
    public func allMatches(_ s: String) -> [NSTextCheckingResult] {
        re.matches(in: s, range: NSRange(s.startIndex..., in: s))
    }

    public func replace(_ s: String, _ f: ([String]) -> String) -> String {
        let ms = allMatches(s)
        if ms.isEmpty { return s }
        var out = ""
        var last = s.startIndex
        for m in ms {
            guard let r = Range(m.range, in: s) else { continue }
            out += s[last..<r.lowerBound]
            out += f(Rx.groups(m, in: s))
            last = r.upperBound
        }
        out += s[last...]
        return out
    }

    static func groups(_ m: NSTextCheckingResult, in s: String) -> [String] {
        (0..<m.numberOfRanges).map { i in
            let r = m.range(at: i)
            guard r.location != NSNotFound, let rr = Range(r, in: s) else { return "" }
            return String(s[rr])
        }
    }
}

public extension String {
    func before(_ c: Character) -> String { firstIndex(of: c).map { String(self[..<$0]) } ?? self }
    func after(_ c: Character) -> String { firstIndex(of: c).map { String(self[index(after: $0)...]) } ?? self }
    func afterLast(_ c: Character) -> String { lastIndex(of: c).map { String(self[index(after: $0)...]) } ?? self }
    func beforeLast(_ c: Character) -> String { lastIndex(of: c).map { String(self[..<$0]) } ?? self }
    func before(_ s: String) -> String { range(of: s).map { String(self[..<$0.lowerBound]) } ?? self }
    func after(_ s: String) -> String { range(of: s).map { String(self[$0.upperBound...]) } ?? self }
    /// Address without query and fragment.
    var urlPath: String { before("?").before("#") }
    func trimmed() -> String { trimmingCharacters(in: .whitespacesAndNewlines) }
    func removingPrefix(_ p: String) -> String { hasPrefix(p) ? String(dropFirst(p.count)) : self }
    func removingSuffix(_ p: String) -> String { hasSuffix(p) ? String(dropLast(p.count)) : self }
    func containsCI(_ s: String) -> Bool { range(of: s, options: .caseInsensitive) != nil }
    func padLeft(_ n: Int, _ c: Character = "0") -> String { count >= n ? self : String(repeating: c, count: n - count) + self }
    var nilIfBlank: String? { trimmed().isEmpty ? nil : self }
}

/// Host of an address, or nil.
public func hostOf(_ url: String?) -> String? {
    guard let u = url, let c = URLComponents(string: u) else { return nil }
    return c.host
}

/// Resolves [ref] against [base] like a browser would.
public func resolveURL(_ ref: String, base: String) -> String {
    if let b = URL(string: base), let u = URL(string: ref, relativeTo: b) { return u.absoluteString }
    if let enc = ref.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed.union(CharacterSet(charactersIn: "%#"))),
       let b = URL(string: base), let u = URL(string: enc, relativeTo: b) { return u.absoluteString }
    return ref
}

public func nowMs() -> Int64 { Int64(Date().timeIntervalSince1970 * 1000) }

/// "1:02:03" or "2:03".
public func formatTime(_ ms: Int64) -> String {
    let t = max(0, ms / 1000)
    if t >= 3600 { return String(format: "%ld:%02ld:%02ld", t / 3600, t % 3600 / 60, t % 60) }
    return String(format: "%ld:%02ld", t / 60, t % 60)
}

public enum Base64URL {
    public static func encode(_ s: String) -> String { encode(Data(s.utf8)) }
    public static func encode(_ d: Data) -> String {
        d.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
    public static func decode(_ s: String) -> String? {
        var b = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while b.count % 4 != 0 { b += "=" }
        guard let d = Data(base64Encoded: b) else { return nil }
        return String(data: d, encoding: .utf8)
    }
}

public extension Array {
    subscript(safe i: Int) -> Element? { i >= 0 && i < count ? self[i] : nil }
}

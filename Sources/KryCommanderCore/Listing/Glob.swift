import Foundation

public enum Glob {
    /// Linear (O(n·m)) wildcard match, case-insensitive: `*` and `?` stay inside one path segment, `**` crosses folders.
    /// nil = bad pattern (empty or over 200 chars). Never backtracks, so a model-chosen pattern cannot stall a walk.
    public static func matcher(_ g: String) -> (@Sendable (String) -> Bool)? {
        guard !g.isEmpty, g.count <= 200 else { return nil }
        enum T { case lit(Character), one, star, deep }
        var toks: [T] = [], i = g.startIndex
        while i < g.endIndex {
            let c = g[i]
            if c == "*" {
                let n = g.index(after: i)
                if n < g.endIndex, g[n] == "*" { toks.append(.deep); i = g.index(after: n); continue }
                toks.append(.star)
            } else if c == "?" { toks.append(.one) } else { toks.append(.lit(Character(String(c).lowercased()))) }
            i = g.index(after: i)
        }
        let pattern = toks
        return { subject in
            // A star may match nothing: let its state advance without consuming input.
            func close(_ r: inout [Bool]) {
                for j in 0..<pattern.count where r[j] {
                    switch pattern[j] { case .star, .deep: r[j + 1] = true; default: break }
                }
            }
            var cur = [Bool](repeating: false, count: pattern.count + 1); cur[0] = true; close(&cur)
            for ch in subject {
                let c = Character(String(ch).lowercased())
                var next = [Bool](repeating: false, count: pattern.count + 1)
                for j in 0..<pattern.count where cur[j] {
                    switch pattern[j] {
                    case .lit(let l): if l == c { next[j + 1] = true }
                    case .one: if c != "/" { next[j + 1] = true }
                    case .star: if c != "/" { next[j] = true }
                    case .deep: next[j] = true
                    }
                }
                close(&next); cur = next
            }
            return cur[pattern.count]
        }
    }

    /// `;`-separated list (`*.jpg;*.png`): a name matches when any part does. `*.*` matches every name,
    /// also one without an extension (Total Commander). nil when no part is a valid pattern.
    public static func anyOf(_ list: String) -> (@Sendable (String) -> Bool)? {
        let parts = list.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let ms = parts.compactMap { matcher($0 == "*.*" ? "*" : $0) }
        guard !ms.isEmpty else { return nil }
        return { name in ms.contains { $0(name) } }
    }
}

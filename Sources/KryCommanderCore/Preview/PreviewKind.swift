import Foundation

/// What the preview pane shows for a file (M3-AC-01). Pure: decides from the name and the first bytes.
public enum PreviewKind: Sendable, Equatable {
    case markdown, text, code(String), json, csv, image, pdf, binary, unsupported

    static let codeLanguages: [String: String] = [
        "swift": "swift", "py": "python", "js": "javascript", "mjs": "javascript", "jsx": "javascript",
        "ts": "javascript", "tsx": "javascript", "yml": "yaml", "yaml": "yaml",
        "sh": "shell", "bash": "shell", "zsh": "shell",
        "c": "c", "h": "c", "cpp": "c", "m": "c", "go": "go", "rs": "rust", "java": "java", "rb": "ruby",
        "html": "html", "css": "css", "xml": "xml", "toml": "toml", "sql": "sql",
    ]
    static let images: Set<String> = ["png", "jpg", "jpeg", "gif", "heic", "heif", "tiff", "tif", "bmp", "webp"]
    static let texts: Set<String> = ["txt", "log", "text", "ini", "conf", "cfg", "env"]

    /// `head` = the first bytes of the file (the first 8 KiB are inspected for NUL).
    public static func detect(url: URL, head: Data) -> PreviewKind {
        let ext = url.pathExtension.lowercased()
        let textLike: PreviewKind
        switch ext {
        case "md", "markdown": textLike = .markdown
        case "json": textLike = .json
        case "csv", "tsv": textLike = .csv
        case _ where texts.contains(ext): textLike = .text
        case _ where codeLanguages[ext] != nil: textLike = .code(codeLanguages[ext]!)
        case "pdf": return .pdf
        case _ where images.contains(ext): return .image
        default: return .unsupported
        }
        // UTF-16 text legitimately contains NUL bytes; only a UTF-16 BOM exempts it.
        let utf16 = head.starts(with: [0xFF, 0xFE]) || head.starts(with: [0xFE, 0xFF])
        return !utf16 && head.prefix(8192).contains(0) ? .binary : textLike
    }
}

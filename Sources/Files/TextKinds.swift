import Foundation

/// Which files' text is worth finding.
enum TextKinds {
    /// Largest text file read.
    static let maxText = 1 << 20
    /// Largest PDF or document read.
    static let maxDocument = 64 << 20
    /// The most text kept from one PDF or document.
    static let maxKept = 512 << 10

    private static let textExtensions: Set<String> = [
        "txt", "text", "md", "markdown", "mdx", "rst", "org", "tex", "csv", "tsv", "json", "jsonl", "yaml", "yml", "toml", "ini",
        "cfg", "conf", "xml", "plist", "html", "htm", "css", "scss", "sass", "less", "js", "mjs", "cjs", "ts", "tsx", "jsx", "mts",
        "cts", "swift", "rs", "go", "py", "pyi", "rb", "php", "java", "kt", "kts", "scala", "c", "h", "cc", "cpp", "cxx", "hpp",
        "hh", "m", "mm", "cs", "fs", "sh", "bash", "zsh", "fish", "lua", "sql", "vue", "svelte", "astro", "zig", "nim", "hs", "ml",
        "mli", "ex", "exs", "erl", "clj", "dart", "r", "jl", "nix", "tf", "hcl", "proto", "graphql", "gql", "gradle", "cmake", "mk",
        "dockerfile", "env", "properties", "srt", "vtt", "diff", "patch", "pl", "pm", "ps1", "bat", "vim", "el", "lisp", "scm",
        "elm", "sol", "asm", "s", "metal", "glsl", "wgsl", "hlsl", "eml", "ics", "vcf", "tsbuildinfo", "lock",
    ]
    private static let documentExtensions: Set<String> = ["pdf", "docx", "doc", "odt", "rtf"]
    private static let plainNames: Set<String> = [
        "readme", "license", "makefile", "dockerfile", "changelog", "gemfile", "procfile", "brewfile", "justfile", "notes", "todo",
    ]
    /// Folders whose files are made by tools, not written: their names are
    /// still indexed, their text is not.
    static let made: Set<String> = ["vendor", "dist", "build", "out", "coverage", "Caches", "cache", "tmp", "logs"]

    /// Whether a file's text is worth indexing, from its name and size; nil
    /// if not, else whether it is a PDF or document whose text must be got
    /// out of it.
    static func kind(name: String, size: Int) -> Bool? {
        guard size > 0 else { return nil }
        let lower = name.lowercased()
        guard let dot = lower.lastIndex(of: "."), dot != lower.startIndex else {
            return plainNames.contains(lower) && size <= maxText ? false : nil
        }
        let ext = String(lower[lower.index(after: dot)...])
        if documentExtensions.contains(ext) { return size <= maxDocument ? true : nil }
        guard textExtensions.contains(ext), size <= maxText else { return nil }
        // Made by tools: lockfiles, minified and bundled code, data dumps.
        if ext == "lock" || lower.hasSuffix("-lock.json") || lower.hasSuffix("-lock.yaml") || lower.hasSuffix(".min.js")
            || lower.hasSuffix(".min.css") || lower.hasSuffix(".bundle.js") || lower == "tsconfig.tsbuildinfo" || ext == "tsbuildinfo" {
            return nil
        }
        if ext == "json" || ext == "jsonl" || ext == "csv" || ext == "tsv" || ext == "xml" || ext == "plist" {
            return size <= 100 << 10 ? false : nil
        }
        return false
    }
}

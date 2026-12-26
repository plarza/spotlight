import Foundation
import QuartzCore

/// Sentences with a mistake, and sentences without: what is put right, what is missed, and what is wrongly touched.
enum SpellingCheck {
    static func run(_ wrong: String, _ fine: String) {
        Speller.tells = CommandLine.arguments.contains("--tell")
        func lines(_ file: String) -> [String] { ((try? String(contentsOfFile: file, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init).filter { !$0.hasPrefix("#") } }
        let from = CACurrentMediaTime()
        print("judge: \(CLI.wait { await Judge.shared.load() }) in \(Int((CACurrentMediaTime() - from) * 1000)) ms")
        var right = 0, seen = 0, all = 0, times: [Double] = [], extra = 0
        func fix(_ text: String) -> (String, [Mistake]) {
            let at = CACurrentMediaTime(), found = CLI.wait { await Speller.check(text) }
            times.append((CACurrentMediaTime() - at) * 1000)
            var out = text as NSString
            for one in found.sorted(by: { $0.range.location > $1.range.location }) { out = out.replacingCharacters(in: one.range, with: one.instead[0]) as NSString }
            return (out as String, found)
        }
        for line in lines(wrong) {
            let halves = line.split(separator: "\t").map(String.init)
            guard halves.count == 2 else { continue }
            all += 1
            let (made, found) = fix(halves[0])
            if !found.isEmpty { seen += 1 }
            if made == halves[1] { right += 1 } else { print("  \(found.isEmpty ? "missed" : "wrong ")  \(halves[0])\(found.isEmpty ? "" : "  →  \(made)")") }
        }
        let good = lines(fine)
        for line in good { let (made, found) = fix(line); if !found.isEmpty { extra += 1; print("  touched \(line)  →  \(made)") } }
        times.sort()
        print("put right \(right) of \(all) (seen \(seen)); \(extra) of \(good.count) good ones touched; \(Int(times[times.count / 2])) ms a sentence, worst \(Int(times.last ?? 0))")
    }
}

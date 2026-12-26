import AppKit
import NaturalLanguage

/// Finds words that are misspelled, and words that are right but not meant. macOS's dictionary and the words people mix up say
/// what could have been meant; `Judge` says whether it was. How something is said is left alone: no grammar, no style.
nonisolated struct Mistake: Sendable, Hashable {
    /// Where it is, in UTF-16 units, as every text field counts.
    let range: NSRange
    let word: String
    /// What it should be, the likeliest first.
    let instead: [String]
}

nonisolated enum Speller {
    // MARK: Words

    /// Words people take for one another, by sound or by habit.
    private static let mixed = "there their they're|your you're|its it's|to too two|then than|lose loose|affect effect|accept except|hear here|know no|knew new|past passed|principal principle|weather whether|whose who's|piece peace|breath breathe|advice advise|quiet quite|where were we're|by buy bye|brake break|bare bear|right write|wait weight|waste waist|week weak|plain plane|whole hole|meet meat|great grate|see sea|threw through|hire higher|bored board|steak stake|read red|won one|son sun|hour our|for four|ate eight|cell sell|cent sent|die dye|fair fare|flour flower|heal heel|knight night|mail male|pair pear|pour poor|rain reign|role roll|sail sale|scene seen|some sum|tail tale|wear where|allowed aloud|altar alter|desert dessert|device devise|practice practise|licence license|stationary stationery|complement compliment|council counsel|elicit illicit|ensure insure|farther further|formally formerly|personal personnel|precede proceed|though thought through tough thorough|form from|of off|sent send|lead led|choose chose|bought brought|dairy diary|angel angle|trail trial|peak peek pique|conscious conscience|been bean|would wood"
    /// Small words the fingers mix up: likelier by chance too, so more is asked of them.
    private static let tiny = "on in no|it in is if"
    /// Only this way round: nobody means the first where the second fits.
    private static let slipped = "manger>manager|untied>united|pubic>public|lets>let's|cant>can't|wont>won't|id>I'd|ill>I'll|hell>he'll|shell>she'll|wed>we'd|well>we'll|fro>for|bets>best|costumer>customer|causal>casual|cloths>clothes|exited>excited|sing>sign|spilt>split|quite>quit|tow>two|hsa>has|form>from|perused>pursued"
    /// An apostrophe left out, where what's left is no word.
    private static let bare: [String: String] = Dictionary(uniqueKeysWithValues: "whats what's|thats that's|dont don't|doesnt doesn't|didnt didn't|isnt isn't|arent aren't|wasnt wasn't|werent weren't|hasnt hasn't|havent haven't|hadnt hadn't|wouldnt wouldn't|couldnt couldn't|shouldnt shouldn't|hes he's|shes she's|theyre they're|youre you're|weve we've|theyve they've|youve you've|ive I've|im I'm|youll you'll|theyll they'll|itll it'll|theres there's|heres here's|wheres where's|whos who's|hows how's|youd you'd|theyd they'd".split(separator: "|").map { let two = $0.split(separator: " "); return (String(two[0]), String(two[1])) })
    private static let mixes: [String: [(String, Double)]] = {
        var out: [String: [String: Double]] = [:]
        for (list, more) in [(mixed, 0.0), (tiny, 2)] { for group in list.split(separator: "|") {
            let group = group.split(separator: " ").map(String.init)
            for word in group { for other in group where other != word { out[word, default: [:]][other] = min(out[word]?[other] ?? .infinity, more) } }
        } }
        for one in slipped.split(separator: "|") { let two = one.split(separator: ">").map(String.init); out[two[0], default: [:]][two[1]] = 0 }
        return out.mapValues { $0.sorted { $0.key < $1.key }.map { ($0.key, $0.value) } }
    }()
    /// "Could of": only after these.
    private static let helpers: Set<String> = ["could", "should", "would", "must", "might", "may", "couldn't", "shouldn't", "wouldn't", "may"]
    /// Written as they are said, and meant so.
    private static let casual: Set<String> = Set("lol lmao omg idk tbh brb btw imo imho fyi asap thx pls plz ur u r k ok okay yeah yep yup nah nope gonna wanna gotta kinda sorta dunno lemme gimme haha hahaha hehe hmm hmmm umm uh ugh ah aw aww oh ooh whoa yay meh pfft phew tmr tmrw tomoz arvo reckon mate g'day cya sup yo bro sis fam bruh dude nvm smh ikr ty np gg wfh pov irl afk ngl rn til 'til cos cuz coz 'cause em 'em y'all ain't innit gotcha whatcha dude vibes sus cringe".split(separator: " ").map(String.init))

    /// Words by how common they are, from the list the app has for meaning.
    private static let common: [String: Int] = Meaning.shared.ranks
    /// The words one slip away from each: a letter missed, added, changed or two swapped.
    private static func slips(_ word: String, within most: Int) -> [String] {
        let letters = Array(word), all = Array("abcdefghijklmnopqrstuvwxyz")
        var out: Set<String> = []
        func add(_ made: [Character]) { let made = String(made); if made != word, let rank = common[made], rank < most { out.insert(made) } }
        for n in 0...letters.count {
            if n < letters.count { var one = letters; one.remove(at: n); add(one) }
            if n + 1 < letters.count { var one = letters; one.swapAt(n, n + 1); add(one) }
            for c in all { var one = letters; one.insert(c, at: n); add(one); if n < letters.count { one = letters; one[n] = c; add(one) } }
        }
        return out.sorted { (common[$0] ?? .max) < (common[$1] ?? .max) }
    }

    private static func distance(_ a: String, _ b: String) -> Int {
        let a = Array(a.lowercased()), b = Array(b.lowercased())
        var rows = Array(repeating: Array(repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in 0...a.count { rows[i][0] = i }; for j in 0...b.count { rows[0][j] = j }
        for i in stride(from: 1, through: a.count, by: 1) { for j in stride(from: 1, through: b.count, by: 1) {
            rows[i][j] = min(rows[i - 1][j] + 1, rows[i][j - 1] + 1, rows[i - 1][j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
            if i > 1, j > 1, a[i - 1] == b[j - 2], a[i - 2] == b[j - 1] { rows[i][j] = min(rows[i][j], rows[i - 2][j - 2] + 1) }
        } }
        return rows[a.count][b.count]
    }

    // MARK: Checking

    struct Word: Sendable { let range: NSRange, text: String; let isFirst: Bool }

    /// The words worth a look: not addresses, names of things in code, numbers or what is all capitals.
    static func words(_ text: String) -> [Word] {
        let whole = text as NSString
        var out: [Word] = [], first = true
        guard let chunks = try? NSRegularExpression(pattern: #"\S+"#), let inside = try? NSRegularExpression(pattern: #"[\p{L}][\p{L}'’]*[\p{L}]|[\p{L}]"#) else { return [] }
        for chunk in chunks.matches(in: text, range: NSRange(location: 0, length: whole.length)) {
            let said = whole.substring(with: chunk.range)
            let core = said.trimmingCharacters(in: .punctuationCharacters)
            defer { first = said.last.map { ".!?:".contains($0) } ?? false }
            if core.contains(where: { $0.isNumber || "@/\\_<>{}=$#~|+*.".contains($0) }) || said.hasPrefix("#") || said.hasPrefix("@") || said.hasPrefix("`") || said.hasPrefix("-") { continue }
            var isStart = first
            for word in inside.matches(in: text, range: chunk.range) {
                let one = whole.substring(with: word.range)
                defer { isStart = false }
                // camelCase and SHOUTING
                if one.dropFirst().contains(where: \.isUppercase) { continue }
                out.append(Word(range: word.range, text: one, isFirst: isStart))
            }
        }
        return out
    }

    /// `known`: words he has said are right.
    static func check(_ text: String, known: Set<String> = [], upTo caret: Int? = nil) async -> [Mistake] {
        let all = words(text), whole = text as NSString
        guard !all.isEmpty else { return [] }
        let language = NLLanguageRecognizer(), isLong = all.count > 3
        language.processString(text)
        let found = language.dominantLanguage, isEnglish = !isLong || found == .english || (language.languageHypotheses(withMaximum: 3)[.english] ?? 0) > 0.2
        let wrong = await misspelled(all.map(\.text), isEnglish ? nil : found?.rawValue)
        var out: [Mistake] = []
        // As it will be once what was found so far is put right: the next word is judged in that.
        var fixed = "", upTo = 0
        for (n, word) in all.enumerated() {
            let lower = word.text.lowercased().replacingOccurrences(of: "’", with: "'")
            if known.contains(lower) || casual.contains(lower) { continue }
            // Still being written.
            if let caret, caret == word.range.location + word.range.length { continue }
            let isWrong = wrong[n] != nil
            var ways: [(String, Double)] = []
            if let guesses = wrong[n] {
                // Two letters, a name, or one without a vowel (npm): not for a dictionary to say.
                if lower.count < 3 || word.text.first!.isUppercase && !word.isFirst || !lower.contains(where: { "aeiouy".contains($0) }) && !lower.allSatisfy({ "teh".contains($0) }) && slips(lower, within: 256).isEmpty { continue }
                for guess in guesses.prefix(8) where guess.lowercased() != lower { ways.append((guess, 2 * Double(distance(word.text, guess)))) }
                for slip in slips(lower, within: 1 << 14).prefix(8) where !ways.contains(where: { $0.0.lowercased() == slip }) { ways.append((slip, 2)) }
            } else if isEnglish {
                ways = mixes[lower] ?? []
                if lower == "of", n > 0, helpers.contains(all[n - 1].text.lowercased()) { ways = [("have", -4)] }
                // A word seldom used, one slip from one that is often.
                if lower.count > 2, let rank = common[lower], rank > 1024 { for slip in slips(lower, within: 1 << 12).prefix(12) where slip.count > 1 && !ways.contains(where: { $0.0 == slip }) { ways.append((slip, 8)) } }
            }
            if isEnglish, let whole = bare[lower] { ways = [(whole, 0)] }
            guard !ways.isEmpty else { continue }
            guard isEnglish else { out.append(Mistake(range: word.range, word: word.text, instead: ways.prefix(4).map(\.0))); continue }
            // What stands around it: the sentence, and a little before.
            let line = whole.paragraphRange(for: word.range), end = word.range.location + word.range.length, to = min(line.location + line.length, end + 60)
            let before = String((fixed + whole.substring(with: NSRange(location: upTo, length: word.range.location - upTo))).split(separator: "\n", omittingEmptySubsequences: false).last ?? "").suffix(240), after = whole.substring(with: NSRange(location: end, length: to - end)).split(separator: " ", omittingEmptySubsequences: false).prefix(9).joined(separator: " ").trimmingCharacters(in: .newlines)
            // "Me too" ends there; "me to" doesn't.
            if lower == "too", after.first(where: { !$0.isWhitespace }).map({ !$0.isLetter && !$0.isNumber }) ?? true { ways.removeAll { $0.0 == "to" }; if ways.isEmpty { continue } }
            let space = before.last == " ", trimmed = String(space ? before.dropLast() : before)
            func put(_ said: String) -> String { (space ? " " : "") + cased(said, word) + after }
            guard let scores = await Judge.shared.weigh(trimmed, [put(word.text)] + ways.map { put($0.0) }) else {
                // Without a judge, only what is no word at all.
                if isWrong { out.append(Mistake(range: word.range, word: word.text, instead: ways.prefix(4).map { cased($0.0, word) })) }
                continue
            }
            let ranked = zip(ways, scores.dropFirst()).map { ($0.0, $1 - $0.1) }.sorted { $0.1 > $1.1 }, gain = ranked[0].1 - scores[0]
            if Self.tells { print("   \(word.text): " + ranked.prefix(3).map { "\($0.0) \(String(format: "%+.1f", $0.1 - scores[0]))" }.joined(separator: ", ")) }
            // Not in the dictionary, but it reads better as it is: a name, a tool, a word too new.
            let isKnown = (common[ranked[0].0.lowercased()] ?? .max) < 1 << 14 || bare[lower] != nil
            // A capital at the start of a sentence says nothing of whether it's a name, so a little more is asked.
            let isName = isWrong && bare[lower] == nil && word.isFirst && word.text.first!.isUppercase
            guard gain > (isWrong || bare[lower] != nil ? isName ? 3 : isKnown ? -5 : 0 : Self.least) else { continue }
            let instead = ranked.filter { $0.1 > ranked[0].1 - 6 }.prefix(4).map { cased($0.0, word) }
            out.append(Mistake(range: word.range, word: word.text, instead: instead))
            fixed += whole.substring(with: NSRange(location: upTo, length: word.range.location - upTo)) + instead[0]; upTo = end
        }
        return out
    }
    nonisolated(unsafe) static var tells = false
    /// How much likelier another word has to be before one that is a word itself is called wrong.
    static let least = 1.75

    private static func cased(_ said: String, _ like: Word) -> String { like.text.first!.isUppercase && said != said.uppercased() ? said.prefix(1).uppercased() + said.dropFirst() : said }

    /// What macOS doesn't know, each with what it would write.
    @MainActor private static func misspelled(_ words: [String], _ language: String?) -> [Int: [String]] {
        let checker = NSSpellChecker.shared, own = Locale.preferredLanguages.first { $0.hasPrefix("en") }?.replacingOccurrences(of: "-", with: "_")
        let wanted = language ?? own.flatMap { checker.availableLanguages.contains($0) ? $0 : nil } ?? "en"
        guard checker.availableLanguages.contains(wanted) else { return [:] }
        var out: [Int: [String]] = [:]
        for (n, word) in words.enumerated() {
            let word = word.replacingOccurrences(of: "’", with: "'"), whole = NSRange(location: 0, length: (word as NSString).length)
            guard checker.checkSpelling(of: word, startingAt: 0, language: wanted, wrap: false, inSpellDocumentWithTag: 0, wordCount: nil).length > 0 else { continue }
            out[n] = checker.guesses(forWordRange: whole, in: word, language: wanted, inSpellDocumentWithTag: 0) ?? []
        }
        return out
    }
}

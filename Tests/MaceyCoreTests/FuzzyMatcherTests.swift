import MaceyCore
import Testing

struct FuzzyMatcherTests {
    @Test func nonSubsequenceIsNil() {
        #expect(FuzzyMatcher.score(query: "xyz", candidate: "Safari") == nil)
        #expect(FuzzyMatcher.score(query: "fas", candidate: "Safari") == nil)
    }

    @Test func caseAndDiacriticInsensitive() {
        #expect(FuzzyMatcher.score(query: "SAF", candidate: "safari") != nil)
        #expect(FuzzyMatcher.score(query: "cafe", candidate: "Café") != nil)
        #expect(FuzzyMatcher.score(query: "café", candidate: "CAFE") != nil)
    }

    @Test func tierOrder() throws {
        let query = "code"
        let exact = try #require(FuzzyMatcher.score(query: query, candidate: "Code"))
        let prefix = try #require(FuzzyMatcher.score(query: query, candidate: "Codex Launcher Extra Long Name"))
        let wordStart = try #require(FuzzyMatcher.score(query: query, candidate: "VS Code"))
        let substring = try #require(FuzzyMatcher.score(query: query, candidate: "Xcode"))
        let scattered = try #require(FuzzyMatcher.score(query: query, candidate: "Color Picker Debug Edition"))
        #expect(exact > prefix)
        #expect(prefix > wordStart)
        #expect(wordStart > substring)
        #expect(substring > scattered)
    }

    @Test func acronymRanksAsWordStart() throws {
        let acronym = try #require(FuzzyMatcher.score(query: "vsc", candidate: "Visual Studio Code"))
        let substring = try #require(FuzzyMatcher.score(query: "vsc", candidate: "Avscan"))
        let prefix = try #require(FuzzyMatcher.score(query: "vsc", candidate: "Vscode Helper Application"))
        #expect(acronym > substring)
        #expect(prefix > acronym)
    }

    @Test func camelCaseWordStart() throws {
        let camel = try #require(FuzzyMatcher.score(query: "time", candidate: "QuickTime Player"))
        let substring = try #require(FuzzyMatcher.score(query: "time", candidate: "Sometimes"))
        #expect(camel > substring)
    }

    @Test func tierNamesTheMatch() {
        let candidates: [(String, FuzzyMatcher.Tier?)] = [
            ("Code", .exact), ("Codex", .prefix), ("VS Code", .wordStart), ("Xcode", .substring),
            ("Color Picker Debug Edition", .scattered), ("Safari", nil),
        ]
        for (candidate, tier) in candidates {
            #expect(FuzzyMatcher.tier(query: " code ", candidate: candidate) == tier)
        }
        #expect(FuzzyMatcher.tier(query: " ", candidate: "Code") == nil)
        #expect(FuzzyMatcher.Tier.substring < .wordStart)
    }

    @Test func scoreAddsALengthBonusToTheTier() {
        #expect(FuzzyMatcher.score(query: "", candidate: "Code") == 0)
        #expect(FuzzyMatcher.score(query: "code", candidate: "Code") == 1000)
        #expect(FuzzyMatcher.score(query: "code", candidate: "Codex") == 898)
        #expect(FuzzyMatcher.score(query: "code", candidate: "VS Code") == 696)
        #expect(FuzzyMatcher.score(query: "code", candidate: "Xcode") == 498)
        #expect(FuzzyMatcher.score(query: "code", candidate: "Color Picker Debug Edition") == 238)
    }
}

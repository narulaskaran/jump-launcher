import JumpCore
import Testing

@Test func fuzzyExactMatchIsOneThousand() {
    #expect(FuzzyMatcher.score(query: "Safari", title: "Safari") == 1000)
    #expect(FuzzyMatcher.score(query: "safari", title: "Safari") == 1000)
    #expect(FuzzyMatcher.score(query: "SAFARI", title: "safari") == 1000)
    #expect(FuzzyMatcher.score(query: "naïve", title: "Naive") == 1000)
    #expect(FuzzyMatcher.score(query: "NAIVE", title: "naïve") == 1000)
    #expect(FuzzyMatcher.score(query: "東京", title: "東京") == 1000)
}

@Test func fuzzyPrefixBeatsWeakerMatchesAndStaysBelowExact() {
    let prefix = FuzzyMatcher.score(query: "saf", title: "Safari")
    let exact = FuzzyMatcher.score(query: "Safari", title: "Safari")
    let word = FuzzyMatcher.score(query: "safari", title: "Web Safari Plus")
    #expect(prefix != nil)
    #expect(prefix! >= 850)
    #expect(prefix! < 1000)
    #expect(exact! > prefix!)
    #expect(prefix! > word!)

    let short = FuzzyMatcher.score(query: "s", title: "Safari")!
    let longer = FuzzyMatcher.score(query: "safar", title: "Safari")!
    #expect(longer > short)
    #expect(short >= 850)
}

@Test func fuzzyWordBoundaryBeatsMidWord() {
    let boundary = FuzzyMatcher.score(query: "store", title: "App Store")
    let midWord = FuzzyMatcher.score(query: "store", title: "Microstore")
    #expect(boundary != nil)
    #expect(midWord != nil)
    #expect(boundary! > midWord!)
    #expect(boundary! < 850)
}

@Test func fuzzyCamelCaseAndAcronymBeatScatteredCharacters() {
    let camel = FuzzyMatcher.score(query: "gc", title: "GoogleChrome")
    let spaced = FuzzyMatcher.score(query: "gc", title: "Google Chrome")
    let acronym = FuzzyMatcher.score(query: "hp", title: "HTMLParser")
    let scattered = FuzzyMatcher.score(query: "gc", title: "xxgxxcxx")
    #expect(camel != nil)
    #expect(spaced != nil)
    #expect(acronym != nil)
    #expect(scattered != nil)
    #expect(camel! > scattered!)
    #expect(spaced! > scattered!)
    #expect(acronym! > FuzzyMatcher.score(query: "hp", title: "xhxp")!)
}

@Test func fuzzyConsecutiveRunBeatsGappedSubsequence() {
    let tight = FuzzyMatcher.score(query: "chrome", title: "Google Chrome")
    let gapped = FuzzyMatcher.score(query: "chrome", title: "c-h-r-o-m-e")
    #expect(tight != nil)
    #expect(gapped != nil)
    #expect(tight! > gapped!)
}

@Test func fuzzyUsesAlternateNamesAndKeywords() {
    #expect(FuzzyMatcher.score(query: "zzz", title: "Safari") == nil)
    #expect(FuzzyMatcher.score(query: "", title: "Safari") == nil)
    let keyword = FuzzyMatcher.score(query: "browser", title: "Safari", keywords: ["browser"])
    #expect(keyword == 1000)
    let alternate = FuzzyMatcher.score(
        query: "mozilla",
        title: "Firefox",
        alternateNames: ["Mozilla Firefox"]
    )
    #expect(alternate != nil)
    #expect(alternate! >= 850)
    let best = FuzzyMatcher.score(
        query: "notes",
        title: "Stickies",
        alternateNames: ["Notes"],
        keywords: ["memo"]
    )
    #expect(best == 1000)
}

@Test func fuzzyScoresStayInRange() {
    let samples = [
        FuzzyMatcher.score(query: "a", title: "Alphabetical"),
        FuzzyMatcher.score(query: "chrome", title: "Google Chrome"),
        FuzzyMatcher.score(query: "gc", title: "Google Chrome"),
        FuzzyMatcher.score(query: "東", title: "東京"),
        FuzzyMatcher.score(query: "cafe", title: "Café Deluxe"),
    ]
    for sample in samples {
        #expect(sample != nil)
        #expect(sample! >= 0)
        #expect(sample! <= 1000)
    }
    #expect(FuzzyMatcher.score(query: "東", title: "東京")! >= 850)
}

@Test func fuzzyRanksFiveHundredItemsWithinFiveMilliseconds() {
    let titles = (0..<500).map { index in
        "Application \(index) Safari Chrome Notes Mail Maps"
    }
    _ = FuzzyMatcher.score(query: "saf", title: "Safari")
    let clock = ContinuousClock()
    let elapsed = clock.measure {
        for title in titles {
            _ = FuzzyMatcher.score(
                query: "saf",
                title: title,
                alternateNames: ["Alt \(title)"],
                keywords: ["kw"]
            )
        }
    }
    #expect(elapsed < .milliseconds(5))
}

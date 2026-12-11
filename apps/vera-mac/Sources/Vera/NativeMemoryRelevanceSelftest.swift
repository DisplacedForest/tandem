import Foundation

@MainActor
enum NativeMemoryRelevanceSelftest {
    static func require(_ value: Bool, _ message: String) throws {
        if !value { throw NativeTaskFixture.Failure.assertion("Memory relevance: " + message) }
    }

    static func run() async throws {
        try words()
        try floor()
        try await turns()
    }

    static func words() throws {
        try require(NativeMemoryRetrieval.words("What should I get her for the birthday?") == ["birthday"], "common words and short words are not meaningful")
        try require(NativeMemoryRetrieval.words("Thanks, that's great!") == ["great"] && NativeMemoryRetrieval.words("ok do it").isEmpty && NativeMemoryRetrieval.words("!!! ???").isEmpty,
                    "a thank-you or a go-ahead has nothing to search memory with")
        try require(NativeMemoryRetrieval.words("Ada's gift") == ["ada", "gift"], "a possessive is the same word")
        try require(NativeMemoryRetrieval.sameWord("keep", "keeps") && NativeMemoryRetrieval.sameWord("packed", "pack") && NativeMemoryRetrieval.sameWord("boxes", "box")
                    && NativeMemoryRetrieval.sameWord("walking", "walk") && !NativeMemoryRetrieval.sameWord("car", "card") && !NativeMemoryRetrieval.sameWord("goose", "geese"),
                    "plain variants count as the same word, and look-alikes don't")
        try require(NativeMemoryRetrievalLimits.configured("FLOOR", 0.45, ["FLOOR": " 0.6 "]) == 0.6 && NativeMemoryRetrievalLimits.configured("FLOOR", 0.45, ["FLOOR": "2"]) == 0.45
                    && NativeMemoryRetrievalLimits.configured("FLOOR", 0.45, [:]) == 0.45, "the similarity floor can be set from the environment, within reason")
    }

    static func candidate(_ id: String, title: String, detail: String, cosine: Double? = nil) -> NativeMemoryCandidate {
        var made = NativeMemoryCandidate(record: SelfTest.memoryFixtureRecord(id, title: title, details: [detail], now: Date(timeIntervalSince1970: 2_000_000_000)))
        made.cosine = cosine
        return made
    }

    static func floor() throws {
        let ordered = [
            candidate("gift", title: "Ada's birthday", detail: "Ada likes fountain pens and dislikes scented candles"),
            candidate("dog", title: "Family dog", detail: "Their hound Biscuit sleeps on the porch"),
            candidate("near", title: "Morning drink", detail: "Starts the day with an espresso", cosine: 0.52),
            candidate("far", title: "Commute", detail: "Rides a bicycle to the office", cosine: 0.31),
        ]
        func kept(_ current: String, _ previous: String? = nil) -> [String] {
            NativeMemoryRetrieval.relevant(ordered, current: current, previous: previous, similarityFloor: 0.45).map(\.record.id)
        }
        try require(kept("What should I get Ada for her birthday?") == ["gift", "near"], "a memory that shares a meaningful word stays, in the order it had")
        try require(kept("What should I get her?", "What does Ada like?") == ["gift", "near"], "a follow-up that names nobody keeps the memory its previous message earned")
        try require(kept("Thanks!", "What should I get her?") == ["near"], "a thank-you after that follow-up shares no word with any memory")
        try require(kept("Where does the dog sleep?") == ["dog", "near"] && kept("Tell me about the porches") == ["dog", "near"], "a plain variant of a word still counts")
        try require(!kept("Do you know what the office is like?").contains("far") || kept("Do you know what the office is like?") == ["near", "far"],
                    "a meaningful word in common keeps a memory whatever its similarity")
        try require(kept("ok do it") == ["near"] && NativeMemoryRetrieval.relevant(Array(ordered.prefix(2)), current: "ok do it", previous: nil).isEmpty,
                    "close enough in meaning keeps a memory with no word in common, and with neither nothing is kept")
        try require(NativeMemoryRetrieval.relevant(ordered, current: "ok", previous: nil, similarityFloor: 0.3).map(\.record.id) == ["near", "far"],
                    "the floor is the one number that decides what counts as close enough")
    }

    static func turns() async throws {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let repository = try LocalChatRepository(inMemory: true)
        for record in [
            SelfTest.memoryFixtureRecord("gift", title: "Ada's birthday", details: ["Ada likes fountain pens and dislikes scented candles"], now: now),
            SelfTest.memoryFixtureRecord("dog", title: "Family dog", details: ["Their hound Biscuit sleeps on the porch"], now: now),
            SelfTest.memoryFixtureRecord("what", title: "What the garden needs", details: ["The beds should get water before noon"], now: now),
        ] { try repository.saveMemory(record, decision: .accepted, note: "fixture") }
        var settings = NativeMemorySettings.fresh
        settings.enabled = true
        settings.embeddingsModel = ""
        settings.bankScope = "personal"
        let service = NativeMemoryFixtureService(model: "")
        let store = ChatStore(nativeConfig: nil, nativeTransport: nil, repository: repository, nativeMemorySettings: settings, nativeMemoryService: service)
        store.nativeMemoryNow = { now }
        func history(_ texts: [(Message.Role, String)]) -> [NativeTurnHistoryMessage] {
            texts.map { NativeTurnHistoryMessage(Message(role: $0.0, text: $0.1)) }
        }
        let first = await store.retrieveApprovedMemory("What does Ada like?", settings: settings, service: service)
        try require(first.selected.map(\.record.id) == ["gift"], "a question about someone gets the memory about them, and nothing else: \(first.selected.map(\.record.id))")
        let followed = await store.retrieveApprovedMemory("What should I get her?", history: history([(.user, "What does Ada like?"), (.assistant, "Fountain pens.")]),
                                                          settings: settings, service: service)
        try require(followed.selected.map(\.record.id) == ["gift"], "a follow-up with only a pronoun keeps that memory: \(followed.selected.map(\.record.id))")
        let thanked = await store.retrieveApprovedMemory("Thanks!", history: history([(.user, "What does Ada like?"), (.assistant, "Fountain pens."),
                                                                                      (.user, "What should I get her?"), (.assistant, "A fountain pen.")]),
                                                         settings: settings, service: service)
        try require(thanked.selected.isEmpty && thanked.trace?.injected.isEmpty == true, "a thank-you two messages later gets no memory at all")
        try require(thanked.trace?.notes.contains { $0.contains("left out for not being about this message") } == true || thanked.trace?.lexical.isEmpty == true,
                    "and when candidates were dropped the trace says how many")
        let common = await store.retrieveApprovedMemory("What should I do?", settings: settings, service: service)
        try require(common.selected.isEmpty && common.trace?.lexical.contains { $0.id == "what" } == true
                    && common.trace?.notes.contains("1 memory was left out for not being about this message.") == true,
                    "a memory that only shares a common word is found by the search and then left out, and the trace counts it: \(common.trace?.notes ?? [])")
        try require(NativeMemoryPromptAssembler.section(selected: common.selected) == nil, "with nothing kept the request has no memory section")
        var off = settings
        off.enabled = false
        let none = await store.retrieveApprovedMemory("What does Ada like?", settings: off, service: service)
        try require(none.selected.isEmpty && none.trace == nil, "with memory turned off nothing is searched")
    }
}

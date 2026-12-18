import Foundation
@testable import OatsCore
import Testing

/// Recipes: built-ins, user files, the "/" picker's filter, running one through `Ask.run`, and the follow-up email shape.
extension AskTests {
    var recipes: URL { ws.root.appendingPathComponent("Recipes") }

    @Test func builtInRecipesLoadThenUserFilesByName() throws {
        #expect(Recipe.all(in: recipes).map(\.id) == ["follow-up-email", "brief-me", "coach-me", "write-prd", "product-feedback", "next-steps"])
        #expect(Recipe.builtIns.allSatisfy { $0.builtIn && !"\($0.name) \($0.prompt)".localizedCaseInsensitiveContains("slack") })
        #expect(Recipe.find(Recipe.followUpEmailID, in: recipes)?.output == .email)

        try FileManager.default.createDirectory(at: recipes, withIntermediateDirectories: true)
        try Data("---\nname: \"Keycloak risks\"\noutput: clipboard\n---\n\nList the Keycloak risks.\n".utf8)
            .write(to: recipes.appendingPathComponent("risks.md"))
        try Data("Not allowed to replace a built-in.".utf8).write(to: recipes.appendingPathComponent("coach-me.md"))
        try Data("---\nname: Empty\n---\n".utf8).write(to: recipes.appendingPathComponent("empty.md"))
        let copy = try #require(Recipe.find("coach-me", in: recipes)).duplicate(into: recipes)

        let all = Recipe.all(in: recipes)
        #expect(all.map(\.id).suffix(2) == ["coach-me-copy", "risks"])
        #expect(all.last == Recipe(id: "risks", name: "Keycloak risks", prompt: "List the Keycloak risks.", output: .clipboard))
        #expect(all.first { $0.id == "coach-me" }?.builtIn == true)
        #expect(copy.lastPathComponent == "coach-me-copy.md")
        #expect(Recipe.find("coach-me-copy", in: recipes)?.prompt == Recipe.find("coach-me", in: recipes)?.prompt)
        #expect(Recipe(markdown: "Just a prompt.", id: "bare") == Recipe(id: "bare", name: "bare", prompt: "Just a prompt."))
    }

    @Test func slashPickerFiltersByName() {
        #expect(Recipe.pickerQuery("/co") == "co")
        #expect(Recipe.pickerQuery("/") == "")
        #expect(Recipe.pickerQuery("what /co") == nil && Recipe.pickerQuery("/a\nb") == nil)
        func names(_ q: String) -> [String] { Recipe.matching(q, in: Recipe.builtIns).map(\.name) }
        #expect(names("").count == Recipe.builtIns.count)
        #expect(names("co") == ["Coach me"])
        #expect(names("w") == ["Write a PRD", "What should I do next", "Follow-up email"])
        #expect(names("FEED") == ["Gather product feedback"])
        #expect(names("product feed") == ["Gather product feedback"])
        #expect(names("zzz").isEmpty)
    }

    @Test func aRecipeRunsThroughAskWithItsPromptAndExtraDetail() async throws {
        let (_, pricing) = try pair()
        let backend = StreamingNotes(pieces: ["Subject: Pricing tiers\n\nHi Jane,\n\nI'll redo the tiers [m1 00:12:50]."])
        let out = Log<AskLine>()
        let request = AIRequest(question: "Sign it Alex.", scope: .meeting(pricing.id), chat: "email", recipe: Recipe.followUpEmailID)
        await Ask.run(AIRequest(json: request.json), library: library, backend: backend, recipes: recipes) { out.add($0) }

        let prompt = try #require(backend.prompts.items.first)
        #expect(prompt.contains("Write a short follow-up email"))
        #expect(prompt.hasSuffix("More detail:\nSign it Alex."))
        let answer = try #require(out.items.last?.answer)
        #expect(answer.citations.map(\.quote) == ["I'll redo the tiers this week."])
        #expect(pricing.chat("email").first?.text == "Follow-up email: Sign it Alex.")

        // With no typed text the prompt alone is the instruction; an unknown recipe is one error line.
        await Ask.run(AIRequest(question: "", scope: .meeting(pricing.id), recipe: "coach-me"), library: library, backend: backend, recipes: recipes) { _ in }
        #expect(backend.prompts.items[1].hasSuffix("Question: \(Recipe.find("coach-me")!.prompt)"))
        let missing = Log<AskLine>()
        await Ask.run(AIRequest(question: "", scope: .all, recipe: "nope"), library: library, backend: backend, recipes: recipes) { missing.add($0) }
        #expect(missing.items == [AskLine(error: "No recipe nope.")])
    }

    @Test func requestsWithoutARecipeKeepTheirJSON() throws {
        let old = #"{"chat":"2025-11-16-070200","question":"What did Jane want?","scope":{"meetingIDs":["abc"]}}"#
        let request = try #require(AIRequest(json: old))
        #expect(request.recipe == nil && request.question == "What did Jane want?")
        #expect(request.json == old)
        #expect(AIRequest(question: "", scope: .all, recipe: "brief-me").json.contains(#""recipe":"brief-me""#))
    }

    @Test func followUpEmailParsesSubjectAndBody() {
        let parsed = Recipe.email(from: "**Subject:** Keycloak cut-over\n\nHi Jane,\n\n- Cut-over Friday [m1 00:12:41]\n\nBest,\nAlex", title: "Sync")
        #expect(parsed.subject == "Keycloak cut-over")
        #expect(parsed.body == "Hi Jane,\n\n• Cut-over Friday\n\nBest,\nAlex")
        let bare = Recipe.email(from: "Hi Marcus,\n\nThanks for today.", title: "Stand-up")
        #expect(bare.subject == "Follow-up: Stand-up" && bare.body == "Hi Marcus,\n\nThanks for today.")
        #expect(Recipe.email(from: "Subject:\nHi all,", title: "Sync") == (subject: "Follow-up: Sync", body: "Hi all,"))
    }
}

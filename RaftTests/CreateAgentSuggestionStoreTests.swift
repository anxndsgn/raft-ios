import Foundation
import Testing
@testable import Raft

/// A card's suggested model and effort in the create form: prefilled, marked while unchanged,
/// gone with another runtime.
@MainActor
struct CreateAgentSuggestionStoreTests {
    private let base = "GET servers/srv-1/machines/m-1"

    private func form(_ runtime: String) -> String {
        #"""
        {"protocolVersion":3,"runtimeId":"\#(runtime)","revision":"r1",
         "dataSchema":{"type":"object","required":["model"],"properties":{
           "model":{"type":"string","title":"Model","x-optionSource":"model"},
           "reasoningEffort":{"type":"string","title":"Reasoning","x-optionSource":"reasoningEffort"}}},
         "uiSchema":{"order":["model","reasoningEffort"]},
         "optionSources":{
           "model":{"sourceId":"model","kind":"select","pointer":"/model"},
           "reasoningEffort":{"sourceId":"reasoningEffort","kind":"dependent_select","pointer":"/reasoningEffort","dependsOn":"/model"}}}
        """#
    }

    private func load() async -> CreateAgentStore {
        let core = TestCore(session: sampleSession())
        core.server.on("\(base)/runtime-options", .json(200, #"{"options":[{"runtimeId":"claude","canSelectInThisContext":true},{"runtimeId":"codex","canSelectInThisContext":true}]}"#))
        for runtime in ["claude", "codex"] {
            let route = "\(base)/runtime-forms/v2/\(runtime)"
            core.server.on(route, .json(200, form(runtime)))
            core.server.on("\(route)/option-sources/model", .json(200, #"{"sourceId":"model","kind":"select","options":[{"value":"m-a","label":"A"},{"value":"m-b","label":"B"}],"defaultValue":"m-a","customValueAllowed":true}"#))
            core.server.on("\(route)/option-sources/reasoningEffort", .json(200, #"{"sourceId":"reasoningEffort","kind":"dependent_select","optionsByValue":{"m-a":[{"value":"","label":"Default"},{"value":"high","label":"High"}],"m-b":[{"value":"","label":"Default"},{"value":"high","label":"High"}]}}"#))
        }
        let workspace = Workspace(serverId: "srv-1", currentUserId: "u-1", api: core.api, preferences: .inMemory(readOnly: false), realtime: FakeRealtime())
        let card = AgentCreateCardAction(
            name: "spark", requiredComputer: "m-1", suggestedRuntime: "claude", suggestedModel: "m-b", suggestedEffort: "high", suggestedEnvVars: []
        )
        let store = CreateAgentStore(workspace: workspace, card: card)
        await store.load()
        return store
    }

    @Test func theMarkFollowsTheValue() async {
        let store = await load()
        #expect(store.formValues["model"] == .string("m-b"))
        #expect(store.formValues["reasoningEffort"] == .string("high"))
        #expect(store.showsSuggestedChip(for: "model"))
        #expect(store.showsSuggestedChip(for: "reasoningEffort"))
        #expect(store.basicFieldKeys == ["model"])
        #expect(store.advancedFieldKeys == ["reasoningEffort"])

        store.setFieldValue(.string("m-a"), for: "model")
        #expect(!store.showsSuggestedChip(for: "model"))
        // Offered by the other model too: kept.
        #expect(store.showsSuggestedChip(for: "reasoningEffort"))
        store.setFieldValue(.string("m-b"), for: "model")
        #expect(store.showsSuggestedChip(for: "model"))
    }

    @Test func aTypedModelHasNoEffort() async {
        let store = await load()
        store.setFieldValue(.string("m-custom"), for: "model")
        #expect(store.formValues["model"] == .string("m-custom"))
        #expect(store.advancedFieldKeys.isEmpty)
        #expect(!store.showsSuggestedChip(for: "reasoningEffort"))
    }

    @Test func anotherRuntimeStartsOnItsOwnDefaults() async {
        let store = await load()
        store.selectRuntime("codex")
        #expect(store.formValues.isEmpty)
        #expect(await eventually { await store.formValues["model"] == .string("m-a") })
        #expect(!store.showsSuggestedChip(for: "model"))
        // Back to the first one: the suggestion does not come back.
        store.selectRuntime("claude")
        #expect(await eventually { await store.formValues["model"] == .string("m-a") })
        #expect(store.suggestedFieldValues.isEmpty)
    }
}

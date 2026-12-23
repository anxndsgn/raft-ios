import Foundation
import Testing
@testable import Raft

// MARK: Permissions & Identity Validation (§23.1, §23.3.2)

struct CreateAgentPermissionAndValidationTests {
    @Test func onlyOwnerAndAdminCanCreateAgents() {
        #expect(AuthServer(id: "s1", name: "Team", role: "owner").canCreateAgents)
        #expect(AuthServer(id: "s1", name: "Team", role: "ADMIN").canCreateAgents)
        #expect(!AuthServer(id: "s1", name: "Team", role: "member").canCreateAgents)
        #expect(!AuthServer(id: "s1", name: "Team", role: "guest").canCreateAgents)
        #expect(!AuthServer(id: "s1", name: "Team", role: nil).canCreateAgents)
    }

    @Test func agentNameValidatorAcceptsValidASCIIAndUnicodeNames() {
        #expect(AgentNameValidator.validate("swift-fox") == nil)
        #expect(AgentNameValidator.validate("A_1-b") == nil)
        #expect(AgentNameValidator.validate("  代码助手_01  ") == nil)
        #expect(AgentNameValidator.validate(String(repeating: "a", count: 32)) == nil)
    }

    @Test func agentNameValidatorRejectsEmptyInvalidAndReserved() {
        #expect(AgentNameValidator.validate("") == .empty)
        #expect(AgentNameValidator.validate("   ") == .empty)
        #expect(AgentNameValidator.validate("1bot") == .invalid)
        #expect(AgentNameValidator.validate("-bot") == .invalid)
        #expect(AgentNameValidator.validate("bot name") == .invalid)
        #expect(AgentNameValidator.validate(String(repeating: "a", count: 33)) == .invalid)

        for reserved in ["all", "ALL", "human", "humans", "agent", "agents", "here", "idle", "busy", "system", "reminders"] {
            #expect(AgentNameValidator.validate(reserved) == .reserved)
        }
    }

    @Test func descriptionLengthLimitIs300() {
        #expect(!AgentNameValidator.isDescriptionTooLong(String(repeating: "x", count: 300)))
        #expect(AgentNameValidator.isDescriptionTooLong(String(repeating: "x", count: 301)))
    }

    @Test func randomAvatarAndNameGeneratorsProduceValidValues() {
        let name = AgentIdentityGenerator.randomName()
        #expect(AgentNameValidator.validate(name) == nil)

        let first = AgentIdentityGenerator.randomAvatarKey()
        let second = AgentIdentityGenerator.randomAvatarKey(excluding: first)
        #expect(AgentFace.allKeys.contains(first))
        #expect(AgentFace.allKeys.contains(second))
        #expect(first != second)
    }
}

// MARK: Target & Runtime Default Selection (§23.4.2, §23.8)

struct CreateAgentSelectionTests {
    @Test func initialTargetPrefersRememberedThenOwnThenFirstThenCloud() {
        let mine = AgentMachine(id: "m-mine", name: "mac-studio", status: "online", ownerUserId: "u-me")
        let other = AgentMachine(id: "m-other", name: "linux-box", status: "online", ownerUserId: "u-other")
        let online = [other, mine]

        // 1. Remembered online machine wins.
        #expect(CreateAgentStore.chooseInitialTarget(
            onlineMachines: online,
            currentUserId: "u-me",
            rememberedMachineId: "m-other",
            cloudAvailable: true
        ) == .computer(machineId: "m-other"))

        // 2. Stale/offline remembered machine falls back to user's own online machine.
        #expect(CreateAgentStore.chooseInitialTarget(
            onlineMachines: online,
            currentUserId: "u-me",
            rememberedMachineId: "m-offline",
            cloudAvailable: true
        ) == .computer(machineId: "m-mine"))

        // 3. No own machine falls back to first online machine.
        #expect(CreateAgentStore.chooseInitialTarget(
            onlineMachines: [other],
            currentUserId: "u-me",
            rememberedMachineId: nil,
            cloudAvailable: true
        ) == .computer(machineId: "m-other"))

        // 4. No online machines falls back to Hosted by Raft when available.
        #expect(CreateAgentStore.chooseInitialTarget(
            onlineMachines: [],
            currentUserId: "u-me",
            rememberedMachineId: nil,
            cloudAvailable: true
        ) == .cloud)

        // 5. No online machines and no cloud -> .none.
        #expect(CreateAgentStore.chooseInitialTarget(
            onlineMachines: [],
            currentUserId: "u-me",
            rememberedMachineId: nil,
            cloudAvailable: false
        ) == .none)
    }

    @Test func initialRuntimePrefersRememberedIfSelectableElseFirstSelectable() {
        let options = [
            RuntimeSelectionOption(runtimeId: "codex", availableForNew: false, canSelectInThisContext: false),
            RuntimeSelectionOption(runtimeId: "claude", availableForNew: true, canSelectInThisContext: true),
            RuntimeSelectionOption(runtimeId: "gemini", availableForNew: true, canSelectInThisContext: true),
        ]

        #expect(CreateAgentStore.chooseInitialRuntime(options: options, rememberedRuntimeId: "gemini") == "gemini")
        #expect(CreateAgentStore.chooseInitialRuntime(options: options, rememberedRuntimeId: "codex") == "claude")
        #expect(CreateAgentStore.chooseInitialRuntime(options: options, rememberedRuntimeId: nil) == "claude")
    }

    @Test func preferencesAreIsolatedPerServerAndMachine() {
        let suite = "raft.test.createAgent.\(UUID().uuidString)"
        let prefs = CreateAgentPreferences(suiteName: suite)
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }

        prefs.save(serverId: "s1", machineId: "m1", runtimeId: "claude")
        prefs.save(serverId: "s2", machineId: "m2", runtimeId: "codex")

        #expect(prefs.lastMachineId(serverId: "s1") == "m1")
        #expect(prefs.lastRuntimeId(serverId: "s1", machineId: "m1") == "claude")
        #expect(prefs.lastMachineId(serverId: "s2") == "m2")
        #expect(prefs.lastRuntimeId(serverId: "s2", machineId: "m2") == "codex")
        #expect(prefs.lastRuntimeId(serverId: "s1", machineId: "m2") == nil)
    }
}

// MARK: Runtime Form v2 / v3 Engine (§23.4, §23.5, §23.7)

struct RuntimeFormEngineTests {
    private func sampleDefinition() -> RuntimeFormDefinition {
        RuntimeFormDefinition(
            protocolVersion: 3,
            runtimeId: "claude",
            revision: "rev-1",
            requiredClientCapabilities: ["runtime_form.v3"],
            dataSchema: RuntimeFormDataSchema(
                required: ["provider", "model"],
                allOf: [
                    RuntimeFormAllOfClause(
                        condition: .object([
                            "properties": .object(["provider": .object(["const": .string("openrouter")])])
                        ]),
                        thenRequired: ["apiKey"],
                        elseRequired: []
                    )
                ],
                properties: [
                    "provider": RuntimeFormProperty(type: "string", title: "Provider", optionSource: "providers"),
                    "model": RuntimeFormProperty(type: "string", title: "Model", optionSource: "models"),
                    "reasoningEffort": RuntimeFormProperty(type: "string", title: "Reasoning", optionSource: "efforts"),
                    "apiKey": RuntimeFormProperty(type: "string", title: "API key", writeOnly: true),
                    "command": RuntimeFormProperty(type: "string", title: "Start command"),
                    "envVars": RuntimeFormProperty(type: "object", title: "Environment", additionalPropertiesType: "string"),
                ]
            ),
            uiSchema: RuntimeFormUISchema(
                order: ["provider", "model", "apiKey", "reasoningEffort", "command", "envVars"],
                layout: RuntimeFormLayout(advanced: ["/command", "/envVars"]),
                rules: [
                    RuntimeFormV3Rule(
                        scope: "#/properties/apiKey",
                        effect: "SHOW",
                        conditionScope: "#/properties/provider",
                        conditionSchema: .object(["const": .string("openrouter")])
                    )
                ]
            ),
            optionSources: [
                "providers": RuntimeFormOptionSourceRef(sourceId: "providers", kind: "select", pointer: "/provider"),
                "models": RuntimeFormOptionSourceRef(sourceId: "models", kind: "dependent_select", pointer: "/model", dependsOn: "/provider"),
                "efforts": RuntimeFormOptionSourceRef(sourceId: "efforts", kind: "dependent_select", pointer: "/reasoningEffort", dependsOn: "/model"),
            ]
        )
    }

    private func sampleSources() -> [String: RuntimeFormOptionSource] {
        [
            "providers": RuntimeFormOptionSource(
                sourceId: "providers",
                kind: "select",
                options: [
                    RuntimeFormOptionChoice(value: "anthropic", label: "Anthropic"),
                    RuntimeFormOptionChoice(value: "openrouter", label: "OpenRouter"),
                ],
                defaultValue: "anthropic"
            ),
            "models": RuntimeFormOptionSource(
                sourceId: "models",
                kind: "dependent_select",
                optionsByValue: [
                    "anthropic": [
                        RuntimeFormOptionChoice(value: "claude-sonnet", label: "Claude Sonnet"),
                        RuntimeFormOptionChoice(value: "claude-opus", label: "Claude Opus"),
                    ],
                    "openrouter": [
                        RuntimeFormOptionChoice(value: "or-default", label: "OR Default"),
                    ],
                ],
                defaultValueByValue: [
                    "anthropic": "claude-sonnet",
                    "openrouter": "or-default",
                ],
                customValueAllowedByValue: ["openrouter": true]
            ),
            "efforts": RuntimeFormOptionSource(
                sourceId: "efforts",
                kind: "dependent_select",
                optionsByValue: [
                    "claude-sonnet": [
                        RuntimeFormOptionChoice(value: "medium", label: "Medium"),
                        RuntimeFormOptionChoice(value: "high", label: "High"),
                    ],
                    "or-default": [
                        RuntimeFormOptionChoice(value: "low", label: "Low"),
                    ],
                ],
                defaultValueByValue: [
                    "claude-sonnet": "medium",
                    "or-default": "low",
                ]
            ),
        ]
    }

    // MARK: A card's model and reasoning effort

    /// `claude-opus` with efforts of its own (the sample has none for it).
    private func suggestionSources() -> [String: RuntimeFormOptionSource] {
        var sources = sampleSources()
        sources["efforts"]?.optionsByValue["claude-opus"] = [
            RuntimeFormOptionChoice(value: "", label: "Default"),
            RuntimeFormOptionChoice(value: "low", label: "Low"),
            RuntimeFormOptionChoice(value: "high", label: "High"),
        ]
        sources["efforts"]?.defaultValueByValue["claude-opus"] = "low"
        return sources
    }

    private func suggest(_ model: String?, _ effort: String?) -> (values: [String: JSONValue], applied: [String: String]) {
        let def = sampleDefinition()
        let sources = suggestionSources()
        let initial = RuntimeFormEngine.initialValues(definition: def, optionSources: sources)
        return RuntimeFormEngine.applySuggestion(model: model, effort: effort, values: initial, definition: def, optionSources: sources)
    }

    @Test func aSuggestedModelAndEffortArePrefilled() {
        let both = suggest("claude-opus", "high")
        #expect(both.values["model"] == .string("claude-opus"))
        #expect(both.values["reasoningEffort"] == .string("high"))
        #expect(both.applied == ["model": "claude-opus", "reasoningEffort": "high"])
        // The model alone starts at its own default effort.
        #expect(suggest("claude-opus", nil).values["reasoningEffort"] == .string("low"))
        // The effort alone goes to the form's model.
        let effort = suggest(nil, "high")
        #expect(effort.values["model"] == .string("claude-sonnet"))
        #expect(effort.values["reasoningEffort"] == .string("high"))
        #expect(effort.applied == ["reasoningEffort": "high"])
    }

    @Test func aSuggestionTheFormDoesNotOfferIsLeftOut() {
        // An unlisted model takes its effort with it.
        let unlisted = suggest("claude-next", "high")
        #expect(unlisted.values["model"] == .string("claude-sonnet"))
        #expect(unlisted.values["reasoningEffort"] == .string("medium"))
        #expect(unlisted.applied.isEmpty)
        // An effort the model does not offer: the model stays, with its default.
        let effort = suggest("claude-opus", "max")
        #expect(effort.values["reasoningEffort"] == .string("low"))
        #expect(effort.applied == ["model": "claude-opus"])
        #expect(suggest(nil, nil).applied.isEmpty)
    }

    @Test func aModelWithoutEffortsSendsNone() {
        let def = sampleDefinition()
        let sources = sampleSources()
        let initial = RuntimeFormEngine.initialValues(definition: def, optionSources: sources)
        #expect(!RuntimeFormEngine.isNotOffered(fieldKey: "reasoningEffort", definition: def, optionSources: sources, values: initial))
        #expect(RuntimeFormEngine.submissionValues(definition: def, optionSources: sources, values: initial)["reasoningEffort"] == .string("medium"))
        // The sample lists no efforts for this model.
        let opus = RuntimeFormEngine.applyChange(fieldKey: "model", newValue: .string("claude-opus"), values: initial, definition: def, optionSources: sources)
        #expect(RuntimeFormEngine.isNotOffered(fieldKey: "reasoningEffort", definition: def, optionSources: sources, values: opus))
        let sent = RuntimeFormEngine.submissionValues(definition: def, optionSources: sources, values: opus)
        #expect(sent["model"] == .string("claude-opus"))
        #expect(sent["reasoningEffort"] == nil)
    }

    @Test func anotherProviderLeavesNoStaleModelOrEffort() {
        let def = sampleDefinition()
        let sources = suggestionSources()
        let suggested = suggest("claude-opus", "high").values
        let switched = RuntimeFormEngine.applyChange(fieldKey: "provider", newValue: .string("openrouter"), values: suggested, definition: def, optionSources: sources)
        #expect(switched["model"] == .string("or-default"))
        #expect(switched["reasoningEffort"] == .string("low"))
    }

    @Test func effortNames() {
        #expect(ReasoningEffort.name("off", serverLabel: "No reasoning") == L10n.t("reasoning_effort_none", "Off"))
        #expect(ReasoningEffort.name("xhigh", serverLabel: "x") == L10n.t("reasoning_effort_xhigh", "Extra high"))
        #expect(ReasoningEffort.name("persistent", serverLabel: "Long running") == "Long running")
        #expect(ReasoningEffort.name("ultra") == "Ultra")
    }

    @Test func pointerNormalizationHandlesAllFormats() {
        #expect(RuntimeFormEngine.fieldKey(fromPointer: "/command") == "command")
        #expect(RuntimeFormEngine.fieldKey(fromPointer: "#/properties/apiKey") == "apiKey")
        #expect(RuntimeFormEngine.fieldKey(fromPointer: "/formValues/envVars/FOO") == "envVars")
        #expect(RuntimeFormEngine.fieldKey(fromPointer: "model") == "model")
    }

    @Test func initialValuesAndCascadingDependentSelectsWorkAcrossTwoHops() {
        let def = sampleDefinition()
        let sources = sampleSources()

        let initial = RuntimeFormEngine.initialValues(definition: def, optionSources: sources)
        #expect(initial["provider"] == .string("anthropic"))
        #expect(initial["model"] == .string("claude-sonnet"))
        #expect(initial["reasoningEffort"] == .string("medium"))
        #expect(!RuntimeFormEngine.isVisible(fieldKey: "apiKey", definition: def, values: initial))
        #expect(!RuntimeFormEngine.isRequired(fieldKey: "apiKey", definition: def, values: initial))
        #expect(!RuntimeFormEngine.hasMissingRequiredOrUnavailable(definition: def, optionSources: sources, values: initial))

        // Switching provider to openrouter cascades model -> or-default and reasoningEffort -> low,
        // and reveals & requires apiKey.
        let switched = RuntimeFormEngine.applyChange(
            fieldKey: "provider",
            newValue: .string("openrouter"),
            values: initial,
            definition: def,
            optionSources: sources
        )
        #expect(switched["model"] == .string("or-default"))
        #expect(switched["reasoningEffort"] == .string("low"))
        #expect(RuntimeFormEngine.isVisible(fieldKey: "apiKey", definition: def, values: switched))
        #expect(RuntimeFormEngine.isRequired(fieldKey: "apiKey", definition: def, values: switched))
        #expect(RuntimeFormEngine.hasMissingRequiredOrUnavailable(definition: def, optionSources: sources, values: switched))

        // Filling apiKey satisfies validation.
        let filled = RuntimeFormEngine.applyChange(
            fieldKey: "apiKey",
            newValue: .string("sk-or-123"),
            values: switched,
            definition: def,
            optionSources: sources
        )
        #expect(!RuntimeFormEngine.hasMissingRequiredOrUnavailable(definition: def, optionSources: sources, values: filled))
    }

    @Test func advancedClassificationIncludesLayoutAndOptionalReasoningEffort() {
        let def = sampleDefinition()
        let values = RuntimeFormEngine.initialValues(definition: def, optionSources: sampleSources())

        #expect(!RuntimeFormEngine.isAdvanced(fieldKey: "provider", definition: def, values: values))
        #expect(!RuntimeFormEngine.isAdvanced(fieldKey: "model", definition: def, values: values))
        #expect(RuntimeFormEngine.isAdvanced(fieldKey: "reasoningEffort", definition: def, values: values))
        #expect(RuntimeFormEngine.isAdvanced(fieldKey: "command", definition: def, values: values))
        #expect(RuntimeFormEngine.isAdvanced(fieldKey: "envVars", definition: def, values: values))
    }

    @Test func failClosedRejectsUnsupportedCapabilityOrUnknownRequiredField() {
        var def = sampleDefinition()
        def.requiredClientCapabilities = ["future_capability_v9"]
        #expect(!RuntimeFormEngine.isSupported(definition: def, values: [:]))

        var unknownReq = sampleDefinition()
        unknownReq.dataSchema.properties["mystery"] = RuntimeFormProperty(type: "array")
        unknownReq.dataSchema.required.append("mystery")
        #expect(!RuntimeFormEngine.isSupported(definition: unknownReq, values: [:]))

        // Optional unknown field is ignored (remains supported).
        var unknownOpt = sampleDefinition()
        unknownOpt.dataSchema.properties["mystery"] = RuntimeFormProperty(type: "array")
        #expect(RuntimeFormEngine.isSupported(definition: unknownOpt, values: [:]))
    }

    @Test func submissionValuesOmitsHiddenFieldsAndEmptyEnvVarKeys() {
        let def = sampleDefinition()
        var values = RuntimeFormEngine.initialValues(definition: def, optionSources: sampleSources())
        values["apiKey"] = .string("should-be-omitted-when-hidden")
        values["envVars"] = .object(["": .string("bad"), "FOO": .string("bar")])

        let payload = RuntimeFormEngine.submissionValues(definition: def, values: values)
        #expect(payload["apiKey"] == nil)
        #expect(payload["provider"] == .string("anthropic"))
        #expect(payload["envVars"] == .object(["FOO": .string("bar")]))
    }
}

// MARK: Wire Decoding & Request Encoding (§23.6, §23.8)

struct CreateAgentWireModelTests {
    @Test func decodesServerErrorWithIssuesNamesAndCapacityLimit() throws {
        let json = """
        {
          "error": "Agent limit reached",
          "code": "agent_limit_reached",
          "capacityLimit": { "limitType": "agents", "limit": 5, "agents": 5, "humans": 2 },
          "issues": [{ "code": "required", "pointer": "/formValues/apiKey", "message": "API key is required" }],
          "names": ["PATH", "HOME"]
        }
        """
        let body = try JSONDecoder().decode(ServerErrorBody.self, from: Data(json.utf8))
        #expect(body.code == "agent_limit_reached")
        #expect(body.capacityLimit?.limit == 5)
        #expect(body.capacityLimit?.usedCount == 5)
        #expect(body.issues?.first?.pointer == "/formValues/apiKey")
        #expect(body.names == ["PATH", "HOME"])
    }

    @Test func decodesHostedModelsAndComputesDefaultLabel() throws {
        let json = """
        {
          "models": [
            { "id": "m1", "label": "Fast Model" },
            { "id": "m2", "label": "Smart Model" }
          ],
          "default": "m1",
          "locked": false
        }
        """
        let view = try JSONDecoder().decode(HostedRuntimeModelsView.self, from: Data(json.utf8))
        #expect(view.models.count == 2)
        #expect(view.resolvedDefaultLabel == "Fast Model")
        #expect(!view.locked)
    }

    @Test func encodesComputerAndCloudCreateRequests() throws {
        let comp = CreateAgentRequest.computerHosted(
            name: "  swift-fox ",
            description: "  ",
            avatarKey: "fox",
            machineId: "m1",
            runtimeId: "claude",
            protocolVersion: 3,
            formValues: ["model": .string("claude-sonnet")]
        )
        let compData = try JSONEncoder().encode(comp)
        let compObj = try #require(JSONValue.parse(compData)?.objectValue)
        #expect(compObj["name"] == .string("swift-fox"))
        #expect(compObj["description"] == nil)
        #expect(compObj["avatarUrl"] == .string("pixel:fox"))
        #expect(compObj["machineId"] == .string("m1"))
        #expect(compObj["runtime"] == .string("claude"))

        let cloud = CreateAgentRequest.cloudHosted(
            name: "cloud-bot",
            description: "Helps in cloud",
            avatarKey: "robot",
            hostedModel: nil
        )
        let cloudData = try JSONEncoder().encode(cloud)
        let cloudObj = try #require(JSONValue.parse(cloudData)?.objectValue)
        #expect(cloudObj["external"] == .bool(true))
        #expect(cloudObj["provider"] == .string("antiproton"))
        #expect(cloudObj["hostedModel"] == nil)
    }
}

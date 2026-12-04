import Foundation
import Testing
@testable import Raft

// MARK: 1. Permission Matrix (§24 Modules A–D)

struct AgentAdvancedPermissionsTests {
    private func makeAgent(
        id: String = "a1",
        name: String = "helper",
        runtime: String? = "claude",
        status: String? = "active",
        deletedAt: String? = nil,
        creatorType: String? = "user",
        creatorId: String? = "u-creator",
        external: Bool? = nil,
        serverRole: String? = "member",
        assistantOwnerUserId: String? = nil,
        managedByAppInstallId: String? = nil,
        managedByApp: AgentManagedByApp? = nil
    ) -> AgentProfile {
        AgentProfile(
            id: id,
            name: name,
            runtime: runtime,
            status: status,
            deletedAt: deletedAt,
            creatorType: creatorType,
            creatorId: creatorId,
            external: external,
            serverRole: serverRole,
            assistantOwnerUserId: assistantOwnerUserId,
            managedByAppInstallId: managedByAppInstallId,
            managedByApp: managedByApp
        )
    }

    @Test func ownerHasFullPermissionsOnActiveComputerAgent() {
        let agent = makeAgent(serverRole: "admin")
        let perms = AgentAdvancedPermissions.resolve(agent: agent, role: "owner", currentUserId: "u-other")

        #expect(perms.isManagerOrCreator)
        #expect(perms.isServerAdmin)
        #expect(perms.canViewPrivateSurfaces)
        #expect(perms.canEditProfile)
        #expect(perms.canEditRuntime)
        #expect(perms.canEditServerRole)
        #expect(perms.canRestartOrResetSession)
        #expect(perms.canFullReset)
        #expect(perms.canArchive)
        #expect(perms.canManageAppAccess)
        #expect(perms.canManageBuiltinScopes)
        #expect(perms.canInterruptSubagent)
    }

    @Test func adminPermissionsAndServerRoleHierarchy() {
        let memberAgent = makeAgent(serverRole: "member")
        let adminOnMember = AgentAdvancedPermissions.resolve(agent: memberAgent, role: "ADMIN", currentUserId: "u-other")
        #expect(adminOnMember.isServerAdmin)
        #expect(adminOnMember.isManagerOrCreator)
        #expect(adminOnMember.canEditProfile)
        #expect(adminOnMember.canEditRuntime)
        #expect(adminOnMember.canEditServerRole)
        #expect(adminOnMember.canFullReset)
        #expect(adminOnMember.canArchive)

        // Admin cannot change another admin-role agent's serverRole; owner can.
        let adminAgent = makeAgent(serverRole: "admin")
        let adminOnAdmin = AgentAdvancedPermissions.resolve(agent: adminAgent, role: "admin", currentUserId: "u-other")
        #expect(!adminOnAdmin.canEditServerRole)
        #expect(adminOnAdmin.canEditProfile)

        // Unrecognized agent serverRole disables role editing even for owner.
        let unknownRoleAgent = makeAgent(serverRole: "owner")
        let ownerOnUnknown = AgentAdvancedPermissions.resolve(agent: unknownRoleAgent, role: "owner", currentUserId: "u-other")
        #expect(!ownerOnUnknown.canEditServerRole)
    }

    @Test func memberCreatorVsNonCreator() {
        let agent = makeAgent(creatorType: "user", creatorId: "u-creator")

        let creator = AgentAdvancedPermissions.resolve(agent: agent, role: "member", currentUserId: "u-creator")
        #expect(creator.isManagerOrCreator)
        #expect(!creator.isServerAdmin)
        #expect(creator.canViewPrivateSurfaces)
        #expect(creator.canEditProfile)
        #expect(creator.canEditRuntime)
        #expect(!creator.canEditServerRole)
        #expect(creator.canRestartOrResetSession)
        #expect(creator.canFullReset)
        #expect(creator.canArchive)
        #expect(creator.canManageAppAccess)
        #expect(creator.canManageBuiltinScopes)
        #expect(creator.canInterruptSubagent)

        let nonCreator = AgentAdvancedPermissions.resolve(agent: agent, role: "member", currentUserId: "u-someone-else")
        #expect(!nonCreator.isManagerOrCreator)
        #expect(!nonCreator.isServerAdmin)
        #expect(!nonCreator.canViewPrivateSurfaces)
        #expect(!nonCreator.canEditProfile)
        #expect(!nonCreator.canEditRuntime)
        #expect(!nonCreator.canEditServerRole)
        #expect(nonCreator.canRestartOrResetSession)
        #expect(!nonCreator.canFullReset)
        #expect(!nonCreator.canArchive)
        #expect(!nonCreator.canManageAppAccess)
        #expect(!nonCreator.canManageBuiltinScopes)
        #expect(nonCreator.canInterruptSubagent)
    }

    @Test func guestIsDeniedAllPrivilegesEvenWhenCreator() {
        let agent = makeAgent(creatorType: "user", creatorId: "u-guest")
        let perms = AgentAdvancedPermissions.resolve(agent: agent, role: "guest", currentUserId: "u-guest")

        #expect(!perms.isManagerOrCreator)
        #expect(!perms.isServerAdmin)
        #expect(!perms.canViewPrivateSurfaces)
        #expect(!perms.canEditProfile)
        #expect(!perms.canEditRuntime)
        #expect(!perms.canEditServerRole)
        #expect(!perms.canRestartOrResetSession)
        #expect(!perms.canFullReset)
        #expect(!perms.canArchive)
        #expect(!perms.canManageAppAccess)
        #expect(!perms.canManageBuiltinScopes)
        #expect(!perms.canInterruptSubagent)
    }

    @Test func externalAgentBlocksRuntimeAndResetControls() {
        let agent = makeAgent(runtime: "external", external: true)
        let perms = AgentAdvancedPermissions.resolve(agent: agent, role: "owner", currentUserId: "u-1")

        #expect(perms.canViewPrivateSurfaces)
        #expect(perms.canEditProfile)
        #expect(!perms.canEditRuntime)
        #expect(perms.canEditServerRole)
        #expect(!perms.canRestartOrResetSession)
        #expect(!perms.canFullReset)
        #expect(perms.canArchive)
        #expect(perms.canManageAppAccess)
        #expect(perms.canManageBuiltinScopes)
        #expect(!perms.canInterruptSubagent)
    }

    @Test func appBotRestrictsProfileRoleAndArchive() {
        let byInstallId = makeAgent(managedByAppInstallId: "inst-1")
        #expect(byInstallId.isAppBot)
        let perms1 = AgentAdvancedPermissions.resolve(agent: byInstallId, role: "owner", currentUserId: "u-1")
        #expect(!perms1.canEditProfile)
        #expect(!perms1.canEditRuntime)
        #expect(!perms1.canEditServerRole)
        #expect(!perms1.canArchive)
        #expect(perms1.canViewPrivateSurfaces)
        #expect(perms1.canManageAppAccess)
        #expect(perms1.canManageBuiltinScopes)

        let byAppObject = makeAgent(managedByApp: AgentManagedByApp(clientId: "c1", name: "Linear"))
        #expect(byAppObject.isAppBot)
        let perms2 = AgentAdvancedPermissions.resolve(agent: byAppObject, role: "owner", currentUserId: "u-1")
        #expect(!perms2.canEditProfile)
        #expect(!perms2.canEditServerRole)
        #expect(!perms2.canArchive)
    }

    @Test func personalAssistantRestrictsProfileRuntimeAndRole() {
        let assistant = makeAgent(assistantOwnerUserId: "u-1")
        #expect(assistant.isPersonalAssistant)

        let perms = AgentAdvancedPermissions.resolve(agent: assistant, role: "owner", currentUserId: "u-1")
        #expect(!perms.canEditProfile)
        #expect(!perms.canEditRuntime)
        #expect(!perms.canEditServerRole)
        #expect(perms.canViewPrivateSurfaces)
        #expect(perms.canArchive)
        #expect(perms.canManageAppAccess)
        #expect(perms.canManageBuiltinScopes)
    }

    @Test func archivedOrDeletedAgentDisablesAllMutations() {
        let deletedByTimestamp = makeAgent(deletedAt: "2026-10-01T00:00:00Z")
        let deletedByStatus = makeAgent(status: "deleted")

        for archived in [deletedByTimestamp, deletedByStatus] {
            let perms = AgentAdvancedPermissions.resolve(agent: archived, role: "owner", currentUserId: "u-1")
            #expect(perms.isManagerOrCreator)
            #expect(perms.canViewPrivateSurfaces)
            #expect(!perms.canEditProfile)
            #expect(!perms.canEditRuntime)
            #expect(!perms.canEditServerRole)
            #expect(!perms.canRestartOrResetSession)
            #expect(!perms.canFullReset)
            #expect(!perms.canArchive)
            #expect(!perms.canManageAppAccess)
            #expect(!perms.canManageBuiltinScopes)
            #expect(!perms.canInterruptSubagent)
        }
    }

    @Test func subagentSupportAndSectionVisibilityByRuntime() {
        for runtime in ["codex", "claude", "kimi-sdk", "qoder"] {
            let agent = makeAgent(runtime: runtime)
            let perms = AgentAdvancedPermissions.resolve(agent: agent, role: "member", currentUserId: "u-other")
            #expect(perms.canInterruptSubagent)
            #expect(AgentAdvancedPermissions.showsSubagentsSection(agent: agent, subagentCount: 0))
        }

        // qwen shows sub-agents section but does not support interrupt.
        let qwen = makeAgent(runtime: "qwen")
        #expect(AgentAdvancedPermissions.showsSubagentsSection(agent: qwen, subagentCount: 0))
        #expect(!AgentAdvancedPermissions.resolve(agent: qwen, role: "owner", currentUserId: "u-1").canInterruptSubagent)

        // Unsupported runtime hides section when empty, shows when count > 0.
        let gemini = makeAgent(runtime: "gemini")
        #expect(!AgentAdvancedPermissions.showsSubagentsSection(agent: gemini, subagentCount: 0))
        #expect(AgentAdvancedPermissions.showsSubagentsSection(agent: gemini, subagentCount: 1))
        #expect(!AgentAdvancedPermissions.resolve(agent: gemini, role: "owner", currentUserId: "u-1").canInterruptSubagent)
    }

    @Test func canDeleteArchivedWorkspaceChecksRoleStateAndAppBot() {
        let agent = makeAgent(deletedAt: "2026-10-01T00:00:00Z", creatorType: "user", creatorId: "u-creator")
        let onComputer = AgentArchiveDetail(agentId: "a1", workspaceState: .onComputer)
        let deleted = AgentArchiveDetail(agentId: "a1", workspaceState: .deleted)
        let deleting = AgentArchiveDetail(agentId: "a1", workspaceState: .onComputer, pendingOp: "delete_workspace")

        #expect(AgentAdvancedPermissions.canDeleteArchivedWorkspace(detail: onComputer, role: "owner", agent: agent, currentUserId: "u-other"))
        #expect(AgentAdvancedPermissions.canDeleteArchivedWorkspace(detail: onComputer, role: "admin", agent: agent, currentUserId: "u-other"))
        #expect(AgentAdvancedPermissions.canDeleteArchivedWorkspace(detail: onComputer, role: "member", agent: agent, currentUserId: "u-creator"))
        #expect(!AgentAdvancedPermissions.canDeleteArchivedWorkspace(detail: onComputer, role: "member", agent: agent, currentUserId: "u-other"))
        #expect(!AgentAdvancedPermissions.canDeleteArchivedWorkspace(detail: onComputer, role: "guest", agent: agent, currentUserId: "u-creator"))

        #expect(!AgentAdvancedPermissions.canDeleteArchivedWorkspace(detail: nil, role: "owner", agent: agent, currentUserId: "u-1"))
        #expect(!AgentAdvancedPermissions.canDeleteArchivedWorkspace(detail: deleted, role: "owner", agent: agent, currentUserId: "u-1"))
        #expect(!AgentAdvancedPermissions.canDeleteArchivedWorkspace(detail: deleting, role: "owner", agent: agent, currentUserId: "u-1"))

        let appBot = makeAgent(deletedAt: "2026-10-01T00:00:00Z", managedByAppInstallId: "inst-1")
        #expect(!AgentAdvancedPermissions.canDeleteArchivedWorkspace(detail: onComputer, role: "owner", agent: appBot, currentUserId: "u-1"))
    }
}

// MARK: 2. Description UTF-16 Length Validator (§24.3 A2)

struct AgentBioValidationTests {
    @Test func exact300UTF16BoundaryAcceptedAnd301Rejected() {
        let atLimit = String(repeating: "a", count: 300)
        let overLimit = String(repeating: "a", count: 301)

        let ok = AgentBioValidation.evaluate(initial: nil, current: atLimit)
        #expect(ok.count == 300)
        #expect(ok.hasChanged)
        #expect(!ok.isLegacyOverLimit)
        #expect(!ok.blocksSave)
        #expect(ok.canSave)

        let bad = AgentBioValidation.evaluate(initial: nil, current: overLimit)
        #expect(bad.count == 301)
        #expect(bad.hasChanged)
        #expect(!bad.isLegacyOverLimit)
        #expect(bad.blocksSave)
        #expect(!bad.canSave)
    }

    @Test func emojiSurrogatePairsCountAsUTF16CodeUnits() {
        // Each rocket emoji "🚀" is U+1F680 -> 2 UTF-16 code units.
        #expect(AgentBioValidation.utf16Count("🚀") == 2)

        let exactly300 = String(repeating: "🚀", count: 150)
        let ok = AgentBioValidation.evaluate(initial: "", current: exactly300)
        #expect(ok.count == 300)
        #expect(!ok.blocksSave)
        #expect(ok.canSave)

        // 299 ASCII + 1 rocket = 300 Swift Characters, but 301 UTF-16 code units -> rejected.
        let oneOver = String(repeating: "a", count: 299) + "🚀"
        #expect(oneOver.count == 300)
        let rejected = AgentBioValidation.evaluate(initial: "", current: oneOver)
        #expect(rejected.count == 301)
        #expect(rejected.blocksSave)
        #expect(!rejected.canSave)

        // Multi-codepoint ZWJ family emoji counts full UTF-16 length (11 units).
        let family = "👨‍👩‍👧‍👦"
        #expect(AgentBioValidation.utf16Count(family) == family.utf16.count)
        let overWithZWJ = String(repeating: "x", count: 295) + family
        let zwjState = AgentBioValidation.evaluate(initial: nil, current: overWithZWJ)
        #expect(zwjState.count == 295 + family.utf16.count)
        #expect(zwjState.blocksSave)
    }

    @Test func legacyOverLimitUnchangedAllowedVsEditedRejected() {
        let legacy = String(repeating: "b", count: 340)

        // Unchanged legacy bio does not block save (other fields remain editable), though bio itself has no change.
        let unchanged = AgentBioValidation.evaluate(initial: legacy, current: legacy)
        #expect(unchanged.count == 340)
        #expect(unchanged.isLegacyOverLimit)
        #expect(!unchanged.hasChanged)
        #expect(!unchanged.blocksSave)
        #expect(!unchanged.canSave)

        // Line-ending / whitespace-only differences normalize to unchanged.
        let legacyCRLF = "  " + String(repeating: "b", count: 170) + "\r\n" + String(repeating: "b", count: 170) + " \r"
        let legacyLF = String(repeating: "b", count: 170) + "\n" + String(repeating: "b", count: 170)
        let normalizedSame = AgentBioValidation.evaluate(initial: legacyCRLF, current: legacyLF)
        #expect(normalizedSame.isLegacyOverLimit)
        #expect(!normalizedSame.hasChanged)
        #expect(!normalizedSame.blocksSave)

        // Editing a legacy bio while keeping it > 300 blocks save.
        let editedStillOver = String(repeating: "b", count: 320)
        let rejected = AgentBioValidation.evaluate(initial: legacy, current: editedStillOver)
        #expect(rejected.count == 320)
        #expect(!rejected.isLegacyOverLimit)
        #expect(rejected.hasChanged)
        #expect(rejected.blocksSave)
        #expect(!rejected.canSave)

        // Shortening a legacy bio to <= 300 allows save.
        let shortened = String(repeating: "b", count: 280)
        let fixed = AgentBioValidation.evaluate(initial: legacy, current: shortened)
        #expect(fixed.count == 280)
        #expect(!fixed.isLegacyOverLimit)
        #expect(fixed.hasChanged)
        #expect(!fixed.blocksSave)
        #expect(fixed.canSave)
    }

    @Test func normalizeTrimsAndConvertsLineEndingsAndClearingAllowsSave() {
        #expect(AgentBioValidation.normalize(nil) == "")
        #expect(AgentBioValidation.normalize("  a\r\nb\rc  \n") == "a\nb\nc")

        let cleared = AgentBioValidation.evaluate(initial: "Existing bio", current: "   \n  ")
        #expect(cleared.normalizedCurrent == "")
        #expect(cleared.count == 0)
        #expect(cleared.hasChanged)
        #expect(!cleared.blocksSave)
        #expect(cleared.canSave)
    }
}

// MARK: 2b. Edit profile draft (§24.3 A1′: name + description in one sheet)

struct AgentProfileDraftTests {
    private func body(_ draft: AgentProfileDraft) throws -> [String: JSONValue] {
        let patch = try #require(draft.patch)
        let data = try JSONEncoder().encode(patch)
        return try #require(JSONValue.parse(data)?.objectValue)
    }

    private let bio = "Reviews code and triages builds."

    @Test func untouchedDraftCannotSaveAndSendsNothing() {
        let draft = AgentProfileDraft(name: "Codex", description: bio)
        #expect(!draft.isDirty)
        #expect(!draft.canSave)
        #expect(draft.patch == nil)
        #expect(draft.descriptionNote == .hint)
        #expect(draft.counterTone == .normal)
    }

    @Test func whitespaceOnlyEditsAreNotChanges() {
        var draft = AgentProfileDraft(name: "Codex", description: bio)
        draft.name = "  Codex \n"
        draft.description = "\n" + bio + "  "
        #expect(!draft.nameChanged)
        #expect(!draft.descriptionChanged)
        #expect(!draft.canSave)
    }

    @Test func nameOnlyChangeOmitsDescription() throws {
        var draft = AgentProfileDraft(name: "Codex", description: bio)
        draft.name = "  Codex Review "
        #expect(draft.canSave)
        #expect(draft.patch?.description == .omit)
        let obj = try body(draft)
        #expect(obj["name"] == .string("Codex Review"))
        #expect(obj["displayName"] == .string("Codex Review"))
        #expect(!obj.keys.contains("description"))
    }

    @Test func descriptionOnlyChangeOmitsName() throws {
        var draft = AgentProfileDraft(name: "Codex", description: bio)
        draft.description = "  New role.\r\nSecond line. "
        #expect(draft.canSave)
        let obj = try body(draft)
        #expect(obj["description"] == .string("New role.\nSecond line."))
        #expect(!obj.keys.contains("name"))
        #expect(!obj.keys.contains("displayName"))
    }

    @Test func bothChangedSendsBoth() throws {
        var draft = AgentProfileDraft(name: "Codex", description: bio)
        draft.name = "Codex Review"
        draft.description = "New role."
        let obj = try body(draft)
        #expect(obj["name"] == .string("Codex Review"))
        #expect(obj["displayName"] == .string("Codex Review"))
        #expect(obj["description"] == .string("New role."))
    }

    @Test func clearedDescriptionSendsNull() throws {
        var draft = AgentProfileDraft(name: "Codex", description: bio)
        draft.description = "   \n "
        #expect(draft.canSave)
        #expect(draft.patch?.description == .null)
        let obj = try body(draft)
        #expect(obj.keys.contains("description"))
        #expect(obj["description"] == .null)
        #expect(!obj.keys.contains("name"))
    }

    @Test func addingDescriptionToEmptyAgentSendsValue() {
        var draft = AgentProfileDraft(name: "Codex", description: nil)
        #expect(!draft.canSave)
        draft.description = "Hello"
        #expect(draft.patch?.description == .value("Hello"))
    }

    @Test func emptyNameBlocksSaveEvenWithOtherChanges() {
        var draft = AgentProfileDraft(name: "Codex", description: bio)
        draft.name = "   "
        #expect(draft.nameIsEmpty)
        #expect(draft.isDirty)
        #expect(!draft.canSave)
        draft.description = "Changed"
        #expect(!draft.canSave)
        draft.name = "Codex"
        #expect(draft.canSave)
    }

    @Test func legacyOverLimitUntouchedAllowsNameOnlySave() throws {
        let legacy = String(repeating: "长", count: 406)
        var draft = AgentProfileDraft(name: "Codex", description: legacy)
        #expect(draft.descriptionNote == .legacyOverLimit)
        #expect(draft.counterTone == .warning)
        #expect(!draft.descriptionTooLong)
        #expect(!draft.canSave)
        draft.name = "Codex Review"
        #expect(draft.canSave)
        #expect(draft.patch?.description == .omit)
        let obj = try body(draft)
        #expect(!obj.keys.contains("description"))
    }

    @Test func legacyOverLimitEditedStillOverBlocksSaveUntilFixedOrReverted() {
        let legacy = String(repeating: "长", count: 406)
        var draft = AgentProfileDraft(name: "Codex", description: legacy)
        draft.name = "Codex Review"
        draft.description = legacy + "改"
        #expect(draft.descriptionTooLong)
        #expect(draft.descriptionNote == .tooLong)
        #expect(draft.counterTone == .danger)
        #expect(!draft.canSave)

        draft.description = String(repeating: "短", count: 300)
        #expect(!draft.descriptionTooLong)
        #expect(draft.counterTone == .warning)
        #expect(draft.canSave)
        #expect(draft.patch?.description == .value(String(repeating: "短", count: 300)))

        draft.description = legacy
        #expect(draft.descriptionNote == .legacyOverLimit)
        #expect(draft.canSave)
        #expect(draft.patch?.description == .omit)
    }

    @Test func counterToneThresholds() {
        var draft = AgentProfileDraft(name: "Codex", description: nil)
        draft.description = String(repeating: "a", count: 269)
        #expect(draft.counterTone == .normal)
        draft.description = String(repeating: "a", count: 270)
        #expect(draft.counterTone == .warning)
        draft.description = String(repeating: "a", count: 300)
        #expect(draft.counterTone == .warning)
        #expect(draft.canSave)
        draft.description = String(repeating: "a", count: 301)
        #expect(draft.counterTone == .danger)
        #expect(!draft.canSave)
    }

    @Test func saveFailureClassification() {
        #expect(AgentProfileSaveFailure.classify(status: 403, code: nil, sentence: "No") == .forbidden)
        #expect(AgentProfileSaveFailure.classify(status: 400, code: "agent_name_invalid", sentence: "Bad name") == .name("Bad name"))
        #expect(AgentProfileSaveFailure.classify(status: 400, code: "description_too_long", sentence: "Too long") == .description("Too long"))
        #expect(AgentProfileSaveFailure.classify(status: 400, code: "agent_name_invalid", sentence: nil) == .other)
        #expect(AgentProfileSaveFailure.classify(status: 500, code: "name", sentence: "x") == .other)
        #expect(AgentProfileSaveFailure.classify(status: nil, code: nil, sentence: nil) == .other)
    }
}

// MARK: 3. Runtime Form v3 Decoding, Patch Encoding & Stale Schema (§24.3)

struct AgentRuntimeFormEditTests {
    private let sampleEditFormJSON = """
    {
      "protocolVersion": 3,
      "runtimeId": "claude",
      "schemaVersion": "3.1",
      "revision": "rev-42",
      "requiredClientCapabilities": ["conditional_visibility", "dependent_select"],
      "dataSchema": {
        "type": "object",
        "required": ["provider", "model"],
        "properties": {
          "provider": { "type": "string", "title": "Provider", "x-optionSource": "providers" },
          "model": { "type": "string", "title": "Model", "x-optionSource": "models" },
          "apiKey": { "type": "string", "title": "API Key", "writeOnly": true },
          "envVars": { "type": "object", "title": "Env", "additionalProperties": { "type": "string" } }
        }
      },
      "uiSchema": {
        "order": ["provider", "model", "apiKey", "envVars"],
        "rules": [
          {
            "effect": "SHOW",
            "scope": "/apiKey",
            "condition": { "scope": "/provider", "schema": { "const": "custom" } }
          }
        ],
        "layout": {
          "basic": ["/provider", "/model", "/apiKey"],
          "advanced": ["/envVars"]
        }
      },
      "optionSources": {
        "providers": { "kind": "select" },
        "models": { "kind": "dependent_select", "dependsOn": "/provider" }
      },
      "values": {
        "provider": "anthropic",
        "model": "claude-sonnet-4",
        "envVars": { "LOG_LEVEL": "info" }
      },
      "writeOnlyKeepRequiresUnchanged": {
        "/apiKey": ["/provider", "/apiUrl"]
      }
    }
    """

    @Test func decodesAgentEditRuntimeFormValuesSectionsAndWriteOnlyConstraints() throws {
        let form = try JSONDecoder().decode(AgentEditRuntimeForm.self, from: Data(sampleEditFormJSON.utf8))

        #expect(form.definition.protocolVersion == 3)
        #expect(form.definition.runtimeId == "claude")
        #expect(form.definition.schemaVersion == "3.1")
        #expect(form.definition.revision == "rev-42")
        #expect(form.definition.dataSchema.properties.count == 4)
        #expect(form.definition.uiSchema.layout?.advanced == ["/envVars"])
        #expect(form.definition.optionSources["models"]?.dependsOn == "/provider")
        #expect(form.values["provider"] == .string("anthropic"))
        #expect(form.values["model"] == .string("claude-sonnet-4"))
        #expect(form.values["envVars"] == .object(["LOG_LEVEL": .string("info")]))
        #expect(form.writeOnlyKeepRequiresUnchanged["/apiKey"] == ["/provider", "/apiUrl"])
    }

    @Test func runtimeFormDirtyTrackingCascadeAndSubmissionValues() throws {
        let form = try JSONDecoder().decode(AgentEditRuntimeForm.self, from: Data(sampleEditFormJSON.utf8))
        let sources: [String: RuntimeFormOptionSource] = [
            "providers": RuntimeFormOptionSource(
                sourceId: "providers",
                kind: "select",
                options: [
                    RuntimeFormOptionChoice(value: "anthropic", label: "Anthropic"),
                    RuntimeFormOptionChoice(value: "custom", label: "Custom"),
                ],
                defaultValue: "anthropic"
            ),
            "models": RuntimeFormOptionSource(
                sourceId: "models",
                kind: "dependent_select",
                optionsByValue: [
                    "anthropic": [RuntimeFormOptionChoice(value: "claude-sonnet-4", label: "Sonnet 4")],
                    "custom": [RuntimeFormOptionChoice(value: "custom-pro", label: "Custom Pro")],
                ],
                defaultValueByValue: [
                    "anthropic": "claude-sonnet-4",
                    "custom": "custom-pro",
                ]
            ),
        ]

        let initial = form.values
        var draft = initial
        #expect(draft == initial)
        #expect(!RuntimeFormEngine.isVisible(fieldKey: "apiKey", definition: form.definition, values: draft))

        // Switching provider to "custom" cascades model to "custom-pro" and reveals apiKey.
        draft = RuntimeFormEngine.applyChange(
            fieldKey: "provider",
            newValue: .string("custom"),
            values: draft,
            definition: form.definition,
            optionSources: sources
        )
        #expect(draft != initial)
        #expect(draft["model"] == .string("custom-pro"))
        #expect(RuntimeFormEngine.isVisible(fieldKey: "apiKey", definition: form.definition, values: draft))

        draft["apiKey"] = .string("sk-secret")
        draft["envVars"] = .object(["": .string("drop"), "FOO": .string("bar")])
        let submitted = RuntimeFormEngine.submissionValues(definition: form.definition, values: draft)
        #expect(submitted["provider"] == .string("custom"))
        #expect(submitted["model"] == .string("custom-pro"))
        #expect(submitted["apiKey"] == .string("sk-secret"))
        #expect(submitted["envVars"] == .object(["FOO": .string("bar")]))

        // Switching back hides apiKey so submissionValues omits it.
        let reverted = RuntimeFormEngine.applyChange(
            fieldKey: "provider",
            newValue: .string("anthropic"),
            values: draft,
            definition: form.definition,
            optionSources: sources
        )
        let revertedSubmitted = RuntimeFormEngine.submissionValues(definition: form.definition, values: reverted)
        #expect(revertedSubmitted["apiKey"] == nil)
        #expect(revertedSubmitted["model"] == .string("claude-sonnet-4"))
    }

    @Test func encodesAgentPatchRequestWithTriStatePatchValues() throws {
        let req = AgentPatchRequest(
            name: "swift-fox",
            displayName: "Swift Fox",
            description: .null,
            avatarUrl: .omit,
            serverRole: .value("admin"),
            restartMode: .session,
            formValues: ["model": .string("claude-sonnet-4")]
        )
        let data = try JSONEncoder().encode(req)
        let obj = try #require(JSONValue.parse(data)?.objectValue)

        #expect(obj["name"] == .string("swift-fox"))
        #expect(obj["displayName"] == .string("Swift Fox"))
        #expect(obj["description"] == .null)
        #expect(obj.keys.contains("description"))
        #expect(!obj.keys.contains("avatarUrl"))
        #expect(obj["serverRole"] == .string("admin"))
        #expect(obj["restartMode"] == .string("session"))
        #expect(obj["formValues"] == .object(["model": .string("claude-sonnet-4")]))
    }

    @Test func decodesAgentPatchResponseConfigApplyAndWarnings() throws {
        let json = """
        {
          "id": "a1",
          "name": "fox",
          "displayName": "Fox",
          "configApply": "when_idle",
          "configApplyNewSession": true,
          "warnings": [
            {
              "code": "mcp_unreadable",
              "url": "https://example.invalid/mcp",
              "server": { "id": "srv-9", "name": "Build MCP" },
              "unreadable": ["secret.env", "token.json"]
            }
          ]
        }
        """
        let resp = try JSONDecoder().decode(AgentPatchResponse.self, from: Data(json.utf8))
        #expect(resp.agent.id == "a1")
        #expect(resp.agent.visibleName == "Fox")
        #expect(resp.configApply == .whenIdle)
        #expect(resp.configApplyNewSession)
        #expect(resp.warnings.count == 1)
        #expect(resp.warnings[0].code == "mcp_unreadable")
        #expect(resp.warnings[0].url == "https://example.invalid/mcp")
        #expect(resp.warnings[0].serverId == "srv-9")
        #expect(resp.warnings[0].serverName == "Build MCP")
        #expect(resp.warnings[0].unreadable == ["secret.env", "token.json"])

        #expect(AgentConfigApply(wire: "APPLIED") == .applied)
        #expect(AgentConfigApply(wire: "restarted") == .restarted)
        #expect(AgentConfigApply(wire: "saved") == .saved)
        #expect(AgentConfigApply(wire: "  ") == nil)
        #expect(AgentConfigApply(wire: "unknown_mode") == nil)
    }

    @Test func staleSchema409DetectionMatchesAllSixCodesAndRejectsOthers() {
        let expectedCodes = [
            "form_definition_ref_required",
            "stale_form_schema",
            "unsupported_form_protocol",
            "unknown_form_runtime",
            "unknown_form_ref_field",
            "form_revision_stale",
        ]
        #expect(AgentEditFeedback.staleRuntimeFormCodes == Set(expectedCodes))

        for code in expectedCodes {
            let err = APIError.http(
                status: 409,
                body: ServerErrorBody(error: "Schema changed", code: code.uppercased()),
                traceId: "t-409"
            )
            #expect(AgentEditFeedback.isStaleFormSchemaError(err))
        }

        // 409 carrying stale code inside issues array.
        let issueErr = APIError.http(
            status: 409,
            body: ServerErrorBody(
                error: "Conflict",
                code: "conflict",
                issues: [ServerErrorIssue(code: "form_revision_stale", pointer: "/formDefinitionRef")]
            ),
            traceId: "t-issue"
        )
        #expect(AgentEditFeedback.isStaleFormSchemaError(issueErr))

        // Non-stale errors return false.
        let validationErr = APIError.http(status: 400, body: ServerErrorBody(code: "validation_error"), traceId: nil)
        #expect(!AgentEditFeedback.isStaleFormSchemaError(validationErr))
        #expect(!AgentEditFeedback.isStaleFormSchemaError(URLError(.timedOut)))
    }

    @Test func configApplyToastsProduceExpectedTitlesSubtitlesAndDurations() {
        let applied = AgentEditFeedback.configApplyToast(configApply: .applied, newSession: false)
        #expect(applied.title == L10n.t("ios_agent_edit_runtime_toast_applied", "Applied"))
        #expect(applied.subtitle == nil)
        #expect(applied.duration == .seconds(3))

        let restarted = AgentEditFeedback.configApplyToast(configApply: .restarted, newSession: false)
        #expect(restarted.title == applied.title)

        let saved = AgentEditFeedback.configApplyToast(configApply: .saved, newSession: false)
        #expect(saved.title == L10n.t("ios_agent_edit_runtime_toast_saved", "Saved"))
        #expect(saved.subtitle == nil)
        #expect(saved.duration == .seconds(3))

        let whenIdle = AgentEditFeedback.configApplyToast(configApply: .whenIdle, newSession: false)
        let whenIdleNewSession = AgentEditFeedback.configApplyToast(configApply: .whenIdle, newSession: true)
        #expect(whenIdle.title == saved.title)
        #expect(whenIdle.duration == .seconds(4.5))
        #expect(whenIdleNewSession.duration == .seconds(4.5))
        #expect(whenIdle.subtitle != nil)
        #expect(whenIdleNewSession.subtitle != nil)
        #expect(whenIdle.subtitle != whenIdleNewSession.subtitle)
    }
}

// MARK: 4. Agents List Grouping & hideHumansFromMembers Fallback (§24.1 D1)

struct AgentListGroupingTests {
    private func makeItem(
        id: String,
        name: String,
        displayName: String? = nil,
        state: AgentState = .online,
        busySince: Date? = nil,
        creatorType: String? = nil,
        creatorId: String? = nil,
        machineId: String? = nil,
        computerName: String? = nil,
        external: Bool? = nil,
        executionMode: String? = nil
    ) -> AgentListItem {
        let profile = AgentProfile(
            id: id,
            name: name,
            displayName: displayName,
            machineId: machineId,
            computerName: computerName,
            creatorType: creatorType,
            creatorId: creatorId,
            external: external,
            executionMode: executionMode
        )
        return AgentListItem(agent: profile, machine: nil, state: state, busySince: busySince)
    }

    @Test func availableModesRespectHideHumansFromMembersByRole() {
        // Hidden for member, guest, nil when hideHumansFromMembers == true.
        #expect(AgentListGrouping.availableModes(hideHumansFromMembers: true, serverRole: "member") == [.status, .computer, .none])
        #expect(AgentListGrouping.availableModes(hideHumansFromMembers: true, serverRole: "guest") == [.status, .computer, .none])
        #expect(AgentListGrouping.availableModes(hideHumansFromMembers: true, serverRole: nil) == [.status, .computer, .none])

        // Always visible for owner & admin.
        #expect(AgentListGrouping.availableModes(hideHumansFromMembers: true, serverRole: "owner") == [.status, .creator, .computer, .none])
        #expect(AgentListGrouping.availableModes(hideHumansFromMembers: true, serverRole: " Admin ") == [.status, .creator, .computer, .none])

        // Visible for everyone when hideHumansFromMembers == false.
        #expect(AgentListGrouping.availableModes(hideHumansFromMembers: false, serverRole: "member") == [.status, .creator, .computer, .none])
        #expect(AgentListGrouping.availableModes(hideHumansFromMembers: false, serverRole: "guest") == [.status, .creator, .computer, .none])
    }

    @Test func effectiveModeFallsBackFromCreatorToComputerWhenDisallowed() {
        #expect(AgentListGrouping.effectiveMode(stored: .creator, hideHumansFromMembers: true, serverRole: "member") == .computer)
        #expect(AgentListGrouping.effectiveMode(stored: .creator, hideHumansFromMembers: true, serverRole: "guest") == .computer)
        #expect(AgentListGrouping.effectiveMode(stored: .creator, hideHumansFromMembers: true, serverRole: "owner") == .creator)
        #expect(AgentListGrouping.effectiveMode(stored: .creator, hideHumansFromMembers: true, serverRole: "admin") == .creator)
        #expect(AgentListGrouping.effectiveMode(stored: .creator, hideHumansFromMembers: false, serverRole: "member") == .creator)
        #expect(AgentListGrouping.effectiveMode(stored: .status, hideHumansFromMembers: true, serverRole: "member") == .status)
        #expect(AgentListGrouping.effectiveMode(stored: .none, hideHumansFromMembers: true, serverRole: "member") == .none)
    }

    @Test func statusGroupingOrdersWorkingOnlineOfflineAndExcludesRemoved() {
        let t1 = Date(timeIntervalSince1970: 1_000)
        let t2 = Date(timeIntervalSince1970: 2_000)
        let items = [
            makeItem(id: "a-off", name: "zeta", state: .offline),
            makeItem(id: "a-err", name: "beta", state: .error),
            makeItem(id: "a-on2", name: "charlie", state: .online),
            makeItem(id: "a-on1", name: "alpha", state: .online),
            makeItem(id: "a-w1", name: "work-old", state: .working, busySince: t1),
            makeItem(id: "a-w2", name: "work-new", state: .working, busySince: t2),
            makeItem(id: "a-del", name: "removed-bot", state: .removed),
        ]

        let sections = AgentListGrouping.sections(
            items: items,
            mode: .status,
            currentUserId: "u-me",
            machines: [],
            creatorName: { _ in nil }
        )

        #expect(sections.map(\.id) == ["status:working", "status:online", "status:offline"])
        #expect(sections[0].items.map(\.id) == ["a-w2", "a-w1"])
        #expect(sections[1].items.map(\.id) == ["a-on1", "a-on2"])
        #expect(sections[2].items.map(\.id) == ["a-err", "a-off"])
    }

    @Test func creatorGroupingOrdersSelfThenHumansAndAgentCreatorsAZThenUnknown() {
        let items = [
            makeItem(id: "u-unk", name: "orphan", creatorType: nil, creatorId: nil),
            makeItem(id: "a-bob", name: "bot-b", creatorType: "user", creatorId: "u-bob"),
            makeItem(id: "a-agt", name: "child-bot", creatorType: "agent", creatorId: "ag-lead"),
            makeItem(id: "a-me2", name: "zulu", creatorType: "user", creatorId: "u-me"),
            makeItem(id: "a-me1", name: "alpha", creatorType: "user", creatorId: "u-me"),
            makeItem(id: "a-del", name: "gone", state: .removed, creatorType: "user", creatorId: "u-me"),
        ]
        let names: [String: String] = [
            "u-me": "Maya",
            "u-bob": "Bob",
            "ag-lead": "Architect",
        ]

        let sections = AgentListGrouping.sections(
            items: items,
            mode: .creator,
            currentUserId: "u-me",
            machines: [],
            creatorName: { agent in agent.creatorId.flatMap { names[$0] } }
        )

        #expect(sections.map(\.id) == ["creator:you", "creator:agent:ag-lead", "creator:user:u-bob", "creator:unknown"])
        #expect(sections[0].title == L10n.f("ios_agents_creator_you", "%1$@ (you)", "Maya"))
        #expect(sections[0].items.map(\.id) == ["a-me1", "a-me2"])
        #expect(!sections[0].isCreatorAgent)

        #expect(sections[1].title == "Architect")
        #expect(sections[1].isCreatorAgent)
        #expect(sections[1].items.map(\.id) == ["a-agt"])

        #expect(sections[2].title == "Bob")
        #expect(!sections[2].isCreatorAgent)
        #expect(sections[2].items.map(\.id) == ["a-bob"])

        #expect(sections[3].title == L10n.t("ios_agents_creator_unknown", "Unknown creator"))
        #expect(sections[3].items.map(\.id) == ["u-unk"])
    }

    @Test func computerGroupingOrdersKnownMachinesUnknownMachinesAndExternalCloud() {
        let machines = [
            AgentMachine(id: "m-on", name: "Mac Studio", status: "online"),
            AgentMachine(id: "m-off", name: "Linux Box", status: "offline"),
            AgentMachine(id: "m-empty", name: "Unused Box", status: "online"),
        ]
        let items = [
            makeItem(id: "a-ext", name: "z-ext", external: true),
            makeItem(id: "a-cloud", name: "a-cloud", executionMode: "cloud"),
            makeItem(id: "a-unassigned", name: "m-unassigned", machineId: nil),
            makeItem(id: "a-off", name: "off-bot", machineId: "m-off"),
            makeItem(id: "a-on2", name: "beta", machineId: "m-on"),
            makeItem(id: "a-on1", name: "alpha", machineId: "m-on"),
            makeItem(id: "a-ghost", name: "ghost-bot", machineId: "m-stale", computerName: "Old Laptop"),
        ]

        let sections = AgentListGrouping.sections(
            items: items,
            mode: .computer,
            currentUserId: "u-me",
            machines: machines,
            creatorName: { _ in nil }
        )

        #expect(sections.map(\.id) == ["computer:m-on", "computer:m-off", "computer:m-stale", "computer:external-cloud"])
        #expect(sections[0].title == "Mac Studio")
        #expect(sections[0].isComputerOnline == true)
        #expect(sections[0].items.map(\.id) == ["a-on1", "a-on2"])

        #expect(sections[1].title == "Linux Box")
        #expect(sections[1].isComputerOnline == false)
        #expect(sections[1].items.map(\.id) == ["a-off"])

        #expect(sections[2].title == "Old Laptop")
        #expect(sections[2].isComputerOnline == false)
        #expect(sections[2].items.map(\.id) == ["a-ghost"])

        #expect(sections[3].title == L10n.t("ios_agents_computer_external_cloud", "External & cloud"))
        #expect(sections[3].isComputerOnline == nil)
        #expect(sections[3].items.map(\.id) == ["a-cloud", "a-unassigned", "a-ext"])
    }

    @Test func noneGroupingReturnsSingleHeaderlessAZSectionOrEmpty() {
        let items = [
            makeItem(id: "a3", name: "charlie"),
            makeItem(id: "a1", name: "alpha", displayName: "Alpha"),
            makeItem(id: "a2", name: "bravo"),
            makeItem(id: "a4", name: "removed", state: .removed),
        ]

        let sections = AgentListGrouping.sections(
            items: items,
            mode: .none,
            currentUserId: "u-me",
            machines: [],
            creatorName: { _ in nil }
        )
        #expect(sections.count == 1)
        #expect(sections[0].id == "all")
        #expect(sections[0].title == nil)
        #expect(sections[0].items.map(\.id) == ["a1", "a2", "a3"])

        let empty = AgentListGrouping.sections(
            items: [makeItem(id: "a4", name: "removed", state: .removed)],
            mode: .none,
            currentUserId: "u-me",
            machines: [],
            creatorName: { _ in nil }
        )
        #expect(empty.isEmpty)
    }

    @Test @MainActor func storePersistsGroupModeAndFallsBackWithoutMutatingStoredValue() {
        let suite = "raft.tests.agent-advanced.group.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let prefs = AppPreferences(defaults: defaults)
        let agentsStore = AgentsStore(api: nil, serverId: "srv-1", currentUserId: "u-1", preferences: prefs)
        let store = AgentAdvancedStore(
            api: nil,
            agentsStore: agentsStore,
            serverId: "srv-1",
            accountId: "acct-1",
            currentUserId: "u-1",
            preferences: prefs,
            defaults: defaults
        )

        #expect(store.storedGroupMode == .status)
        store.setGroupMode(.creator)
        #expect(store.storedGroupMode == .creator)
        #expect(store.effectiveGroupMode(hideHumansFromMembers: true, serverRole: "member") == .computer)
        // Stored preference stays `.creator` after fallback.
        #expect(store.storedGroupMode == .creator)
        #expect(store.effectiveGroupMode(hideHumansFromMembers: true, serverRole: "owner") == .creator)

        // New store instance restores persisted `.creator` for the same account.
        let reloaded = AgentAdvancedStore(
            api: nil,
            agentsStore: agentsStore,
            serverId: "srv-1",
            accountId: "acct-1",
            currentUserId: "u-1",
            preferences: prefs,
            defaults: defaults
        )
        #expect(reloaded.storedGroupMode == .creator)
    }
}

// MARK: 5. Built-in Scopes Catalog, State & Reset Payload (§24.5 C5)

struct AgentBuiltinScopesTests {
    @Test func catalogHas2Groups9CategoriesAnd14ScopesPartitionedCleanly() {
        let groups = AgentBuiltinScopeKey.Group.allCases
        let categories = AgentBuiltinScopeKey.Category.allCases
        let scopes = AgentBuiltinScopeKey.allCases

        #expect(groups == [.notifications, .cli])
        #expect(groups.count == 2)
        #expect(categories.count == 9)
        #expect(scopes.count == 14)

        let groupedCategories = groups.flatMap(\.categories)
        #expect(groupedCategories == categories)
        #expect(AgentBuiltinScopeKey.Group.notifications.categories == [.inbox])
        #expect(AgentBuiltinScopeKey.Group.cli.categories.count == 8)

        let categorizedScopes = categories.flatMap(\.keys)
        #expect(categorizedScopes.count == 14)
        #expect(Set(categorizedScopes) == Set(scopes))

        for category in categories {
            for key in category.keys {
                #expect(key.category == category)
                #expect(!key.actionTitle.isEmpty)
                #expect(!key.accessibilityLabel.isEmpty)
            }
        }
    }

    @Test func scopesStateDecodesDefaultVsCustomAndComputesEnabledCount() throws {
        // Default mode with empty granted => all 14 enabled.
        let defaultEmptyJSON = #"{"agentId":"a1","granted":[],"mode":"default","revision":1}"#
        let defaultEmpty = try JSONDecoder().decode(AgentBuiltinScopesState.self, from: Data(defaultEmptyJSON.utf8))
        #expect(!defaultEmpty.isCustom)
        #expect(defaultEmpty.mode == .default)
        #expect(defaultEmpty.enabledCount == 14)
        #expect(defaultEmpty.effectiveSet.count == 14)
        #expect(defaultEmpty.revision == 1)

        // Custom mode with subset + unknown scope => counts only recognized keys.
        let customJSON = """
        {
          "agentId": "a1",
          "granted": ["inbox:receive", "message:read", "message:send", "future:unknown"],
          "mode": "custom",
          "revision": 7,
          "updatedAt": "2026-11-01T12:00:00Z"
        }
        """
        let custom = try JSONDecoder().decode(AgentBuiltinScopesState.self, from: Data(customJSON.utf8))
        #expect(custom.isCustom)
        #expect(custom.mode == .custom)
        #expect(custom.enabledCount == 3)
        #expect(custom.effectiveSet == ["inbox:receive", "message:read", "message:send"])
        #expect(custom.revision == 7)

        // Custom mode with empty granted => 0 enabled (differs from default mode).
        let customEmpty = AgentBuiltinScopesState(agentId: "a1", granted: [], mode: .custom, revision: 8)
        #expect(customEmpty.isCustom)
        #expect(customEmpty.enabledCount == 0)
        #expect(customEmpty.effectiveSet.isEmpty)
    }

    @Test func scopesDraftTracksDirtyDiscardApplyAndCanonicalOrder() {
        let initial = AgentBuiltinScopesState(
            agentId: "a1",
            granted: ["message:send", "inbox:receive"],
            mode: .custom,
            revision: 2
        )
        var draft = AgentBuiltinScopesDraft(serverState: initial)

        #expect(!draft.isDirty)
        #expect(draft.enabledCount == 2)
        #expect(draft.sortedPayloadScopes == ["inbox:receive", "message:send"])

        draft.toggle(.channelJoin, isOn: true)
        draft.toggle(.inboxReceive, isOn: false)
        #expect(draft.isDirty)
        #expect(draft.enabledCount == 2)
        #expect(draft.sortedPayloadScopes == ["channel:join", "message:send"])

        draft.discard()
        #expect(!draft.isDirty)
        #expect(draft.sortedPayloadScopes == ["inbox:receive", "message:send"])

        let resetState = AgentBuiltinScopesState(agentId: "a1", granted: [], mode: .default, revision: 3)
        draft.applyServerState(resetState)
        #expect(!draft.isDirty)
        #expect(draft.enabledCount == 14)
        #expect(draft.sortedPayloadScopes == AgentBuiltinScopeKey.allCases.map(\.rawValue))
    }

    @Test func resetAndUpdateScopesSendExpectedWirePayloads() async throws {
        let core = TestCore(session: sampleSession())
        core.server.on("PUT agents/a1/scopes") { req, _ in
            if req.json?["mode"]?.stringValue == "default" {
                return .json(200, #"{"agentId":"a1","granted":[],"mode":"default","revision":10}"#)
            }
            return .json(200, #"{"agentId":"a1","granted":["inbox:receive","task:read"],"mode":"custom","revision":9}"#)
        }

        let updated = try await core.api.updateAgentScopes(id: "a1", scopes: ["inbox:receive", "task:read"])
        #expect(updated.isCustom)
        #expect(updated.enabledCount == 2)

        let reset = try await core.api.resetAgentScopes(id: "a1")
        #expect(!reset.isCustom)
        #expect(reset.enabledCount == 14)

        let requests = core.server.requests("PUT agents/a1/scopes")
        #expect(requests.count == 2)
        #expect(requests[0].json?["scopes"] == .array([.string("inbox:receive"), .string("task:read")]))
        #expect(requests[1].json == .object(["mode": .string("default")]))
    }
}

// MARK: 6. App Access Models & Batch Revoke Partial-Failure State (§24.5 C0–C4)

struct AgentAppAccessAndRevokeTests {
    @Test func decodesAppAccessRowsBuildsSummaryAndGroupsActiveGrants() throws {
        let json = """
        [
          {
            "id": "req-1",
            "type": "pending",
            "clientId": "c-linear",
            "clientName": "Linear",
            "scopes": ["agent:event:write", "identity"],
            "remember": true,
            "createdAt": "2026-11-01T10:00:00Z"
          },
          {
            "id": "g-1",
            "type": "active",
            "clientId": "c-github",
            "clientName": "GitHub",
            "clientHomepageUrl": "https://github.com",
            "scopes": ["agent:read", "email"],
            "createdAt": "2026-10-01T10:00:00Z"
          },
          {
            "id": "g-2",
            "type": "active",
            "clientId": "c-github",
            "clientName": "GitHub",
            "scopes": ["email", "agent:notification:write"],
            "createdAt": "2026-10-02T10:00:00Z"
          },
          {
            "id": "g-revoked",
            "type": "active",
            "clientId": "c-old",
            "clientName": "Old App",
            "scopes": ["agent:read"],
            "revokedAt": "2026-10-05T00:00:00Z"
          }
        ]
        """
        let rows = try JSONDecoder().decode([AgentAppAccessRow].self, from: Data(json.utf8))
        #expect(rows.count == 4)
        #expect(rows[0].isPending)
        #expect(!rows[0].isActiveGrant)
        #expect(rows[1].isActiveGrant)
        #expect(!rows[3].isActiveGrant)

        let summary = AgentAppAccessSummary.make(from: rows)
        #expect(summary.pendingCount == 1)
        #expect(summary.authorizedAppCount == 1)
        #expect(summary.firstPendingAppName == "Linear")

        let groups = AgentAppAccessLogic.activeGrantGroups(from: rows)
        #expect(groups.count == 1)
        #expect(groups[0].clientId == "c-github")
        #expect(groups[0].grants.map(\.id) == ["g-1", "g-2"])
        #expect(groups[0].scopes == ["agent:read", "email", "agent:notification:write"])
        #expect(groups[0].clientHomepageUrl == "https://github.com")
    }

    @Test func appScopeCapabilitiesDeduplicateAndFollowFixedDisplayOrder() {
        let caps = AgentAppScopeCapability.ordered([
            "custom:beta",
            "agent:action_request:write",
            "openid",
            "profile",
            "identity",
            "agent:read",
            "email",
            "custom:alpha",
            "custom:beta",
        ])

        #expect(caps == [
            .identity,
            .email,
            .agentRead,
            .actionWrite,
            .raw("custom:beta"),
            .raw("custom:alpha"),
        ])
        #expect(!AgentAppScopeCapability.identity.isRaw)
        #expect(AgentAppScopeCapability.raw("custom:beta").isRaw)
    }

    @Test func decodesGrantableAppsCreateResponseAndEventPageDetail() throws {
        let grantableJSON = #"{"clientId":"c-1","clientKey":"notion","name":"Notion","scopes":["agent:read"]}"#
        let app = try JSONDecoder().decode(AgentGrantableApp.self, from: Data(grantableJSON.utf8))
        #expect(app.id == "c-1")
        #expect(app.name == "Notion")
        #expect(app.scopes == ["agent:read"])

        let createJSON = #"{"grantId":"g-99","created":true,"scopes":["agent:read"]}"#
        let created = try JSONDecoder().decode(AgentGrantCreateResponse.self, from: Data(createJSON.utf8))
        #expect(created.grantId == "g-99")
        #expect(created.created)

        let pageJSON = """
        {
          "events": [
            {
              "id": "ev-1",
              "app": { "clientId": "c-1", "name": "Notion", "logoUrl": "https://example.invalid/logo.png" },
              "kind": "page.updated",
              "summary": "Spec updated",
              "status": "delivered",
              "createdAt": "2026-11-01T10:00:00Z",
              "payloadBytes": 256
            }
          ],
          "nextCursor": "cur-2"
        }
        """
        let page = try JSONDecoder().decode(AgentAppEventsPage.self, from: Data(pageJSON.utf8))
        #expect(page.events.count == 1)
        #expect(page.events[0].appClientId == "c-1")
        #expect(page.events[0].appName == "Notion")
        #expect(page.events[0].status == .delivered)
        #expect(page.events[0].payloadBytes == 256)
        #expect(page.nextCursor == "cur-2")

        let detailJSON = """
        {
          "id": "ev-1",
          "app": { "clientId": "c-1", "name": "Notion" },
          "kind": "page.updated",
          "summary": "Spec updated",
          "status": "queued",
          "payload": { "b": 2, "a": 1 }
        }
        """
        let detail = try JSONDecoder().decode(AgentAppEventDetail.self, from: Data(detailJSON.utf8))
        #expect(detail.summary.status == .queued)
        let pretty = try #require(detail.prettyPayload)
        #expect(pretty.contains("\"a\" : 1"))
        #expect(pretty.contains("\"b\" : 2"))
    }

    @Test func revokeOutcomeClassificationHandles404And403AndTransientErrors() {
        let gone = AgentRevokeGrantOutcome.classify(
            error: APIError.http(status: 404, body: ServerErrorBody(error: "Not found"), traceId: "tr-404")
        )
        #expect(gone == .gone)
        #expect(gone.isSettled)
        #expect(!gone.isRetryable)
        #expect(!gone.isForbidden)

        let refused = AgentRevokeGrantOutcome.classify(
            error: APIError.http(status: 403, body: ServerErrorBody(error: "Managed by org"), traceId: "tr-403")
        )
        #expect(refused == .refused(message: "Managed by org", traceId: "tr-403"))
        #expect(!refused.isSettled)
        #expect(!refused.isRetryable)
        #expect(refused.isForbidden)

        let failed = AgentRevokeGrantOutcome.classify(
            error: APIError.http(status: 500, body: ServerErrorBody(error: "Upstream timeout"), traceId: "tr-500")
        )
        #expect(failed == .failed(message: "Upstream timeout", traceId: "tr-500"))
        #expect(!failed.isSettled)
        #expect(failed.isRetryable)
        #expect(!failed.isForbidden)

        let netErr = AgentRevokeGrantOutcome.classify(error: URLError(.notConnectedToInternet))
        #expect(netErr.isRetryable)
        if case .failed(_, let trace) = netErr {
            #expect(trace == nil)
        } else {
            Issue.record("Expected .failed outcome for URLError")
        }
    }

    @Test func revokeBatchStateTracksPartialFailuresSkips403OnRetryAndClearsWhenResolved() {
        let g1 = AgentAppAccessRow(id: "g-1", type: .active, clientId: "c-1", clientName: "App")
        let g2 = AgentAppAccessRow(id: "g-2", type: .active, clientId: "c-1", clientName: "App")
        let g3 = AgentAppAccessRow(id: "g-3", type: .active, clientId: "c-1", clientName: "App")
        let g4 = AgentAppAccessRow(id: "g-4", type: .active, clientId: "c-1", clientName: "App")

        var batch = AgentRevokeBatchState()
        batch.applyPass(results: [
            (g1, .revoked),
            (g2, .gone),
            (g3, .refused(message: "No permission", traceId: "trace-403")),
            (g4, .failed(message: "Timeout", traceId: "trace-500")),
        ])

        // Settled grants (g1, g2) are cleared; g3 (403) and g4 (500) are retained with trace IDs.
        #expect(!batch.allSucceeded)
        #expect(batch.failures.map(\.id) == ["g-3", "g-4"])
        #expect(batch.failures[0].isForbidden)
        #expect(batch.failures[0].traceId == "trace-403")
        #expect(batch.failures[0].serverMessage == "No permission")
        #expect(batch.failures[1].isRetryable)
        #expect(batch.failures[1].traceId == "trace-500")

        // Retry only targets retryable grants (skips g3 403).
        #expect(batch.hasRetryableFailures)
        #expect(batch.retryableGrants.map(\.id) == ["g-4"])

        // Retry pass settles g4 -> g4 removed, prior 403 refusal g3 preserved.
        batch.applyPass(results: [(g4, .revoked)])
        #expect(!batch.allSucceeded)
        #expect(!batch.hasRetryableFailures)
        #expect(batch.failures.map(\.id) == ["g-3"])
        #expect(batch.failures[0].traceId == "trace-403")

        // Separate batch with only retryable failure clears completely on retry success.
        var retryOnly = AgentRevokeBatchState()
        retryOnly.applyPass(results: [
            (g1, .revoked),
            (g4, .failed(message: "503", traceId: "trace-503")),
        ])
        #expect(retryOnly.retryableGrants.map(\.id) == ["g-4"])

        retryOnly.applyPass(results: [(g4, .revoked)])
        #expect(retryOnly.allSucceeded)
        #expect(retryOnly.failures.isEmpty)
        #expect(!retryOnly.hasRetryableFailures)
    }
}

// MARK: 7. Sub-agent Lineage Builder (§24.6 D5)

struct AgentSubagentLineageTests {
    private func date(_ offset: TimeInterval) -> Date {
        Date(timeIntervalSince1970: 1_700_000_000 + offset)
    }

    @Test func groupsRunningBeforeEndedCountsStepsComputesDurationAndMapsCallIds() {
        let entries: [AgentLogEntry] = [
            // Spawn tool call for run 1 (with Codex prefix to strip)
            AgentLogEntry(
                id: "e-spawn-1",
                timestamp: date(0),
                kind: "tool_start",
                toolName: "spawnAgent",
                callId: "call-1",
                spawnTitle: AgentLogEntry.stripCodexSpawnPrefix("spawnAgent: Audit API routes")
            ),
            // Run 1 lifecycle started
            AgentLogEntry(
                id: "e-1-start",
                timestamp: date(1),
                kind: "status",
                subagent: AgentLogSubagentMeta(
                    parentToolUseId: "call-1",
                    subagentType: "Explore",
                    model: "claude-sonnet",
                    taskId: "task-1",
                    phase: "started"
                ),
                detailKind: "subagent_activity"
            ),
            // Run 1 tool calls (2 steps)
            AgentLogEntry(
                id: "e-1-t1",
                timestamp: date(5),
                kind: "tool_start",
                toolName: "Read",
                subagent: AgentLogSubagentMeta(parentToolUseId: "call-1", taskId: "task-1")
            ),
            AgentLogEntry(
                id: "e-1-hold",
                timestamp: date(6),
                kind: "status",
                subagent: AgentLogSubagentMeta(parentToolUseId: "call-1", taskId: "task-1"),
                detailKind: "freshness_hold"
            ),
            AgentLogEntry(
                id: "e-1-t2",
                timestamp: date(10),
                kind: "tool_start",
                toolName: "Grep",
                subagent: AgentLogSubagentMeta(parentToolUseId: "call-1", taskId: "task-1")
            ),
            // Run 1 ended (done) at t=30
            AgentLogEntry(
                id: "e-1-end",
                timestamp: date(30),
                kind: "system",
                subagent: AgentLogSubagentMeta(
                    parentToolUseId: "call-1",
                    taskId: "task-1",
                    phase: "ended",
                    outcome: "done"
                )
            ),
            // Run 2 started at t=20 and still running
            AgentLogEntry(
                id: "e-2-start",
                timestamp: date(20),
                kind: "status",
                subagent: AgentLogSubagentMeta(
                    parentToolUseId: "call-2",
                    subagentType: "Reviewer",
                    taskId: "task-2",
                    phase: "started"
                ),
                detailKind: "subagent_activity"
            ),
            AgentLogEntry(
                id: "e-2-t1",
                timestamp: date(25),
                kind: "tool_start",
                toolName: "Bash",
                subagent: AgentLogSubagentMeta(parentToolUseId: "call-2", taskId: "task-2")
            ),
        ]

        // Passing newest-first should produce identical results to oldest-first.
        let aggFromOldest = AgentSubagentLineageBuilder.build(from: entries)
        let aggFromNewest = AgentSubagentLineageBuilder.build(from: Array(entries.reversed()))
        #expect(aggFromOldest == aggFromNewest)

        // Running run (task-2) comes first; ended run (task-1) second.
        #expect(aggFromOldest.runs.count == 2)
        let running = aggFromOldest.runs[0]
        let ended = aggFromOldest.runs[1]

        #expect(running.taskId == "task-2")
        #expect(running.status == .running)
        #expect(running.displayTitle == "Reviewer")
        #expect(running.stepCount == 1)
        #expect(running.lastToolName == "Bash")
        #expect(running.durationSeconds(now: date(50)) == 30)

        #expect(ended.taskId == "task-1")
        #expect(ended.status == .done)
        #expect(ended.displayTitle == "Audit API routes")
        #expect(ended.model == "claude-sonnet")
        #expect(ended.stepCount == 2)
        #expect(ended.lastToolName == "Grep")
        // Spawn happened at t=0, ended at t=30 -> 30s duration.
        #expect(ended.durationSeconds(now: date(100)) == 30)
        // subagent_activity and freshness_hold excluded from entries; tool_start + system retained.
        #expect(ended.entries.map(\.id) == ["e-1-t1", "e-1-t2", "e-1-end"])

        // Entry & callId lookup maps back to composite run IDs.
        #expect(aggFromOldest.runIdByCallId["call-1"] == ended.id)
        #expect(aggFromOldest.runIdByEntryId["e-spawn-1"] == ended.id)
        #expect(aggFromOldest.runIdByEntryId["e-1-t1"] == ended.id)
        #expect(aggFromOldest.runIdByCallId["call-2"] == running.id)
    }

    @Test func untitledFallbackAndOutcomeStatusesAndCanStopGuard() {
        let entries: [AgentLogEntry] = [
            AgentLogEntry(
                id: "e-orphan",
                timestamp: date(10),
                kind: "tool_start",
                toolName: "Read",
                subagent: AgentLogSubagentMeta(taskId: "task-only")
            ),
            AgentLogEntry(
                id: "e-orphan-end",
                timestamp: date(15),
                kind: "system",
                subagent: AgentLogSubagentMeta(taskId: "task-only", phase: "notification", outcome: "ceiling")
            ),
        ]

        let agg = AgentSubagentLineageBuilder.build(from: entries)
        #expect(agg.runs.count == 1)
        #expect(agg.runs[0].displayTitle == L10n.t("ios_agent_subagent_untitled", "Untitled"))
        #expect(agg.runs[0].status == .ceiling)
        #expect(agg.runs[0].durationSeconds() == 5)

        #expect(AgentSubagentStatus.fromOutcome("done") == .done)
        #expect(AgentSubagentStatus.fromOutcome("FAILED") == .failed)
        #expect(AgentSubagentStatus.fromOutcome("stopped") == .stopped)
        #expect(AgentSubagentStatus.fromOutcome("other") == .ended)

        // canStop checks runtime permission, running status, and taskId length <= 160.
        let agent = AgentProfile(id: "a1", name: "coder", runtime: "codex", status: "active")
        let canInterruptPerms = AgentAdvancedPermissions.resolve(agent: agent, role: "owner", currentUserId: "u-1")
        let guestPerms = AgentAdvancedPermissions.resolve(agent: agent, role: "guest", currentUserId: "u-2")

        let okRun = AgentSubagentRun(
            id: "r1",
            taskId: String(repeating: "t", count: 160),
            status: .running,
            stepCount: 0,
            entries: []
        )
        let tooLongTaskRun = AgentSubagentRun(
            id: "r2",
            taskId: String(repeating: "t", count: 161),
            status: .running,
            stepCount: 0,
            entries: []
        )
        let endedRun = AgentSubagentRun(id: "r3", taskId: "task-ok", status: .done, stepCount: 0, entries: [])

        #expect(AgentSubagentLineageBuilder.canStop(run: okRun, permissions: canInterruptPerms))
        #expect(!AgentSubagentLineageBuilder.canStop(run: okRun, permissions: guestPerms))
        #expect(!AgentSubagentLineageBuilder.canStop(run: tooLongTaskRun, permissions: canInterruptPerms))
        #expect(!AgentSubagentLineageBuilder.canStop(run: endedRun, permissions: canInterruptPerms))
    }

    @Test func interruptOutcomeAndMarkdownStripping() {
        #expect(AgentSubagentInterruptOutcome(wire: "interrupted") == .interrupted)
        #expect(AgentSubagentInterruptOutcome(wire: "UNSUPPORTED") == .unsupported)
        #expect(AgentSubagentInterruptOutcome(wire: "not_running") == .notRunning)
        #expect(AgentSubagentInterruptOutcome(wire: nil) == .notRunning)

        let raw = "## **Summary**\n> Checked [PR #42](https://example.invalid) with `swift test` and ```code```"
        let stripped = AgentSubagentLineageBuilder.stripMarkdown(raw)
        #expect(stripped == "Summary Checked PR #42 with swift test and")
        #expect(AgentSubagentLineageBuilder.stripMarkdown("Error `scope_not_approved` and _italic_ text") == "Error scope_not_approved and italic text")
        #expect(AgentSubagentLineageBuilder.stripMarkdown("Synced scope_not_approved table") == "Synced scope_not_approved table")
    }
}

// MARK: 8. Archive Models (§24.4)

struct AgentArchiveModelTests {
    @Test func workspaceStatesMapKnownAndUnknownWireValues() {
        #expect(AgentArchiveWorkspaceState(wire: "on_computer") == .onComputer)
        #expect(AgentArchiveWorkspaceState(wire: " ON_COMPUTER ") == .onComputer)
        #expect(AgentArchiveWorkspaceState(wire: "deleted") == .deleted)
        #expect(AgentArchiveWorkspaceState(wire: "unavailable") == .unknown)
        #expect(AgentArchiveWorkspaceState(wire: nil) == .unknown)
        #expect(AgentArchiveWorkspaceState(wire: "") == .unknown)

        #expect(AgentResetMode.allCases == [.restart, .session, .full])
        #expect(AgentArchiveWorkspaceMode.allCases == [.keep, .delete])
    }

    @Test func decodesArchivedAgentSummaryWithAgentIdAndIdFallback() throws {
        let primaryJSON = """
        {
          "agentId": "a-arch-1",
          "name": "old-bot",
          "displayName": "Old Bot",
          "avatarUrl": "pixel:ghost",
          "archivedAt": "2026-10-15T08:30:00Z",
          "workspaceState": "on_computer",
          "pendingOp": "delete_workspace",
          "machineName": "Mac Studio"
        }
        """
        let summary = try JSONDecoder().decode(ArchivedAgentSummary.self, from: Data(primaryJSON.utf8))
        #expect(summary.id == "a-arch-1")
        #expect(summary.visibleName == "Old Bot")
        #expect(summary.pixelKey == "ghost")
        #expect(summary.archivedDate != nil)
        #expect(summary.workspaceState == .onComputer)
        #expect(summary.isDeletingWorkspace)
        #expect(summary.machineName == "Mac Studio")

        // Fallback to `id` when `agentId` is omitted and blank displayName falls back to name.
        let fallbackJSON = """
        {
          "id": "a-arch-2",
          "name": "legacy-bot",
          "displayName": "   ",
          "workspaceState": "deleted"
        }
        """
        let fallback = try JSONDecoder().decode(ArchivedAgentSummary.self, from: Data(fallbackJSON.utf8))
        #expect(fallback.agentId == "a-arch-2")
        #expect(fallback.visibleName == "legacy-bot")
        #expect(fallback.workspaceState == .deleted)
        #expect(!fallback.isDeletingWorkspace)
    }

    @Test func decodesAgentArchiveDetailWithErrorAndWaitingFlags() throws {
        let json = """
        {
          "agentId": "a-arch-1",
          "archivedAt": "2026-10-15T08:30:00Z",
          "archivedByUserId": "u-owner",
          "machineId": "m-1",
          "machineName": "Build Mac",
          "workspaceState": "on_computer",
          "pendingOp": "delete_workspace",
          "waitingForComputer": true,
          "lastErrorCode": "computer_offline",
          "lastErrorAt": "2026-10-15T08:35:00Z"
        }
        """
        let detail = try JSONDecoder().decode(AgentArchiveDetail.self, from: Data(json.utf8))
        #expect(detail.agentId == "a-arch-1")
        #expect(detail.archivedByUserId == "u-owner")
        #expect(detail.machineId == "m-1")
        #expect(detail.machineName == "Build Mac")
        #expect(detail.workspaceState == .onComputer)
        #expect(detail.isDeletingWorkspace)
        #expect(detail.waitingForComputer)
        #expect(detail.lastErrorCode == "computer_offline")
        #expect(detail.archivedDate != nil)
    }
}

// MARK: 9. Workspace Tree, File Decoding, Skills & Joined Chats (§24.6 D2–D4)

struct AgentWorkspaceAndChatsTests {
    @Test func decodesWorkspaceTreeDetectsMemoryMdAndSortsNodes() throws {
        let json = """
        [
          { "name": "notes.txt", "path": "notes.txt", "isDirectory": false, "size": 120 },
          { "name": "MEMORY.md", "path": "MEMORY.md", "isDirectory": false, "size": 512, "modifiedAt": "2026-11-01T10:00:00Z" },
          {
            "name": "src",
            "path": "src",
            "isDirectory": true,
            "children": [
              { "name": "main.swift", "path": "src/main.swift", "isDirectory": false, "size": 400 },
              { "name": "utils.swift", "path": "src/utils.swift", "isDirectory": false, "size": 250 }
            ]
          },
          { "name": "docs", "path": "docs", "isDirectory": true, "children": [] },
          { "name": "memory.md", "path": "memory.md", "isDirectory": true }
        ]
        """
        let nodes = try JSONDecoder().decode([AgentWorkspaceNode].self, from: Data(json.utf8))
        #expect(nodes.count == 5)
        #expect(nodes[1].isMemoryFile)
        #expect(nodes[1].modifiedDate != nil)
        #expect(nodes[2].children?.count == 2)
        #expect(nodes[3].children?.count == 0)
        // Directory named "memory.md" is NOT flagged as a memory file.
        #expect(!nodes[4].isMemoryFile)

        let sorted = AgentAdvancedStore.sortWorkspaceNodes(nodes)
        // Directories first (A-Z), then memory.md file pinned, then remaining files (A-Z).
        #expect(sorted.map(\.path) == ["docs", "memory.md", "src", "MEMORY.md", "notes.txt"])
    }

    @Test func decodesWorkspaceFileContentTextMarkdownInlineImageAndBinary() throws {
        let mdJSON = ##"{"path":"docs/README.md","content":"# Hi","binary":false,"size":4,"mimeType":"text/markdown"}"##
        let md = try JSONDecoder().decode(AgentWorkspaceFileContent.self, from: Data(mdJSON.utf8))
        #expect(md.isText)
        #expect(md.isMarkdown)
        #expect(!md.isInlineImage)

        let txtJSON = #"{"path":"notes.txt","content":"plain","binary":false,"size":5,"mimeType":"text/plain"}"#
        let txt = try JSONDecoder().decode(AgentWorkspaceFileContent.self, from: Data(txtJSON.utf8))
        #expect(txt.isText)
        #expect(!txt.isMarkdown)
        #expect(!txt.isInlineImage)

        let imgJSON = #"{"path":"img/shot.png","content":"iVBORw0KGgo=","binary":true,"size":8,"mimeType":"image/png","encoding":"base64"}"#
        let img = try JSONDecoder().decode(AgentWorkspaceFileContent.self, from: Data(imgJSON.utf8))
        #expect(img.binary)
        #expect(img.isInlineImage)
        #expect(!img.isText)

        let binJSON = #"{"path":"archive.bin","binary":true,"size":999999,"mimeType":"application/octet-stream"}"#
        let bin = try JSONDecoder().decode(AgentWorkspaceFileContent.self, from: Data(binJSON.utf8))
        #expect(bin.binary)
        #expect(!bin.isInlineImage)
        #expect(!bin.isText)
    }

    @Test func workspaceErrorClassifiesForbiddenOfflineComputerNotFoundAndTooLarge() {
        #expect(AgentWorkspaceError.classify(APIError.http(status: 403, body: nil, traceId: nil)) == .forbidden)
        #expect(AgentWorkspaceError.classify(APIError.http(status: 404, body: nil, traceId: nil)) == .notFound)
        #expect(AgentWorkspaceError.classify(APIError.http(status: 413, body: nil, traceId: nil)) == .tooLarge)
        #expect(
            AgentWorkspaceError.classify(
                APIError.http(status: 400, body: ServerErrorBody(code: "file_too_large"), traceId: nil)
            ) == .tooLarge
        )
        #expect(
            AgentWorkspaceError.classify(
                APIError.http(status: 503, body: ServerErrorBody(code: "computer_offline"), traceId: nil)
            ) == .computerOffline
        )
        #expect(
            AgentWorkspaceError.classify(
                APIError.http(status: 503, body: ServerErrorBody(code: "machine_offline"), traceId: nil)
            ) == .computerOffline
        )
        #expect(AgentWorkspaceError.classify(APIError.transport("offline")) == .offline)
        #expect(AgentWorkspaceError.classify(URLError(.notConnectedToInternet)) == .offline)
        #expect(
            AgentWorkspaceError.classify(
                APIError.http(status: 500, body: ServerErrorBody(error: "Disk full", code: "io_error"), traceId: nil)
            ) == .server(code: "io_error", message: "Disk full")
        )
    }

    @Test func decodesSkillsAndJoinedChannelsAndPeerDMs() throws {
        let skillsJSON = """
        {
          "builtin": [{ "name": "web-search", "displayName": "Web Search", "userInvocable": true }],
          "global": [],
          "workspace": [{ "name": "deploy", "sourcePath": ".raft/skills/deploy.md" }],
          "state": "stale"
        }
        """
        let skills = try JSONDecoder().decode(AgentSkillsResponse.self, from: Data(skillsJSON.utf8))
        #expect(!skills.isEmpty)
        #expect(skills.state == .stale)
        #expect(skills.builtin[0].visibleName == "Web Search")
        #expect(skills.builtin[0].userInvocable)
        #expect(skills.workspace[0].visibleName == "deploy")
        #expect(skills.workspace[0].sourcePath == ".raft/skills/deploy.md")

        let channelsJSON = """
        [
          {
            "id": "ch-1",
            "name": "engineering",
            "description": "Core dev",
            "type": "channel",
            "isPrivate": true,
            "activityMuted": true
          },
          {
            "id": "ch-2",
            "name": "old-proj",
            "archivedAt": "2026-09-01T00:00:00Z"
          }
        ]
        """
        let channels = try JSONDecoder().decode([AgentJoinedChannel].self, from: Data(channelsJSON.utf8))
        #expect(channels.count == 2)
        #expect(channels[0].name == "engineering")
        #expect(channels[0].isPrivate)
        #expect(channels[0].activityMuted)
        #expect(!channels[0].isArchived)
        #expect(channels[1].isArchived)

        let dmsJSON = """
        [
          {
            "id": "dm-1",
            "peerId": "a-2",
            "peerName": "reviewer",
            "peerDisplayName": "Code Reviewer",
            "peerAvatarUrl": "pixel:owl",
            "lastMessageAt": "2026-11-01T14:00:00Z",
            "lastMessagePreview": "Looks good!"
          }
        ]
        """
        let dms = try JSONDecoder().decode([AgentPeerDM].self, from: Data(dmsJSON.utf8))
        #expect(dms.count == 1)
        #expect(dms[0].peerVisibleName == "Code Reviewer")
        #expect(dms[0].pixelKey == "owl")
        #expect(dms[0].lastMessageDate != nil)
        #expect(dms[0].lastMessagePreview == "Looks good!")
    }

    @Test @MainActor func storeLoadChatsCapsPeerDMsAtEightAndBuildsChatsSummary() async {
        let suite = "raft.tests.agent-advanced.chats.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let core = TestCore(session: sampleSession())
        core.server.on("GET agents/a1/channels", .json(200, #"[{"id":"ch-1","name":"general"},{"id":"ch-2","name":"ops"}]"#))
        let tenDMs = (1...10).map { i in
            #"{"id":"dm-\#(i)","peerId":"p-\#(i)","peerName":"peer-\#(i)"}"#
        }.joined(separator: ",")
        core.server.on("GET agents/a1/agent-dms", .json(200, "[\(tenDMs)]"))

        let prefs = AppPreferences(defaults: defaults)
        let agentsStore = AgentsStore(api: core.api, serverId: "srv-1", currentUserId: "u-1", preferences: prefs)
        let store = AgentAdvancedStore(
            api: core.api,
            agentsStore: agentsStore,
            serverId: "srv-1",
            accountId: "acct-1",
            currentUserId: "u-1",
            preferences: prefs,
            defaults: defaults
        )

        await store.loadChats("a1")
        #expect(store.joinedChannels["a1"]?.value?.count == 2)
        #expect(store.peerDMs["a1"]?.value?.count == 8)
        #expect(store.chatsSummary(for: "a1") == AgentChatsSummary(channelCount: 2, dmCount: 8))
    }

    @Test func archivedWorkspaceDeleteRequiresOnComputerState() {
        let agent = AgentProfile(
            id: "a-arch",
            name: "arch",
            runtime: "claude",
            status: "deleted",
            deletedAt: "2026-10-01T00:00:00Z",
            creatorType: "user",
            creatorId: "u-1"
        )
        let unknownState = AgentArchiveDetail(agentId: "a-arch", workspaceState: .unknown)
        #expect(!AgentAdvancedPermissions.canDeleteArchivedWorkspace(detail: unknownState, role: "owner", agent: agent, currentUserId: "u-1"))
    }

    @Test @MainActor func storeLoadSkillsMapsMachineOffline409AndDecodesState() async throws {
        let offlineJSON = #"{"builtin":[],"global":[],"workspace":[],"state":"machine_offline"}"#
        let decoded = try JSONDecoder().decode(AgentSkillsResponse.self, from: Data(offlineJSON.utf8))
        #expect(decoded.state == .machineOffline)

        let suite = "raft.tests.agent-advanced.skills-offline.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let core = TestCore(session: sampleSession())
        core.server.on("GET agents/a1/skills", .json(409, #"{"code":"machine_offline","error":"Computer is offline"}"#))

        let prefs = AppPreferences(defaults: defaults)
        let agentsStore = AgentsStore(api: core.api, serverId: "srv-1", currentUserId: "u-1", preferences: prefs)
        let store = AgentAdvancedStore(
            api: core.api,
            agentsStore: agentsStore,
            serverId: "srv-1",
            accountId: "acct-1",
            currentUserId: "u-1",
            preferences: prefs,
            defaults: defaults
        )

        await store.loadSkills("a1")
        #expect(store.skills["a1"]?.value?.state == .machineOffline)
    }

    @Test @MainActor func interruptSubagentRejectsInvalidOrOversizedTaskId() async {
        #expect(!AgentSubagentLineageBuilder.isValidTaskId(nil))
        #expect(!AgentSubagentLineageBuilder.isValidTaskId("   "))
        #expect(!AgentSubagentLineageBuilder.isValidTaskId(String(repeating: "x", count: AgentSubagentLineageBuilder.maxTaskIdLength + 1)))
        #expect(AgentSubagentLineageBuilder.isValidTaskId(String(repeating: "x", count: AgentSubagentLineageBuilder.maxTaskIdLength)))

        let suite = "raft.tests.agent-advanced.interrupt-valid.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let core = TestCore(session: sampleSession())
        let prefs = AppPreferences(defaults: defaults)
        prefs.readOnly = false
        let agentsStore = AgentsStore(api: core.api, serverId: "srv-1", currentUserId: "u-1", preferences: prefs)
        let store = AgentAdvancedStore(
            api: core.api,
            agentsStore: agentsStore,
            serverId: "srv-1",
            accountId: "acct-1",
            currentUserId: "u-1",
            preferences: prefs,
            defaults: defaults
        )

        await #expect(throws: AgentSubagentInterruptError.invalidTaskId) {
            _ = try await store.interruptSubagent(agentId: "a1", taskId: "   ")
        }
        await #expect(throws: AgentSubagentInterruptError.invalidTaskId) {
            _ = try await store.interruptSubagent(agentId: "a1", taskId: String(repeating: "a", count: AgentSubagentLineageBuilder.maxTaskIdLength + 1))
        }
    }

    @Test func patchRequestRenamePreservesDescription() throws {
        let req = AgentPatchRequest(
            name: "Ops Helper",
            displayName: "Ops Helper",
            description: .value("Handles deploys")
        )
        let data = try JSONEncoder().encode(req)
        let dict = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        #expect(dict?["name"] as? String == "Ops Helper")
        #expect(dict?["displayName"] as? String == "Ops Helper")
        #expect(dict?["description"] as? String == "Handles deploys")
    }
}

// MARK: Build 24 display fixes (XIN 7378–7386)

struct AgentInspectionDisplayTests {
    @Test func skillSourcePathShowsHomeAsTilde() {
        #expect(AgentSkillsSection.displayPath("/Users/xin/.claude/skills") == "~/.claude/skills")
        #expect(AgentSkillsSection.displayPath("/home/ops/.slock/skills") == "~/.slock/skills")
        #expect(AgentSkillsSection.displayPath("/root/.claude/skills") == "~/.claude/skills")
        #expect(AgentSkillsSection.displayPath("/Users/xin") == "~")
        #expect(AgentSkillsSection.displayPath("~/.slock/skills") == "~/.slock/skills")
        #expect(AgentSkillsSection.displayPath("skills/linear-triage.md") == "skills/linear-triage.md")
    }

    @Test func markdownListItemsAreRecognized() {
        let bullet = WorkspaceFilePreviewView.listItem("- Track regressions")
        #expect(bullet?.marker == "\u{2022}")
        #expect(bullet?.level == 0)
        #expect(bullet?.text == "Track regressions")

        let nested = WorkspaceFilePreviewView.listItem("  * Note the build")
        #expect(nested?.level == 1)
        #expect(nested?.text == "Note the build")

        let ordered = WorkspaceFilePreviewView.listItem("12. Upload dSYMs")
        #expect(ordered?.marker == "12.")
        #expect(ordered?.text == "Upload dSYMs")

        #expect(WorkspaceFilePreviewView.listItem("-no space") == nil)
        #expect(WorkspaceFilePreviewView.listItem("**bold** text") == nil)
        #expect(WorkspaceFilePreviewView.listItem("2024 was a year") == nil)
        #expect(WorkspaceFilePreviewView.listItem("---") == nil)
    }
}

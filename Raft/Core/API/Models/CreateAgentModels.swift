import Foundation

// MARK: Runtime selection catalog (§23.6.2)

/// `GET servers/{id}/machines/{machineId}/runtime-options` (with `X-Raft-Runtime-Form-V2: 1`).
struct RuntimeSelectionCatalog: Sendable, Hashable, Decodable {
    var context: String?
    var machineId: String?
    var options: [RuntimeSelectionOption]

    private enum CodingKeys: String, CodingKey { case context, machineId, options }

    init(context: String? = "new_agent", machineId: String? = nil, options: [RuntimeSelectionOption] = []) {
        self.context = context
        self.machineId = machineId
        self.options = options
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        context = c.lenient(.context)
        machineId = c.lenient(.machineId)
        options = c.lenient(.options) ?? []
    }
}

struct RuntimeFormRef: Sendable, Hashable, Codable {
    var protocolVersion: Int
    var runtimeId: String?
    var schemaVersion: String?
    var revision: String?

    init(
        protocolVersion: Int,
        runtimeId: String? = nil,
        schemaVersion: String? = nil,
        revision: String? = nil
    ) {
        self.protocolVersion = protocolVersion
        self.runtimeId = runtimeId
        self.schemaVersion = schemaVersion
        self.revision = revision
    }
}

/// One row of `RuntimeSelectionCatalog.options`.
struct RuntimeSelectionOption: Sendable, Hashable, Decodable, Identifiable {
    var id: String { runtimeId }
    var runtimeId: String
    var displayName: String?
    var capabilityStatus: String?
    var admissionStatus: String?
    var admissionReason: String?
    var availableForNew: Bool
    var canSelectInThisContext: Bool
    var recommended: Bool
    /// Auth state if reported by the server (`"unauthenticated"` / `false` → non-blocking sign-in hint).
    var authStatus: String?
    var authenticated: Bool?
    var runtimeFormV2: RuntimeFormRef?

    private enum CodingKeys: String, CodingKey {
        case runtimeId, displayName, label, name
        case capabilityStatus, admissionStatus, admissionReason
        case availableForNew, canSelectInThisContext, recommended, isRecommended
        case authStatus, authenticated, signedIn, runtimeFormV2
    }

    init(
        runtimeId: String,
        displayName: String? = nil,
        capabilityStatus: String? = nil,
        admissionStatus: String? = nil,
        admissionReason: String? = nil,
        availableForNew: Bool = true,
        canSelectInThisContext: Bool = true,
        recommended: Bool = false,
        authStatus: String? = nil,
        authenticated: Bool? = nil,
        runtimeFormV2: RuntimeFormRef? = RuntimeFormRef(protocolVersion: 2)
    ) {
        self.runtimeId = runtimeId
        self.displayName = displayName
        self.capabilityStatus = capabilityStatus
        self.admissionStatus = admissionStatus
        self.admissionReason = admissionReason
        self.availableForNew = availableForNew
        self.canSelectInThisContext = canSelectInThisContext
        self.recommended = recommended
        self.authStatus = authStatus
        self.authenticated = authenticated
        self.runtimeFormV2 = runtimeFormV2
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        runtimeId = try c.requiredId(.runtimeId)
        displayName = c.lenient(.displayName) ?? c.lenient(.label) ?? c.lenient(.name)
        capabilityStatus = c.lenient(.capabilityStatus)
        admissionStatus = c.lenient(.admissionStatus)
        admissionReason = c.lenient(.admissionReason)
        availableForNew = c.lenient(.availableForNew) ?? false
        canSelectInThisContext = c.lenient(.canSelectInThisContext) ?? false
        recommended = c.lenient(.recommended) ?? c.lenient(.isRecommended) ?? false
        authStatus = c.lenient(.authStatus)
        authenticated = c.lenient(.authenticated) ?? c.lenient(.signedIn)
        runtimeFormV2 = c.lenient(.runtimeFormV2)
    }

    var title: String {
        if let displayName, !displayName.isEmpty { return displayName }
        return AgentProfile.runtimeDisplayName(runtimeId)
    }

    /// True when the daemon explicitly reports this runtime is not signed in on the computer.
    var needsSignInAfterCreating: Bool {
        if authenticated == false { return true }
        if let auth = authStatus?.lowercased(),
           ["unauthenticated", "signed_out", "not_authenticated", "login_required", "missing"].contains(auth) {
            return true
        }
        return false
    }
}

// MARK: Runtime Form v2 / v3 (§23.4, §23.7)

struct RuntimeFormDefinition: Sendable, Hashable, Decodable {
    var protocolVersion: Int
    var runtimeId: String
    var schemaVersion: String?
    var revision: String?
    var requiredClientCapabilities: [String]
    var dataSchema: RuntimeFormDataSchema
    var uiSchema: RuntimeFormUISchema
    var optionSources: [String: RuntimeFormOptionSourceRef]
    /// Edit-form current values (`GET agents/:id/runtime-form`).
    var values: [String: JSONValue]?
    /// Write-only secret fields whose kept value requires sibling fields unchanged
    /// (e.g. `{"/apiKey": ["/provider", "/apiUrl"]}`).
    var writeOnlyKeepRequiresUnchanged: [String: [String]]?

    private enum CodingKeys: String, CodingKey {
        case protocolVersion, runtimeId, schemaVersion, revision
        case requiredClientCapabilities, dataSchema, uiSchema, optionSources
        case values, writeOnlyKeepRequiresUnchanged
    }

    init(
        protocolVersion: Int = 3,
        runtimeId: String,
        schemaVersion: String? = nil,
        revision: String? = nil,
        requiredClientCapabilities: [String] = [],
        dataSchema: RuntimeFormDataSchema = RuntimeFormDataSchema(),
        uiSchema: RuntimeFormUISchema = RuntimeFormUISchema(),
        optionSources: [String: RuntimeFormOptionSourceRef] = [:],
        values: [String: JSONValue]? = nil,
        writeOnlyKeepRequiresUnchanged: [String: [String]]? = nil
    ) {
        self.protocolVersion = protocolVersion
        self.runtimeId = runtimeId
        self.schemaVersion = schemaVersion
        self.revision = revision
        self.requiredClientCapabilities = requiredClientCapabilities
        self.dataSchema = dataSchema
        self.uiSchema = uiSchema
        self.optionSources = optionSources
        self.values = values
        self.writeOnlyKeepRequiresUnchanged = writeOnlyKeepRequiresUnchanged
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        protocolVersion = c.flexibleInt64(.protocolVersion).map(Int.init) ?? 2
        runtimeId = try c.requiredId(.runtimeId)
        schemaVersion = c.lenient(.schemaVersion)
        revision = c.lenient(.revision)
        requiredClientCapabilities = c.lenient(.requiredClientCapabilities) ?? []
        dataSchema = c.lenient(.dataSchema) ?? RuntimeFormDataSchema()
        uiSchema = c.lenient(.uiSchema) ?? RuntimeFormUISchema()
        optionSources = c.lenient(.optionSources) ?? [:]
        values = c.lenient(.values)
        writeOnlyKeepRequiresUnchanged = c.lenient(.writeOnlyKeepRequiresUnchanged)
    }
}

struct RuntimeFormDataSchema: Sendable, Hashable, Decodable {
    var type: String?
    var required: [String]
    var allOf: [RuntimeFormAllOfClause]
    var properties: [String: RuntimeFormProperty]

    private enum CodingKeys: String, CodingKey { case type, required, allOf, properties }

    init(
        type: String? = "object",
        required: [String] = [],
        allOf: [RuntimeFormAllOfClause] = [],
        properties: [String: RuntimeFormProperty] = [:]
    ) {
        self.type = type
        self.required = required
        self.allOf = allOf
        self.properties = properties
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        type = c.lenient(.type)
        required = c.lenient(.required) ?? []
        allOf = c.lenient(.allOf) ?? []
        properties = c.lenient(.properties) ?? [:]
    }
}

/// v3 conditional required clause: `{ if: { properties: ... }, then: { required: [...] }, else?: { required: [...] } }`.
struct RuntimeFormAllOfClause: Sendable, Hashable, Decodable {
    var condition: JSONValue?
    var thenRequired: [String]
    var elseRequired: [String]

    private enum CodingKeys: String, CodingKey {
        case condition = "if"
        case thenClause = "then"
        case elseClause = "else"
    }

    init(condition: JSONValue? = nil, thenRequired: [String] = [], elseRequired: [String] = []) {
        self.condition = condition
        self.thenRequired = thenRequired
        self.elseRequired = elseRequired
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        condition = c.lenient(.condition)
        let thenObj: JSONValue? = c.lenient(.thenClause)
        let elseObj: JSONValue? = c.lenient(.elseClause)
        thenRequired = thenObj?["required"]?.arrayValue?.compactMap(\.stringValue) ?? []
        elseRequired = elseObj?["required"]?.arrayValue?.compactMap(\.stringValue) ?? []
    }
}

struct RuntimeFormProperty: Sendable, Hashable, Decodable {
    var type: String?
    var title: String?
    var minLength: Int?
    var format: String?
    var writeOnly: Bool
    var optionSource: String?
    var additionalPropertiesType: String?
    var defaultValue: JSONValue?

    private enum CodingKeys: String, CodingKey {
        case type, title, minLength, format, writeOnly
        case optionSource = "x-optionSource"
        case additionalProperties
        case defaultValue = "default"
    }

    init(
        type: String? = "string",
        title: String? = nil,
        minLength: Int? = nil,
        format: String? = nil,
        writeOnly: Bool = false,
        optionSource: String? = nil,
        additionalPropertiesType: String? = nil,
        defaultValue: JSONValue? = nil
    ) {
        self.type = type
        self.title = title
        self.minLength = minLength
        self.format = format
        self.writeOnly = writeOnly
        self.optionSource = optionSource
        self.additionalPropertiesType = additionalPropertiesType
        self.defaultValue = defaultValue
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        type = c.lenient(.type)
        title = c.lenient(.title)
        minLength = c.flexibleInt64(.minLength).map(Int.init)
        format = c.lenient(.format)
        writeOnly = c.lenient(.writeOnly) ?? false
        optionSource = c.lenient(.optionSource)
        let addProps: JSONValue? = c.lenient(.additionalProperties)
        additionalPropertiesType = addProps?["type"]?.stringValue
        defaultValue = c.lenient(.defaultValue)
    }
}

struct RuntimeFormUISchema: Sendable, Hashable, Decodable {
    var order: [String]
    var layout: RuntimeFormLayout?
    var localization: [String: RuntimeFormFieldLocalization]
    /// v2 visibility rules.
    var visibility: [RuntimeFormVisibilityRule]
    /// v3 SHOW / HIDE rules.
    var rules: [RuntimeFormV3Rule]

    private enum CodingKeys: String, CodingKey { case order, layout, localization, visibility, rules }

    init(
        order: [String] = [],
        layout: RuntimeFormLayout? = nil,
        localization: [String: RuntimeFormFieldLocalization] = [:],
        visibility: [RuntimeFormVisibilityRule] = [],
        rules: [RuntimeFormV3Rule] = []
    ) {
        self.order = order
        self.layout = layout
        self.localization = localization
        self.visibility = visibility
        self.rules = rules
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        order = c.lenient(.order) ?? []
        layout = c.lenient(.layout)
        localization = c.lenient(.localization) ?? [:]
        visibility = c.lenient(.visibility) ?? []
        rules = c.lenient(.rules) ?? []
    }
}

struct RuntimeFormLayout: Sendable, Hashable, Decodable {
    var advanced: [String]

    private enum CodingKeys: String, CodingKey { case advanced }

    init(advanced: [String] = []) {
        self.advanced = advanced
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        advanced = c.lenient(.advanced) ?? []
    }
}

struct RuntimeFormChoiceLocalization: Sendable, Hashable, Decodable {
    var label: String?
    var description: String?

    private enum CodingKeys: String, CodingKey { case label, description }

    init(label: String? = nil, description: String? = nil) {
        self.label = label
        self.description = description
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        label = c.lenient(.label)
        description = c.lenient(.description)
    }
}

struct RuntimeFormFieldLocalization: Sendable, Hashable, Decodable {
    var label: String?
    var hint: String?
    var placeholder: String?
    var choices: [String: RuntimeFormChoiceLocalization]

    private enum CodingKeys: String, CodingKey { case label, hint, placeholder, choices }

    init(
        label: String? = nil,
        hint: String? = nil,
        placeholder: String? = nil,
        choices: [String: RuntimeFormChoiceLocalization] = [:]
    ) {
        self.label = label
        self.hint = hint
        self.placeholder = placeholder
        self.choices = choices
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        label = c.lenient(.label)
        hint = c.lenient(.hint)
        placeholder = c.lenient(.placeholder)
        choices = c.lenient(.choices) ?? [:]
    }
}

struct RuntimeFormVisibilityRule: Sendable, Hashable, Decodable {
    var pointer: String
    var whenPointer: String
    var whenIn: [JSONValue]

    private enum CodingKeys: String, CodingKey { case pointer, when }
    private enum WhenKeys: String, CodingKey { case pointer, `in` }

    init(pointer: String, whenPointer: String, whenIn: [JSONValue]) {
        self.pointer = pointer
        self.whenPointer = whenPointer
        self.whenIn = whenIn
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        pointer = c.lenient(.pointer) ?? ""
        if let when = try? c.nestedContainer(keyedBy: WhenKeys.self, forKey: .when) {
            whenPointer = when.lenient(.pointer) ?? ""
            whenIn = when.lenient(.in) ?? []
        } else {
            whenPointer = ""
            whenIn = []
        }
    }
}

struct RuntimeFormV3Rule: Sendable, Hashable, Decodable {
    var scope: String
    var effect: String
    var conditionScope: String
    var conditionSchema: JSONValue

    private enum CodingKeys: String, CodingKey { case scope, effect, condition }
    private enum ConditionKeys: String, CodingKey { case scope, schema }

    init(scope: String, effect: String, conditionScope: String, conditionSchema: JSONValue) {
        self.scope = scope
        self.effect = effect
        self.conditionScope = conditionScope
        self.conditionSchema = conditionSchema
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        scope = c.lenient(.scope) ?? ""
        effect = (c.lenient(.effect) ?? "").uppercased()
        if let cond = try? c.nestedContainer(keyedBy: ConditionKeys.self, forKey: .condition) {
            conditionScope = cond.lenient(.scope) ?? ""
            conditionSchema = cond.lenient(.schema) ?? .null
        } else {
            conditionScope = ""
            conditionSchema = .null
        }
    }
}

struct RuntimeFormOptionSourceRef: Sendable, Hashable, Decodable {
    var sourceId: String
    var kind: String
    var pointer: String?
    var dependsOn: String?
    /// Inline option source payload when embedded directly on the form definition (e.g. Runtime Form v3).
    var embeddedSource: RuntimeFormOptionSource?

    private enum CodingKeys: String, CodingKey {
        case sourceId, kind, pointer, dependsOn
        case embeddedSource, source
        case status, reason, retryable
        case options, choices, defaultValue, customValueAllowed
        case optionsByValue, choicesByValue, defaultValueByValue, customValueAllowedByValue
    }

    init(
        sourceId: String,
        kind: String,
        pointer: String? = nil,
        dependsOn: String? = nil,
        embeddedSource: RuntimeFormOptionSource? = nil
    ) {
        self.sourceId = sourceId
        self.kind = kind
        self.pointer = pointer
        self.dependsOn = dependsOn
        self.embeddedSource = embeddedSource
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sourceId = c.lenient(.sourceId) ?? ""
        kind = c.lenient(.kind) ?? "select"
        pointer = c.lenient(.pointer)
        dependsOn = c.lenient(.dependsOn)

        if let nested: RuntimeFormOptionSource = c.lenient(.embeddedSource) ?? c.lenient(.source) {
            var resolved = nested
            if resolved.sourceId.isEmpty { resolved.sourceId = sourceId }
            if resolved.kind.isEmpty { resolved.kind = kind }
            embeddedSource = resolved
        } else {
            let options: [RuntimeFormOptionChoice]? = c.lenient(.options) ?? c.lenient(.choices)
            let optionsByValue: [String: [RuntimeFormOptionChoice]]? = c.lenient(.optionsByValue) ?? c.lenient(.choicesByValue)
            let status: String? = c.lenient(.status)
            let reason: String? = c.lenient(.reason)
            let retryable: Bool? = c.lenient(.retryable)
            let defaultValue: String? = c.lenient(.defaultValue)
            let customValueAllowed: Bool? = c.lenient(.customValueAllowed)
            let defaultValueByValue: [String: String]? = c.lenient(.defaultValueByValue)
            let customValueAllowedByValue: [String: Bool]? = c.lenient(.customValueAllowedByValue)

            let hasInlinePayload = options != nil
                || optionsByValue != nil
                || status != nil
                || defaultValue != nil
                || defaultValueByValue != nil
                || customValueAllowed != nil
                || customValueAllowedByValue != nil

            if hasInlinePayload {
                embeddedSource = RuntimeFormOptionSource(
                    sourceId: sourceId,
                    kind: kind,
                    status: status,
                    reason: reason,
                    retryable: retryable ?? (status?.lowercased() == "unavailable"),
                    options: options ?? [],
                    defaultValue: defaultValue,
                    customValueAllowed: customValueAllowed ?? false,
                    optionsByValue: optionsByValue ?? [:],
                    defaultValueByValue: defaultValueByValue ?? [:],
                    customValueAllowedByValue: customValueAllowedByValue ?? [:]
                )
            } else {
                embeddedSource = nil
            }
        }
    }
}

// MARK: Runtime Form Option Source

struct RuntimeFormOptionChoice: Sendable, Hashable, Decodable, Identifiable {
    var id: String { value }
    var value: String
    var label: String?
    var description: String?

    private enum CodingKeys: String, CodingKey { case value, id, label, title, description }

    init(value: String, label: String? = nil, description: String? = nil) {
        self.value = value
        self.label = label
        self.description = description
    }

    init(from decoder: Decoder) throws {
        if let single = try? decoder.singleValueContainer(), let raw = try? single.decode(String.self) {
            self.value = raw
            self.label = nil
            self.description = nil
            return
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        value = c.lenient(.value) ?? c.lenient(.id) ?? ""
        label = c.lenient(.label) ?? c.lenient(.title)
        description = c.lenient(.description)
    }

    var displayLabel: String {
        if let label, !label.isEmpty { return label }
        return value
    }
}

struct RuntimeFormOptionSource: Sendable, Hashable, Decodable {
    var sourceId: String
    var kind: String
    var status: String?
    var reason: String?
    var retryable: Bool
    var options: [RuntimeFormOptionChoice]
    var defaultValue: String?
    var customValueAllowed: Bool
    var optionsByValue: [String: [RuntimeFormOptionChoice]]
    var defaultValueByValue: [String: String]
    var customValueAllowedByValue: [String: Bool]

    private enum CodingKeys: String, CodingKey {
        case sourceId, kind, status, reason, retryable
        case options, choices, defaultValue, customValueAllowed
        case optionsByValue, choicesByValue, defaultValueByValue, customValueAllowedByValue
    }

    init(
        sourceId: String,
        kind: String,
        status: String? = "live",
        reason: String? = nil,
        retryable: Bool = false,
        options: [RuntimeFormOptionChoice] = [],
        defaultValue: String? = nil,
        customValueAllowed: Bool = false,
        optionsByValue: [String: [RuntimeFormOptionChoice]] = [:],
        defaultValueByValue: [String: String] = [:],
        customValueAllowedByValue: [String: Bool] = [:]
    ) {
        self.sourceId = sourceId
        self.kind = kind
        self.status = status
        self.reason = reason
        self.retryable = retryable
        self.options = options
        self.defaultValue = defaultValue
        self.customValueAllowed = customValueAllowed
        self.optionsByValue = optionsByValue
        self.defaultValueByValue = defaultValueByValue
        self.customValueAllowedByValue = customValueAllowedByValue
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sourceId = c.lenient(.sourceId) ?? ""
        kind = c.lenient(.kind) ?? "select"
        status = c.lenient(.status)
        reason = c.lenient(.reason)
        retryable = c.lenient(.retryable) ?? (status == "unavailable")
        options = c.lenient(.options) ?? c.lenient(.choices) ?? []
        defaultValue = c.lenient(.defaultValue)
        customValueAllowed = c.lenient(.customValueAllowed) ?? false
        optionsByValue = c.lenient(.optionsByValue) ?? c.lenient(.choicesByValue) ?? [:]
        defaultValueByValue = c.lenient(.defaultValueByValue) ?? [:]
        customValueAllowedByValue = c.lenient(.customValueAllowedByValue) ?? [:]
    }

    var isUnavailable: Bool { status?.lowercased() == "unavailable" }
}

// MARK: Cloud Hosted Runtime (Antiproton)

struct AgentRuntimeProviderStatus: Sendable, Hashable, Decodable {
    var kind: String
    var available: Bool

    private enum CodingKeys: String, CodingKey { case kind, available }

    init(kind: String = "antiproton", available: Bool) {
        self.kind = kind
        self.available = available
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = c.lenient(.kind) ?? "antiproton"
        available = c.lenient(.available) ?? false
    }
}

struct HostedRuntimeModel: Sendable, Hashable, Decodable, Identifiable {
    var id: String
    var label: String

    private enum CodingKeys: String, CodingKey { case id, label }

    init(id: String, label: String) {
        self.id = id
        self.label = label
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.requiredId(.id)
        label = c.lenient(.label) ?? id
    }
}

struct HostedRuntimeModelsView: Sendable, Hashable, Decodable {
    var models: [HostedRuntimeModel]
    var defaultModel: String?
    var defaultLabel: String?
    var locked: Bool
    var picker: Bool?

    private enum CodingKeys: String, CodingKey {
        case models
        case defaultModel = "default"
        case defaultLabel
        case locked
        case picker
    }

    init(
        models: [HostedRuntimeModel] = [],
        defaultModel: String? = nil,
        defaultLabel: String? = nil,
        locked: Bool = false,
        picker: Bool? = nil
    ) {
        self.models = models
        self.defaultModel = defaultModel
        self.defaultLabel = defaultLabel
        self.locked = locked
        self.picker = picker
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        models = c.lenient(.models) ?? []
        defaultModel = c.lenient(.defaultModel)
        defaultLabel = c.lenient(.defaultLabel)
        locked = c.lenient(.locked) ?? false
        picker = c.lenient(.picker)
    }

    var resolvedDefaultLabel: String {
        if let defaultLabel, !defaultLabel.isEmpty { return defaultLabel }
        if let defaultModel, let match = models.first(where: { $0.id == defaultModel }) { return match.label }
        return defaultModel ?? L10n.t("ios_agent_create_default_badge", "Default")
    }
}

// MARK: POST /api/agents request body (§23.8)

struct CreateAgentRequest: Sendable, Equatable, Encodable {
    var name: String
    var description: String?
    var avatarUrl: String?
    // Computer-hosted fields
    var runtime: String?
    var formDefinitionRef: RuntimeFormRef?
    var formValues: [String: JSONValue]?
    var machineId: String?
    // Cloud-hosted (Antiproton) fields
    var external: Bool?
    var provider: String?
    var hostedModel: String?
    // Sent from an `agent:create` action card (acard design §5.2): the server ties the agent to
    // the card and refuses a stale or frozen one.
    var actionCardMessageId: String?
    var actionCardConfirmationVersion: Int?

    /// This request, sent from the card `context`.
    func fromActionCard(_ context: ActionCardWriteContext?) -> CreateAgentRequest {
        guard let context else { return self }
        var copy = self
        copy.actionCardMessageId = context.messageId
        copy.actionCardConfirmationVersion = context.confirmationVersion
        return copy
    }

    static func computerHosted(
        name: String,
        description: String?,
        avatarKey: String,
        machineId: String,
        runtimeId: String,
        protocolVersion: Int,
        formValues: [String: JSONValue]
    ) -> CreateAgentRequest {
        let trimmedDescription = description?.trimmingCharacters(in: .whitespacesAndNewlines)
        return CreateAgentRequest(
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            description: trimmedDescription?.isEmpty == true ? nil : trimmedDescription,
            avatarUrl: "pixel:\(avatarKey)",
            runtime: runtimeId,
            formDefinitionRef: RuntimeFormRef(protocolVersion: protocolVersion, runtimeId: runtimeId),
            formValues: formValues,
            machineId: machineId
        )
    }

    static func cloudHosted(
        name: String,
        description: String?,
        avatarKey: String,
        provider: String = "antiproton",
        hostedModel: String?
    ) -> CreateAgentRequest {
        let trimmedDescription = description?.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedModel = hostedModel?.trimmingCharacters(in: .whitespacesAndNewlines)
        return CreateAgentRequest(
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            description: trimmedDescription?.isEmpty == true ? nil : trimmedDescription,
            avatarUrl: "pixel:\(avatarKey)",
            external: true,
            provider: provider,
            hostedModel: trimmedModel?.isEmpty == true ? nil : trimmedModel
        )
    }
}

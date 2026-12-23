import Foundation

// MARK: Name & Description Validation (§23.3.2)

enum AgentNameValidationError: Sendable, Equatable {
    case empty
    case invalid
    case reserved

    var localizedMessage: String {
        switch self {
        case .empty, .invalid:
            L10n.t("ios_agent_create_error_name_invalid", "Use 1–32 letters, numbers, - or _, starting with a letter.")
        case .reserved:
            L10n.t("ios_agent_create_error_name_reserved", "This name is reserved. Choose another.")
        }
    }
}

enum AgentNameValidator {
    static let maxLength = 32
    static let descriptionMaxLength = 300

    static let reservedNames: Set<String> = [
        "all", "human", "humans", "agent", "agents",
        "here", "idle", "busy", "system", "reminders",
    ]

    private static let pattern = try! NSRegularExpression(pattern: #"^\p{L}[\p{L}\p{N}_-]*$"#)

    static func validate(_ raw: String) -> AgentNameValidationError? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .empty }
        guard trimmed.count <= maxLength else { return .invalid }
        let range = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
        guard pattern.firstMatch(in: trimmed, range: range) != nil else { return .invalid }
        if reservedNames.contains(trimmed.lowercased()) {
            return .reserved
        }
        return nil
    }

    static func isDescriptionTooLong(_ text: String) -> Bool {
        text.count > descriptionMaxLength
    }
}

// MARK: Identity Generator (§23.3.2)

enum AgentIdentityGenerator {
    private static let adjectives = [
        "amber", "brisk", "bright", "calm", "clever", "coral", "crisp", "eager",
        "gentle", "keen", "lively", "lucky", "mellow", "nimble", "plucky", "quiet",
        "rapid", "sharp", "silver", "steady", "sunny", "swift", "tidy", "vivid",
    ]

    private static let nouns = [
        "badger", "beacon", "cedar", "comet", "crane", "finch", "fox", "harbor",
        "heron", "kestrel", "lantern", "lynx", "maple", "otter", "owl", "pebble",
        "pine", "prism", "robin", "sparrow", "spark", "swift", "trail", "wren",
    ]

    static func randomName() -> String {
        let adj = adjectives.randomElement() ?? "swift"
        let noun = nouns.randomElement() ?? "fox"
        return "\(adj)-\(noun)"
    }

    static func randomAvatarKey(excluding current: String? = nil) -> String {
        let keys = AgentFace.allKeys
        guard keys.count > 1 else { return keys.first ?? "robot" }
        let pool = current.map { c in keys.filter { $0 != c } } ?? keys
        return pool.randomElement() ?? "robot"
    }
}

// MARK: Per-Server Persistence (§23.4.2, §23.8)

struct CreateAgentPreferences: Sendable {
    private let suiteName: String?

    init(suiteName: String? = nil) {
        self.suiteName = suiteName
    }

    private var defaults: UserDefaults {
        if let suiteName, let suite = UserDefaults(suiteName: suiteName) { return suite }
        return .standard
    }

    private func machineKey(serverId: String, accountId: String?) -> String {
        if let accountId, !accountId.isEmpty {
            return "raft.createAgent.lastMachine.\(accountId).\(serverId)"
        }
        return "raft.createAgent.lastMachine.\(serverId)"
    }

    private func runtimeKey(serverId: String, machineId: String, accountId: String?) -> String {
        if let accountId, !accountId.isEmpty {
            return "raft.createAgent.lastRuntime.\(accountId).\(serverId).\(machineId)"
        }
        return "raft.createAgent.lastRuntime.\(serverId).\(machineId)"
    }

    func lastMachineId(serverId: String, accountId: String? = nil) -> String? {
        defaults.string(forKey: machineKey(serverId: serverId, accountId: accountId))
    }

    func lastRuntimeId(serverId: String, machineId: String, accountId: String? = nil) -> String? {
        defaults.string(forKey: runtimeKey(serverId: serverId, machineId: machineId, accountId: accountId))
    }

    func save(serverId: String, machineId: String, runtimeId: String, accountId: String? = nil) {
        defaults.set(machineId, forKey: machineKey(serverId: serverId, accountId: accountId))
        defaults.set(runtimeId, forKey: runtimeKey(serverId: serverId, machineId: machineId, accountId: accountId))
    }
}

// MARK: Reasoning effort

/// The names of reasoning efforts. The server's option labels are English whatever the app's
/// language: the known ones are said here, others by the server's label.
enum ReasoningEffort {
    /// Every id a card may suggest (server `REASONING_EFFORTS`).
    static let known: Set<String> = ["off", "minimal", "low", "medium", "high", "xhigh", "max", "ultra", "persistent"]

    static var fieldLabel: String { L10n.t("ios_agent_create_reasoning_effort", "Reasoning effort") }

    static func name(_ value: String, serverLabel: String? = nil) -> String {
        switch value {
        case "": return L10n.t("ios_agent_create_default_badge", "Default")
        // The server's id is "off"; the copy names it "none".
        case "none", "off": return L10n.t("reasoning_effort_none", "Off")
        case "minimal": return L10n.t("reasoning_effort_minimal", "Minimal")
        case "low": return L10n.t("reasoning_effort_low", "Low")
        case "medium": return L10n.t("reasoning_effort_medium", "Medium")
        case "high": return L10n.t("reasoning_effort_high", "High")
        case "xhigh": return L10n.t("reasoning_effort_xhigh", "Extra high")
        case "max": return L10n.t("reasoning_effort_max", "Max")
        default:
            if let serverLabel, !serverLabel.isEmpty, serverLabel != value { return serverLabel }
            return value.prefix(1).uppercased() + value.dropFirst()
        }
    }
}

// MARK: Runtime Form v2 / v3 Engine (§23.4, §23.5, §23.7)

enum RuntimeFormFieldKind: Sendable, Equatable {
    case select(sourceId: String)
    case dependentSelect(sourceId: String, dependsOn: String)
    case secretString
    case uriString
    case plainString
    case boolean
    case stringMap
    case unknown
}

struct ResolvedOptionChoices: Sendable, Equatable {
    var choices: [RuntimeFormOptionChoice]
    var defaultValue: String?
    var customValueAllowed: Bool
    var status: String?
    var reason: String?
    var retryable: Bool

    var isUnavailable: Bool { status?.lowercased() == "unavailable" }
}

enum RuntimeFormEngine {
    /// The fields a model and its reasoning effort are submitted under, in every runtime's form.
    static let modelKey = "model"
    static let effortKey = "reasoningEffort"

    /// Normalizes a JSON pointer (`/command`, `#/properties/command`, `/formValues/command`, `command`) to its field key.
    static func fieldKey(fromPointer pointer: String) -> String? {
        var s = pointer.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("#/properties/") {
            s = String(s.dropFirst("#/properties/".count))
        } else if s.hasPrefix("/formValues/") {
            s = String(s.dropFirst("/formValues/".count))
        } else if s.hasPrefix("/") {
            s = String(s.dropFirst())
        }
        if let slash = s.firstIndex(of: "/") {
            s = String(s[..<slash])
        }
        return s.isEmpty ? nil : s
    }

    static func fieldKind(
        for key: String,
        definition: RuntimeFormDefinition
    ) -> RuntimeFormFieldKind {
        guard let property = definition.dataSchema.properties[key] else { return .unknown }
        if let sourceId = property.optionSource, !sourceId.isEmpty {
            if let ref = definition.optionSources[sourceId], ref.kind == "dependent_select",
               let depPointer = ref.dependsOn, let parentKey = fieldKey(fromPointer: depPointer) {
                return .dependentSelect(sourceId: sourceId, dependsOn: parentKey)
            }
            return .select(sourceId: sourceId)
        }
        switch property.type {
        case "string":
            if property.writeOnly { return .secretString }
            if property.format == "uri" { return .uriString }
            return .plainString
        case "boolean":
            return .boolean
        case "object":
            if property.additionalPropertiesType == "string" {
                return .stringMap
            }
            return .unknown
        default:
            return .unknown
        }
    }

    static func orderedFieldKeys(definition: RuntimeFormDefinition) -> [String] {
        var result: [String] = []
        var seen: Set<String> = []
        for key in definition.uiSchema.order where definition.dataSchema.properties[key] != nil {
            if seen.insert(key).inserted { result.append(key) }
        }
        for key in definition.dataSchema.properties.keys.sorted() where seen.insert(key).inserted {
            result.append(key)
        }
        return result
    }

    /// Evaluates v3 `uiSchema.rules` and v2 `uiSchema.visibility`.
    static func isVisible(
        fieldKey: String,
        definition: RuntimeFormDefinition,
        values: [String: JSONValue]
    ) -> Bool {
        // v3 rules
        let v3Rules = definition.uiSchema.rules.filter { Self.fieldKey(fromPointer: $0.scope) == fieldKey }
        if !v3Rules.isEmpty {
            for rule in v3Rules {
                guard let condKey = Self.fieldKey(fromPointer: rule.conditionScope) else { continue }
                let condVal = values[condKey] ?? .null
                let matched = matchesSchema(value: condVal, schema: rule.conditionSchema)
                if rule.effect == "SHOW", !matched { return false }
                if rule.effect == "HIDE", matched { return false }
            }
            return true
        }
        // v2 visibility
        let v2Rules = definition.uiSchema.visibility.filter { Self.fieldKey(fromPointer: $0.pointer) == fieldKey }
        if !v2Rules.isEmpty {
            for rule in v2Rules {
                guard let whenKey = Self.fieldKey(fromPointer: rule.whenPointer) else { continue }
                let current = values[whenKey] ?? .null
                if !rule.whenIn.contains(current) { return false }
            }
        }
        return true
    }

    /// An optional dependent field whose parent's value has no entry in its loaded source: this
    /// model takes no reasoning effort. Not shown and not sent (the web's `hiddenAsUnavailable`).
    static func isNotOffered(
        fieldKey: String,
        definition: RuntimeFormDefinition,
        optionSources: [String: RuntimeFormOptionSource],
        values: [String: JSONValue]
    ) -> Bool {
        guard case .dependentSelect(let sourceId, let dependsOn) = fieldKind(for: fieldKey, definition: definition),
              let source = optionSources[sourceId], !source.isUnavailable, !source.customValueAllowed,
              !isRequired(fieldKey: fieldKey, definition: definition, values: values) else { return false }
        let parent = values[dependsOn]?.stringValue ?? ""
        return source.optionsByValue[parent] == nil && source.customValueAllowedByValue[parent] == nil
    }

    /// A card's suggested model and effort laid over the form's starting values, as the web and
    /// the official app do (`applySuggestedRuntimeModel`): the model only where the form lists
    /// it, then the effort only where that model offers it. A model that is not listed takes its
    /// effort with it; an effort alone goes to the form's own model. `applied`: what was taken.
    static func applySuggestion(
        model: String?,
        effort: String?,
        values: [String: JSONValue],
        definition: RuntimeFormDefinition,
        optionSources: [String: RuntimeFormOptionSource]
    ) -> (values: [String: JSONValue], applied: [String: String]) {
        func offers(_ key: String, _ value: String, in current: [String: JSONValue]) -> Bool {
            guard isVisible(fieldKey: key, definition: definition, values: current) else { return false }
            let resolved = resolvedChoices(for: key, definition: definition, optionSources: optionSources, values: current)
            return !value.isEmpty && !resolved.isUnavailable && resolved.choices.contains { $0.value == value }
        }
        func apply(_ key: String, _ value: String, to current: [String: JSONValue]) -> [String: JSONValue] {
            applyChange(fieldKey: key, newValue: .string(value), values: current, definition: definition, optionSources: optionSources)
        }

        var next = values
        var applied: [String: String] = [:]
        if let model {
            guard offers(modelKey, model, in: next) else { return (values, [:]) }
            // The suggested model starts at its own default effort, not the default model's.
            if case .dependentSelect(_, modelKey) = fieldKind(for: effortKey, definition: definition) {
                next[effortKey] = .string("")
            }
            next = apply(modelKey, model, to: next)
            applied[modelKey] = model
        }
        if let effort, offers(effortKey, effort, in: next) {
            next = apply(effortKey, effort, to: next)
            applied[effortKey] = effort
        }
        return (next, applied)
    }

    /// Evaluates unconditional `dataSchema.required` and v3 `dataSchema.allOf` conditional `if / then / else`.
    static func isRequired(
        fieldKey: String,
        definition: RuntimeFormDefinition,
        values: [String: JSONValue]
    ) -> Bool {
        if definition.dataSchema.required.contains(fieldKey) { return true }
        for clause in definition.dataSchema.allOf {
            guard let cond = clause.condition else { continue }
            if matchesObjectCondition(values: values, condition: cond) {
                if clause.thenRequired.contains(fieldKey) { return true }
            } else {
                if clause.elseRequired.contains(fieldKey) { return true }
            }
        }
        return false
    }

    /// Fields in `uiSchema.layout.advanced`, plus optional `reasoningEffort` (§23.4.2, §23.5).
    static func isAdvanced(
        fieldKey: String,
        definition: RuntimeFormDefinition,
        values: [String: JSONValue]
    ) -> Bool {
        let layoutAdvanced = Set((definition.uiSchema.layout?.advanced ?? []).compactMap { Self.fieldKey(fromPointer: $0) })
        if layoutAdvanced.contains(fieldKey) { return true }
        if fieldKey == "reasoningEffort", !isRequired(fieldKey: fieldKey, definition: definition, values: values) {
            return true
        }
        return false
    }

    /// Fail-closed check: returns false if `requiredClientCapabilities` are not met or a visible required field has unknown kind.
    static func isSupported(
        definition: RuntimeFormDefinition,
        values: [String: JSONValue],
        supportedCapabilities: Set<String> = RaftAPI.supportedRuntimeFormCapabilities
    ) -> Bool {
        for req in definition.requiredClientCapabilities where !supportedCapabilities.contains(req) {
            return false
        }
        for key in orderedFieldKeys(definition: definition) {
            guard isVisible(fieldKey: key, definition: definition, values: values) else { continue }
            if fieldKind(for: key, definition: definition) == .unknown,
               isRequired(fieldKey: key, definition: definition, values: values) {
                return false
            }
        }
        return true
    }

    /// Resolves choices, default, custom-value flag, and status for a select / dependent_select field.
    static func resolvedChoices(
        for fieldKey: String,
        definition: RuntimeFormDefinition,
        optionSources: [String: RuntimeFormOptionSource],
        values: [String: JSONValue]
    ) -> ResolvedOptionChoices {
        let locChoices = definition.uiSchema.localization[fieldKey]?.choices ?? [:]
        func localize(_ list: [RuntimeFormOptionChoice]) -> [RuntimeFormOptionChoice] {
            list.map { item in
                guard let loc = locChoices[item.value] else { return item }
                return RuntimeFormOptionChoice(
                    value: item.value,
                    label: loc.label ?? item.label,
                    description: loc.description ?? item.description
                )
            }
        }

        switch fieldKind(for: fieldKey, definition: definition) {
        case .select(let sourceId):
            guard let source = optionSources[sourceId] else {
                return ResolvedOptionChoices(choices: [], defaultValue: nil, customValueAllowed: false, status: nil, reason: nil, retryable: false)
            }
            return ResolvedOptionChoices(
                choices: localize(source.options),
                defaultValue: source.defaultValue,
                customValueAllowed: source.customValueAllowed,
                status: source.status,
                reason: source.reason,
                retryable: source.retryable
            )
        case .dependentSelect(let sourceId, let dependsOn):
            guard let source = optionSources[sourceId] else {
                return ResolvedOptionChoices(choices: [], defaultValue: nil, customValueAllowed: false, status: nil, reason: nil, retryable: false)
            }
            let parentVal = values[dependsOn]?.stringValue ?? ""
            let rawList = source.optionsByValue[parentVal] ?? []
            let defVal = source.defaultValueByValue[parentVal]
            let custom = source.customValueAllowedByValue[parentVal] ?? source.customValueAllowed
            return ResolvedOptionChoices(
                choices: localize(rawList),
                defaultValue: defVal,
                customValueAllowed: custom,
                status: source.status,
                reason: source.reason,
                retryable: source.retryable
            )
        default:
            return ResolvedOptionChoices(choices: [], defaultValue: nil, customValueAllowed: false, status: nil, reason: nil, retryable: false)
        }
    }

    /// Seeds initial `formValues` from schema defaults and loaded option sources.
    static func initialValues(
        definition: RuntimeFormDefinition,
        optionSources: [String: RuntimeFormOptionSource]
    ) -> [String: JSONValue] {
        var values: [String: JSONValue] = [:]
        let keys = orderedFieldKeys(definition: definition)

        // First pass: non-dependent fields so parent values exist for dependent_selects.
        for key in keys {
            let kind = fieldKind(for: key, definition: definition)
            let prop = definition.dataSchema.properties[key]
            switch kind {
            case .select(let sourceId):
                let source = optionSources[sourceId]
                let def = source?.defaultValue ?? source?.options.first?.value ?? prop?.defaultValue?.stringValue ?? ""
                values[key] = .string(def)
            case .dependentSelect:
                break
            case .secretString, .uriString, .plainString:
                values[key] = .string(prop?.defaultValue?.stringValue ?? "")
            case .boolean:
                values[key] = .bool(prop?.defaultValue?.boolValue ?? false)
            case .stringMap:
                values[key] = prop?.defaultValue ?? .object([:])
            case .unknown:
                break
            }
        }

        // Second pass: dependent_select fields (multi-pass for chained dependencies, e.g. provider -> model -> reasoningEffort).
        for _ in 0..<3 {
            for key in keys {
                guard case .dependentSelect = fieldKind(for: key, definition: definition) else { continue }
                let resolved = resolvedChoices(for: key, definition: definition, optionSources: optionSources, values: values)
                let current = values[key]?.stringValue ?? ""
                if !current.isEmpty, resolved.choices.contains(where: { $0.value == current }) {
                    continue
                }
                let next = resolved.defaultValue ?? resolved.choices.first?.value ?? ""
                values[key] = .string(next)
            }
        }

        return values
    }

    /// Applies a user edit and cascades updates to any `dependent_select` children (§23.7).
    static func applyChange(
        fieldKey: String,
        newValue: JSONValue,
        values: [String: JSONValue],
        definition: RuntimeFormDefinition,
        optionSources: [String: RuntimeFormOptionSource]
    ) -> [String: JSONValue] {
        var next = values
        next[fieldKey] = newValue

        let keys = orderedFieldKeys(definition: definition)
        var changedParents: Set<String> = [fieldKey]

        // Up to 3 hops to cover provider -> model -> reasoningEffort chains.
        for _ in 0..<3 {
            var nextChanged: Set<String> = []
            for key in keys {
                guard case .dependentSelect(_, let dependsOn) = fieldKind(for: key, definition: definition),
                      changedParents.contains(dependsOn) else { continue }
                let resolved = resolvedChoices(for: key, definition: definition, optionSources: optionSources, values: next)
                let current = next[key]?.stringValue ?? ""
                let stillListed = !current.isEmpty && resolved.choices.contains(where: { $0.value == current })
                if !stillListed {
                    let fallback = resolved.defaultValue ?? resolved.choices.first?.value ?? ""
                    if next[key] != .string(fallback) {
                        next[key] = .string(fallback)
                        nextChanged.insert(key)
                    }
                }
            }
            if nextChanged.isEmpty { break }
            changedParents = nextChanged
        }

        return next
    }

    /// True if any visible advanced field currently has a non-empty value (§23.5).
    static func hasNonEmptyAdvancedValue(
        definition: RuntimeFormDefinition,
        values: [String: JSONValue]
    ) -> Bool {
        for key in orderedFieldKeys(definition: definition) {
            guard isVisible(fieldKey: key, definition: definition, values: values),
                  isAdvanced(fieldKey: key, definition: definition, values: values) else { continue }
            guard let val = values[key] else { continue }
            switch val {
            case .string(let s):
                if !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
            case .bool(let b):
                if b { return true }
            case .object(let dict):
                if !dict.isEmpty { return true }
            case .array(let arr):
                if !arr.isEmpty { return true }
            case .number:
                return true
            case .null:
                break
            }
        }
        return false
    }

    /// True when a visible required field is missing a value or has an unavailable option source.
    static func hasMissingRequiredOrUnavailable(
        definition: RuntimeFormDefinition,
        optionSources: [String: RuntimeFormOptionSource],
        values: [String: JSONValue]
    ) -> Bool {
        for key in orderedFieldKeys(definition: definition) {
            guard isVisible(fieldKey: key, definition: definition, values: values) else { continue }
            let required = isRequired(fieldKey: key, definition: definition, values: values)
            let kind = fieldKind(for: key, definition: definition)
            if kind == .unknown {
                if required { return true }
                continue
            }
            if case .select = kind {
                let resolved = resolvedChoices(for: key, definition: definition, optionSources: optionSources, values: values)
                if required && resolved.isUnavailable { return true }
            } else if case .dependentSelect = kind {
                let resolved = resolvedChoices(for: key, definition: definition, optionSources: optionSources, values: values)
                if required && resolved.isUnavailable { return true }
            }
            if required {
                switch values[key] {
                case nil, .null:
                    return true
                case .string(let s):
                    if s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
                default:
                    break
                }
            }
        }
        return false
    }

    /// Builds the `formValues` payload containing only visible, known fields. With
    /// `optionSources`, also without those the chosen parent value has no options for.
    static func submissionValues(
        definition: RuntimeFormDefinition,
        optionSources: [String: RuntimeFormOptionSource] = [:],
        values: [String: JSONValue]
    ) -> [String: JSONValue] {
        var result: [String: JSONValue] = [:]
        for key in orderedFieldKeys(definition: definition) {
            guard isVisible(fieldKey: key, definition: definition, values: values),
                  fieldKind(for: key, definition: definition) != .unknown,
                  !isNotOffered(fieldKey: key, definition: definition, optionSources: optionSources, values: values) else { continue }
            if let value = values[key] {
                if case .object(let map) = value {
                    let cleaned = map.filter { !$0.key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                    if !cleaned.isEmpty {
                        result[key] = .object(cleaned)
                    }
                } else {
                    result[key] = value
                }
            }
        }
        return result
    }

    // MARK: JSON Schema subset matching (for v3 rules & allOf)

    private static func matchesObjectCondition(values: [String: JSONValue], condition: JSONValue) -> Bool {
        guard case .object(let condObj) = condition else { return false }
        if let required = condObj["required"]?.arrayValue?.compactMap(\.stringValue) {
            for key in required {
                guard let v = values[key], !v.isNull else { return false }
            }
        }
        if let props = condObj["properties"]?.objectValue {
            for (key, propSchema) in props {
                let val = values[key] ?? .null
                if !matchesSchema(value: val, schema: propSchema) {
                    return false
                }
            }
        }
        return true
    }

    static func matchesSchema(value: JSONValue, schema: JSONValue) -> Bool {
        guard case .object(let s) = schema else { return true }
        if let notSchema = s["not"] {
            if matchesSchema(value: value, schema: notSchema) { return false }
        }
        if let constVal = s["const"] {
            if value != constVal { return false }
        }
        if let enumVals = s["enum"]?.arrayValue {
            if !enumVals.contains(value) { return false }
        }
        if let minLen = s["minLength"]?.int64Value {
            guard let str = value.stringValue, str.count >= Int(minLen) else { return false }
        }
        if let typeName = s["type"]?.stringValue {
            switch typeName {
            case "string": guard value.stringValue != nil else { return false }
            case "boolean": guard value.boolValue != nil else { return false }
            case "number", "integer": guard value.doubleValue != nil else { return false }
            case "object": guard value.objectValue != nil else { return false }
            case "array": guard value.arrayValue != nil else { return false }
            case "null": guard value.isNull else { return false }
            default: break
            }
        }
        return true
    }
}

import Foundation

// MARK: Agent Advanced API (§24 Modules A–D)

extension RaftAPI {

    // MARK: Module A — Edit Agent, Avatar & Runtime Form

    /// `GET agents/{id}/runtime-form` with `clientCapabilities` & `Accept-Language`.
    func agentRuntimeForm(
        id: String,
        acceptLanguage: String = RaftAPI.acceptLanguageHeader
    ) async throws -> AgentEditRuntimeForm {
        let path = "agents/\(Self.segment(id))/runtime-form"
        let query = [URLQueryItem(name: "clientCapabilities", value: Self.runtimeFormClientCapabilities)]
        var request = APIRequest.get(path, query: query)
        request.headers["Accept-Language"] = acceptLanguage
        return try await client.send(request, as: AgentEditRuntimeForm.self)
    }

    /// `PATCH agents/{id}` (optionally with `clientCapabilities` when submitting Runtime Form v2/v3).
    func updateAgent(
        id: String,
        body: AgentPatchRequest,
        includeRuntimeFormCapabilities: Bool = false
    ) async throws -> AgentPatchResponse {
        var request = try APIRequest.json("PATCH", "agents/\(Self.segment(id))", body: body)
        if includeRuntimeFormCapabilities {
            request.query = [URLQueryItem(name: "clientCapabilities", value: Self.runtimeFormClientCapabilities)]
        }
        return try await client.send(request, as: AgentPatchResponse.self)
    }

    /// `POST agents/{id}/avatar` (multipart `avatar` file part).
    func uploadAgentAvatar(
        id: String,
        filename: String,
        mimeType: String,
        data: Data
    ) async throws -> AgentProfile {
        var form = MultipartForm()
        form.addFile("avatar", filename: filename, mimeType: mimeType, data: data)
        var request = APIRequest(
            method: "POST",
            path: "agents/\(Self.segment(id))/avatar",
            body: form.finish(),
            contentType: form.contentType
        )
        request.timeout = 60
        return try await client.send(request, as: AgentProfile.self)
    }

    // MARK: Module B — Lifecycle Reset & Archive

    /// `POST agents/{id}/reset` with `{ "mode": "restart" | "session" | "full" }`.
    func resetAgent(id: String, mode: AgentResetMode) async throws {
        struct Body: Encodable { let mode: String }
        try await client.send(.json("POST", "agents/\(Self.segment(id))/reset", body: Body(mode: mode.rawValue)))
    }

    /// `DELETE agents/{id}` with `{ "workspace": "keep" | "delete" }`.
    func archiveAgent(id: String, workspace: AgentArchiveWorkspaceMode) async throws {
        struct Body: Encodable { let workspace: String }
        try await client.send(.json("DELETE", "agents/\(Self.segment(id))", body: Body(workspace: workspace.rawValue)))
    }

    /// `GET agents/archived` (`{ agents: [...] }`).
    func archivedAgents() async throws -> [ArchivedAgentSummary] {
        let response = try await client.send(.get("agents/archived"))
        return try ListEnvelope<ArchivedAgentSummary>.decode(
            response.data,
            keys: ["agents", "items"],
            path: "agents/archived",
            traceId: response.traceId
        )
    }

    /// `GET agents/{id}/archive` (`{ archive: ... | null }`).
    func agentArchiveDetail(id: String) async throws -> AgentArchiveDetail? {
        struct Envelope: Decodable { let archive: AgentArchiveDetail? }
        let env = try await client.send(.get("agents/\(Self.segment(id))/archive"), as: Envelope.self)
        return env.archive
    }

    /// `POST agents/{id}/archive/workspace` with `{ "action": "delete" }`.
    func deleteArchivedAgentWorkspace(id: String) async throws -> AgentArchiveDetail? {
        struct Body: Encodable { let action: String }
        struct Envelope: Decodable { let archive: AgentArchiveDetail? }
        let env = try await client.send(
            .json("POST", "agents/\(Self.segment(id))/archive/workspace", body: Body(action: "delete")),
            as: Envelope.self
        )
        return env.archive
    }

    // MARK: Module C — App Access, 2FA Step-Up & Built-in Scopes

    /// `GET integrations/agents/{agentId}` (bare array of pending requests + active grants).
    func agentAppAccess(agentId: String) async throws -> [AgentAppAccessRow] {
        let response = try await client.send(.get("integrations/agents/\(Self.segment(agentId))"))
        return try ListEnvelope<AgentAppAccessRow>.decode(
            response.data,
            keys: ["items", "grants", "requests"],
            path: "integrations/agents/{agentId}",
            traceId: response.traceId
        )
    }

    /// `POST integrations/requests/{requestId}/approve` with `{ "remember": true }`.
    /// May throw `APIError.secondFactorRequired(SecondFactorChallenge)`.
    func approveIntegrationRequest(requestId: String, remember: Bool = true) async throws {
        struct Body: Encodable { let remember: Bool }
        try await client.send(.json("POST", "integrations/requests/\(Self.segment(requestId))/approve", body: Body(remember: remember)))
    }

    /// `POST integrations/requests/{requestId}/deny` (no body).
    func denyIntegrationRequest(requestId: String) async throws {
        try await client.send(.post("integrations/requests/\(Self.segment(requestId))/deny"))
    }

    /// `POST integrations/grants/{grantId}/revoke` with `{}`.
    func revokeIntegrationGrant(grantId: String) async throws {
        struct Empty: Encodable {}
        try await client.send(.json("POST", "integrations/grants/\(Self.segment(grantId))/revoke", body: Empty()))
    }

    /// `GET integrations/agents/{agentId}/grantable-apps` (`{ apps: [...] }`).
    func agentGrantableApps(agentId: String) async throws -> [AgentGrantableApp] {
        let response = try await client.send(.get("integrations/agents/\(Self.segment(agentId))/grantable-apps"))
        return try ListEnvelope<AgentGrantableApp>.decode(
            response.data,
            keys: ["apps", "items"],
            path: "integrations/agents/{agentId}/grantable-apps",
            traceId: response.traceId
        )
    }

    /// `POST integrations/agents/{agentId}/grants` with `{ clientId, scopes }`.
    func grantAgentApp(agentId: String, clientId: String, scopes: [String]) async throws -> AgentGrantCreateResponse {
        struct Body: Encodable {
            let clientId: String
            let scopes: [String]
        }
        return try await client.send(
            .json("POST", "integrations/agents/\(Self.segment(agentId))/grants", body: Body(clientId: clientId, scopes: scopes)),
            as: AgentGrantCreateResponse.self
        )
    }

    /// `GET integrations/agents/{agentId}/events` (optional `clientId`, `before` cursor, `limit`).
    func agentAppEvents(agentId: String, clientId: String? = nil, before: String? = nil, limit: Int? = nil) async throws -> AgentAppEventsPage {
        var query: [URLQueryItem] = []
        if let clientId, !clientId.isEmpty {
            query.append(URLQueryItem(name: "clientId", value: clientId))
        }
        if let before, !before.isEmpty {
            query.append(URLQueryItem(name: "before", value: before))
        }
        if let limit {
            query.append(URLQueryItem(name: "limit", value: String(limit)))
        }
        return try await client.send(
            .get("integrations/agents/\(Self.segment(agentId))/events", query: query),
            as: AgentAppEventsPage.self
        )
    }

    /// `GET integrations/agents/{agentId}/events/{eventId}`.
    func agentAppEventDetail(agentId: String, eventId: String) async throws -> AgentAppEventDetail {
        try await client.send(
            .get("integrations/agents/\(Self.segment(agentId))/events/\(Self.segment(eventId))"),
            as: AgentAppEventDetail.self
        )
    }

    /// `POST auth/second-factor/step-up` for in-session 2FA elevation (e.g. approving app access).
    func stepUpSecondFactor(_ answer: SecondFactorAnswer) async throws -> SecondFactorResult {
        var request = try APIRequest.json("POST", "auth/second-factor/step-up", body: SecondFactorStepUpBody(answer))
        request.serverScope = .none
        do {
            let response = try await client.send(request)
            return SecondFactorResult.parse(status: response.status, data: response.data)
        } catch let error as APIError {
            if case .http(let status, let body, _) = error {
                if let code = body?.code {
                    switch code {
                    case "second_factor_code_invalid": return .codeInvalid
                    case "backup_code_used": return .backupCodeUsed
                    case "second_factor_locked":
                        return .locked(until: body?.lockedUntil.flatMap { ISO8601.parse($0) })
                    case "second_factor_not_enabled": return .notEnabled
                    case "session_family_required": return .sessionFamilyRequired
                    case "challenge_expired": return .challengeExpired
                    case "challenge_attempts_exhausted": return .attemptsExhausted
                    default: break
                    }
                }
                return .failed(status: status, code: body?.code, message: body?.displayMessage)
            }
            throw error
        }
    }

    /// `GET agents/{id}/scopes`.
    func agentScopes(id: String) async throws -> AgentBuiltinScopesState {
        try await client.send(.get("agents/\(Self.segment(id))/scopes"), as: AgentBuiltinScopesState.self)
    }

    /// `PUT agents/{id}/scopes` with `{ "scopes": [...] }`.
    func updateAgentScopes(id: String, scopes: [String]) async throws -> AgentBuiltinScopesState {
        struct Body: Encodable { let scopes: [String] }
        return try await client.send(
            .json("PUT", "agents/\(Self.segment(id))/scopes", body: Body(scopes: scopes)),
            as: AgentBuiltinScopesState.self
        )
    }

    /// `PUT agents/{id}/scopes` with `{ "mode": "default" }`.
    func resetAgentScopes(id: String) async throws -> AgentBuiltinScopesState {
        struct Body: Encodable { let mode: String }
        return try await client.send(
            .json("PUT", "agents/\(Self.segment(id))/scopes", body: Body(mode: "default")),
            as: AgentBuiltinScopesState.self
        )
    }

    // MARK: Module D — Skills, Workspace, Chats & Sub-agents

    /// `GET agents/{id}/skills`.
    func agentSkills(id: String) async throws -> AgentSkillsResponse {
        try await client.send(.get("agents/\(Self.segment(id))/skills"), as: AgentSkillsResponse.self)
    }

    /// `GET agents/{id}/workspace-files` (optional `dirPath`).
    func agentWorkspaceFiles(id: String, dirPath: String? = nil) async throws -> [AgentWorkspaceNode] {
        var query: [URLQueryItem] = []
        if let dirPath, !dirPath.isEmpty {
            query.append(URLQueryItem(name: "dirPath", value: dirPath))
        }
        let response = try await client.send(.get("agents/\(Self.segment(id))/workspace-files", query: query))
        return try ListEnvelope<AgentWorkspaceNode>.decode(
            response.data,
            keys: ["files", "items"],
            path: "agents/{id}/workspace-files",
            traceId: response.traceId
        )
    }

    /// `GET agents/{id}/workspace-files/read?path=`.
    func agentWorkspaceReadFile(id: String, path: String) async throws -> AgentWorkspaceFileContent {
        try await client.send(
            .get("agents/\(Self.segment(id))/workspace-files/read", query: [URLQueryItem(name: "path", value: path)]),
            as: AgentWorkspaceFileContent.self
        )
    }

    /// `GET agents/{id}/channels` (bare array).
    func agentChannels(id: String) async throws -> [AgentJoinedChannel] {
        let response = try await client.send(.get("agents/\(Self.segment(id))/channels"))
        return try ListEnvelope<AgentJoinedChannel>.decode(
            response.data,
            keys: ["channels", "items"],
            path: "agents/{id}/channels",
            traceId: response.traceId
        )
    }

    /// `GET agents/{id}/agent-dms` (bare array).
    func agentPeerDMs(id: String) async throws -> [AgentPeerDM] {
        let response = try await client.send(.get("agents/\(Self.segment(id))/agent-dms"))
        return try ListEnvelope<AgentPeerDM>.decode(
            response.data,
            keys: ["dms", "channels", "items"],
            path: "agents/{id}/agent-dms",
            traceId: response.traceId
        )
    }

    /// `POST agents/{id}/subagents/{taskId}/interrupt` with `{}`.
    func interruptSubagent(agentId: String, taskId: String) async throws -> AgentSubagentInterruptOutcome {
        struct Empty: Encodable {}
        let path = "agents/\(Self.segment(agentId))/subagents/\(Self.segment(taskId))/interrupt"
        let response = try await client.send(.json("POST", path, body: Empty()))
        return AgentSubagentInterruptOutcome(wire: JSONValue.parse(response.data)?["outcome"]?.stringValue)
    }
}

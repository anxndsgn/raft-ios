import Foundation

// MARK: Create Agent (§23)

extension RaftAPI {
    /// Capabilities advertised by iOS when fetching/submitting Runtime Form v2/v3.
    static let runtimeFormClientCapabilities = "dependent_select.custom_value_with_options,runtime_form.v3"

    /// Full set of Runtime Form client capabilities supported by this build.
    static let supportedRuntimeFormCapabilities: Set<String> = [
        "dependent_select.custom_value_with_options",
        "runtime_form.v3",
        "select.custom_value",
        "choice.labels",
        "option_source.status",
    ]

    /// Preferred `Accept-Language` value for localized runtime forms.
    static var acceptLanguageHeader: String {
        Locale.preferredLanguages.first ?? Locale.current.identifier
    }

    /// `GET servers/{id}/machines/{machineId}/runtime-options` with `X-Raft-Runtime-Form-V2: 1`.
    func runtimeOptions(serverId: String, machineId: String) async throws -> RuntimeSelectionCatalog {
        let path = "servers/\(Self.segment(serverId))/machines/\(Self.segment(machineId))/runtime-options"
        var request = APIRequest.get(path, serverScope: .explicit(serverId))
        request.headers["X-Raft-Runtime-Form-V2"] = "1"
        return try await client.send(request, as: RuntimeSelectionCatalog.self)
    }

    /// `POST servers/{id}/machines/{machineId}/runtimes/rescan`.
    func rescanRuntimes(serverId: String, machineId: String) async throws {
        let path = "servers/\(Self.segment(serverId))/machines/\(Self.segment(machineId))/runtimes/rescan"
        var request = APIRequest.post(path)
        request.serverScope = .explicit(serverId)
        try await client.send(request)
    }

    /// `GET servers/{id}/machines/{machineId}/runtime-forms/v2/{runtimeId}`.
    func runtimeForm(
        serverId: String,
        machineId: String,
        runtimeId: String,
        acceptLanguage: String = RaftAPI.acceptLanguageHeader
    ) async throws -> RuntimeFormDefinition {
        let path = "servers/\(Self.segment(serverId))/machines/\(Self.segment(machineId))/runtime-forms/v2/\(Self.segment(runtimeId))"
        let query = [URLQueryItem(name: "clientCapabilities", value: Self.runtimeFormClientCapabilities)]
        var request = APIRequest.get(path, query: query, serverScope: .explicit(serverId))
        request.headers["Accept-Language"] = acceptLanguage
        return try await client.send(request, as: RuntimeFormDefinition.self)
    }

    /// `GET servers/{id}/machines/{machineId}/runtime-forms/v2/{runtimeId}/option-sources/{sourceId}`.
    func runtimeFormOptionSource(
        serverId: String,
        machineId: String,
        runtimeId: String,
        sourceId: String,
        formRevision: String? = nil,
        refresh: Bool = false,
        acceptLanguage: String = RaftAPI.acceptLanguageHeader
    ) async throws -> RuntimeFormOptionSource {
        let path = "servers/\(Self.segment(serverId))/machines/\(Self.segment(machineId))/runtime-forms/v2/\(Self.segment(runtimeId))/option-sources/\(Self.segment(sourceId))"
        var query = [URLQueryItem(name: "clientCapabilities", value: Self.runtimeFormClientCapabilities)]
        if let formRevision, !formRevision.isEmpty {
            query.append(URLQueryItem(name: "formRevision", value: formRevision))
        }
        if refresh {
            query.append(URLQueryItem(name: "refresh", value: "1"))
        }
        var request = APIRequest.get(path, query: query, serverScope: .explicit(serverId))
        request.headers["Accept-Language"] = acceptLanguage
        return try await client.send(request, as: RuntimeFormOptionSource.self)
    }

    /// `GET agent-runtime-providers/{kind}` (`kind = "antiproton"`).
    func agentRuntimeProvider(kind: String = "antiproton") async throws -> AgentRuntimeProviderStatus {
        let path = "agent-runtime-providers/\(Self.segment(kind))"
        return try await client.send(.get(path), as: AgentRuntimeProviderStatus.self)
    }

    /// `GET agent-runtime-providers/{kind}/models`.
    func agentRuntimeProviderModels(kind: String = "antiproton") async throws -> HostedRuntimeModelsView {
        let path = "agent-runtime-providers/\(Self.segment(kind))/models"
        return try await client.send(.get(path), as: HostedRuntimeModelsView.self)
    }

    /// `POST agents` (with `?clientCapabilities=...` for Runtime Form v2/v3 submissions).
    func createAgent(
        _ body: CreateAgentRequest,
        clientCapabilities: String? = nil
    ) async throws -> AgentProfile {
        var request = try APIRequest.json("POST", "agents", body: body)
        if let clientCapabilities, !clientCapabilities.isEmpty {
            request.query = [URLQueryItem(name: "clientCapabilities", value: clientCapabilities)]
        }
        return try await client.send(request, as: AgentProfile.self)
    }
}

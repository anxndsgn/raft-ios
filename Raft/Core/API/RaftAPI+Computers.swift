import Foundation

// MARK: Computers (§22)

extension RaftAPI {
    /// `GET servers/{id}/machines` → `{ machines, latestComputerVersion, latestComputerReleaseNotes }`.
    /// Guests receive 403.
    func computers(serverId: String) async throws -> ComputersListResponse {
        let path = "servers/\(Self.segment(serverId))/machines"
        let response = try await client.send(.get(path, serverScope: .explicit(serverId)))
        do {
            return try RaftJSON.decode(ComputersListResponse.self, from: response.data)
        } catch {
            throw APIError.decoding(path: "servers/{id}/machines", detail: error.localizedDescription, traceId: response.traceId)
        }
    }

    /// `POST servers/{id}/machines/{machineId}/computer/restart` with `{}`.
    func restartComputer(serverId: String, machineId: String) async throws -> ComputerRestartResponse {
        struct Empty: Encodable {}
        let path = "servers/\(Self.segment(serverId))/machines/\(Self.segment(machineId))/computer/restart"
        var request = try APIRequest.json("POST", path, body: Empty())
        request.serverScope = .explicit(serverId)
        let response = try await client.send(request)
        return (try? RaftJSON.decode(ComputerRestartResponse.self, from: response.data)) ?? ComputerRestartResponse(ok: true)
    }

    /// `POST servers/{id}/machines/{machineId}/computer/upgrade` with `{ targetVersion }`.
    func upgradeComputer(serverId: String, machineId: String, targetVersion: String) async throws -> ComputerUpgradeResponse {
        struct Body: Encodable { let targetVersion: String }
        let path = "servers/\(Self.segment(serverId))/machines/\(Self.segment(machineId))/computer/upgrade"
        var request = try APIRequest.json("POST", path, body: Body(targetVersion: targetVersion))
        request.serverScope = .explicit(serverId)
        let response = try await client.send(request)
        return (try? RaftJSON.decode(ComputerUpgradeResponse.self, from: response.data)) ?? ComputerUpgradeResponse()
    }

    /// `GET servers/{id}/machines/{machineId}/runtime-auth`.
    /// Only call when the viewer has control permissions (members get 403).
    func runtimeAuth(serverId: String, machineId: String) async throws -> ComputerRuntimeAuthResponse {
        let path = "servers/\(Self.segment(serverId))/machines/\(Self.segment(machineId))/runtime-auth"
        let response = try await client.send(.get(path, serverScope: .explicit(serverId)))
        do {
            return try RaftJSON.decode(ComputerRuntimeAuthResponse.self, from: response.data)
        } catch {
            throw APIError.decoding(path: "servers/{id}/machines/{id}/runtime-auth", detail: error.localizedDescription, traceId: response.traceId)
        }
    }

    /// `GET servers/{id}/machines/{machineId}/runtime-account-usage/{provider}`.
    /// Only call when the viewer has control permissions (members get 403).
    func runtimeAccountUsage(serverId: String, machineId: String, provider: String) async throws -> ComputerRuntimeUsageResponse {
        let path = "servers/\(Self.segment(serverId))/machines/\(Self.segment(machineId))/runtime-account-usage/\(Self.segment(provider))"
        let response = try await client.send(.get(path, serverScope: .explicit(serverId)))
        do {
            return try RaftJSON.decode(ComputerRuntimeUsageResponse.self, from: response.data)
        } catch {
            throw APIError.decoding(path: "servers/{id}/machines/{id}/runtime-account-usage/{provider}", detail: error.localizedDescription, traceId: response.traceId)
        }
    }

    /// `POST servers/{id}/machines/{machineId}/runtimes/{runtime}/upgrade` with `{}`.
    func upgradeRuntime(serverId: String, machineId: String, runtime: String) async throws -> ComputerRuntimeUpgradeResult {
        struct Empty: Encodable {}
        let path = "servers/\(Self.segment(serverId))/machines/\(Self.segment(machineId))/runtimes/\(Self.segment(runtime))/upgrade"
        var request = try APIRequest.json("POST", path, body: Empty())
        request.serverScope = .explicit(serverId)
        let response = try await client.send(request)
        return ComputerRuntimeUpgradeResult.decode(from: response.data)
    }
}

import Foundation

// MARK: Agents (§16.3–16.6)

extension RaftAPI {
    /// `GET agents/{id}`: one agent (bare). Nil when it does not exist (404).
    func agent(id: String) async throws -> AgentProfile? {
        do {
            return try await client.send(.get("agents/\(Self.segment(id))"), as: AgentProfile.self)
        } catch let error as APIError where error.status == 404 {
            return nil
        }
    }

    /// `GET servers/{id}/machines` (`{ machines }`): the server's computers with their online
    /// state. Guests get 403.
    func machines(serverId: String) async throws -> [AgentMachine] {
        let path = "servers/\(Self.segment(serverId))/machines"
        let response = try await client.send(.get(path, serverScope: .explicit(serverId)))
        return try ListEnvelope<AgentMachine>.decode(response.data, keys: ["machines", "items"], path: "servers/{id}/machines", traceId: response.traceId)
    }

    /// `POST agents/{id}/start` (no body).
    func startAgent(id: String) async throws {
        try await client.send(.post("agents/\(Self.segment(id))/start"))
    }

    /// `POST agents/{id}/stop` (no body).
    func stopAgent(id: String) async throws {
        try await client.send(.post("agents/\(Self.segment(id))/stop"))
    }

    /// `POST agents/{id}/interrupt-turn {}` → `{ outcome }`.
    func interruptAgentTurn(id: String) async throws -> AgentInterruptOutcome {
        struct Empty: Encodable {}
        let response = try await client.send(.json("POST", "agents/\(Self.segment(id))/interrupt-turn", body: Empty()))
        return AgentInterruptOutcome(wire: JSONValue.parse(response.data)?["outcome"]?.stringValue)
    }

    /// `GET agents/{id}/activity-log?limit=` (oldest first, as the server sends it).
    func agentActivityLog(id: String, limit: Int = 50) async throws -> [AgentLogEntry] {
        let path = "agents/\(Self.segment(id))/activity-log"
        let response = try await client.send(.get(path, query: [URLQueryItem(name: "limit", value: String(limit))]))
        guard let root = JSONValue.parse(response.data) else {
            throw APIError.decoding(path: "agents/{id}/activity-log", detail: "expected a list", traceId: response.traceId)
        }
        let items = root.arrayValue ?? root["entries"]?.arrayValue ?? root["items"]?.arrayValue ?? root["log"]?.arrayValue
        guard let items else {
            throw APIError.decoding(path: "agents/{id}/activity-log", detail: "expected a list", traceId: response.traceId)
        }
        return items.enumerated().compactMap { AgentLogEntry(json: $1, index: $0) }
    }

    /// `GET servers/{id}/agent-usage?from=&to=&agents=` (UTC days, `YYYY-MM-DD`), summed over
    /// `days` for one agent.
    func agentUsage(serverId: String, agentId: String, days: [String]) async throws -> AgentUsageSummary {
        let sorted = days.sorted()
        let path = "servers/\(Self.segment(serverId))/agent-usage"
        let query = [
            URLQueryItem(name: "from", value: sorted.first ?? ""),
            URLQueryItem(name: "to", value: sorted.last ?? ""),
            URLQueryItem(name: "agents", value: agentId),
        ]
        let response = try await client.send(.get(path, query: query, serverScope: .explicit(serverId)))
        return AgentUsageSummary.parse(response.data, agentId: agentId, days: Set(sorted))
    }

    /// `GET servers/{id}/agent-usage?from=&to=&agents=` for the Usage page (§19.3): every row of
    /// one agent over `from...to` (UTC days). 404 (flag off / not a member) and 403 throw.
    func agentUsageReport(serverId: String, agentId: String, from: String, to: String) async throws -> AgentUsageReport {
        let path = "servers/\(Self.segment(serverId))/agent-usage"
        let query = [
            URLQueryItem(name: "from", value: from),
            URLQueryItem(name: "to", value: to),
            URLQueryItem(name: "agents", value: agentId),
        ]
        let response = try await client.send(.get(path, query: query, serverScope: .explicit(serverId)))
        guard let report = AgentUsageReport.parse(response.data, agentId: agentId) else {
            throw APIError.decoding(path: "servers/{id}/agent-usage", detail: "expected an object", traceId: response.traceId)
        }
        return report
    }

    /// `GET reminders?ownerAgentId=&status=scheduled` (`{ reminders }`).
    func agentReminders(agentId: String) async throws -> [AgentReminder] {
        let query = [URLQueryItem(name: "ownerAgentId", value: agentId), URLQueryItem(name: "status", value: "scheduled")]
        let response = try await client.send(.get("reminders", query: query))
        return try ListEnvelope<AgentReminder>.decode(response.data, keys: ["reminders", "items"], path: "reminders", traceId: response.traceId)
    }
}

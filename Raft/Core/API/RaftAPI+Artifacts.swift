import Foundation

extension RaftAPI {
    private static let artifactSummariesChunkSize = 50
    private static let artifactMaxImageBytes = 8 * 1024 * 1024

    private static let allowedScreenshotMIMEs: Set<String> = [
        "image/png",
        "image/jpeg",
        "image/webp",
        "image/gif",
    ]

    private static let coverImageExtensionToMIME: [String: String] = [
        "png": "image/png",
        "jpg": "image/jpeg",
        "jpeg": "image/jpeg",
        "webp": "image/webp",
        "gif": "image/gif",
    ]

    // MARK: - Feature Flags

    func evaluateFeatureFlags(
        serverId: String,
        keys: [String],
        appVersion: String = AppInfo.current.version,
        buildNumber: String = AppInfo.current.build,
        buildType: String = AppInfo.current.buildType.lowercased()
    ) async throws -> [String: Bool] {
        guard !keys.isEmpty else { return [:] }
        let body = FeatureFlagEvaluateRequest(
            serverId: serverId,
            keys: keys,
            appVersion: appVersion,
            buildNumber: buildNumber,
            buildType: buildType
        )
        var request = try APIRequest.json("POST", "feature-flags/evaluate", body: body)
        request.serverScope = .explicit(serverId)
        let response = try await client.send(request, as: FeatureFlagEvaluateResponse.self)
        var result: [String: Bool] = [:]
        for eval in response.evaluations {
            result[eval.key] = eval.enabled
        }
        return result
    }

    // MARK: - Batch Summaries

    func artifactSummaries(
        serverId: String,
        refs: [ArtifactSummaryRef]
    ) async throws -> [ArtifactSummaryRef: ArtifactSummaryAnswer] {
        guard !refs.isEmpty else { return [:] }

        var uniqueRefs: [ArtifactSummaryRef] = []
        var seen: Set<String> = []
        for ref in refs {
            if seen.insert(ref.cacheKey).inserted {
                uniqueRefs.append(ref)
            }
        }

        struct BatchBody: Encodable {
            let kind: String
            let refs: [ArtifactSummaryRef]
        }

        var answers: [ArtifactSummaryRef: ArtifactSummaryAnswer] = [:]
        var index = 0
        while index < uniqueRefs.count {
            let end = min(index + Self.artifactSummariesChunkSize, uniqueRefs.count)
            let chunk = Array(uniqueRefs[index..<end])
            index = end

            var request = try APIRequest.json("POST", "objects/summaries", body: BatchBody(kind: "artifact", refs: chunk))
            request.serverScope = .explicit(serverId)
            let response = try await client.send(request)
            let json = JSONValue.parse(response.data)
            let rawItems = json?["summaries"]?.arrayValue ?? json?["results"]?.arrayValue ?? json?["items"]?.arrayValue ?? json?.arrayValue ?? []

            for (pos, item) in rawItems.enumerated() {
                let targetRef = Self.resolveSummaryRef(from: item, fallback: pos < chunk.count ? chunk[pos] : nil)
                guard let targetRef else { continue }
                answers[targetRef] = Self.parseSummaryAnswer(from: item)
            }
        }
        return answers
    }

    // MARK: - Dashboard & Conversation Artifacts

    func artifactsDashboard(
        serverId: String,
        query: ArtifactDashboardQuery = ArtifactDashboardQuery()
    ) async throws -> ArtifactDashboardResponse {
        try await client.send(
            .get("artifacts/dashboard/all", query: query.queryItems, serverScope: .explicit(serverId)),
            as: ArtifactDashboardResponse.self
        )
    }

    func artifactsDashboardAuthors(serverId: String, q: String? = nil) async throws -> [ArtifactActor] {
        let query = q.flatMap { $0.isEmpty ? nil : [URLQueryItem(name: "q", value: $0)] } ?? []
        let response = try await client.send(
            .get("artifacts/dashboard/authors", query: query, serverScope: .explicit(serverId))
        )
        return try ListEnvelope<ArtifactActor>.decode(
            response.data,
            keys: ["authors", "items", "rows"],
            path: "artifacts/dashboard/authors",
            traceId: response.traceId
        )
    }

    func artifactsDashboardConversations(
        serverId: String,
        q: String? = nil
    ) async throws -> [ArtifactDashboardConversation] {
        let query = q.flatMap { $0.isEmpty ? nil : [URLQueryItem(name: "q", value: $0)] } ?? []
        let response = try await client.send(
            .get("artifacts/dashboard/conversations", query: query, serverScope: .explicit(serverId))
        )
        return try ListEnvelope<ArtifactDashboardConversation>.decode(
            response.data,
            keys: ["conversations", "items", "rows"],
            path: "artifacts/dashboard/conversations",
            traceId: response.traceId
        )
    }

    func conversationArtifacts(
        serverId: String,
        channelId: String,
        cursor: String? = nil
    ) async throws -> ConversationArtifactsResponse {
        let query = cursor.flatMap { $0.isEmpty ? nil : [URLQueryItem(name: "cursor", value: $0)] } ?? []
        return try await client.send(
            .get("artifacts/conversations/\(Self.segment(channelId))", query: query, serverScope: .explicit(serverId)),
            as: ConversationArtifactsResponse.self
        )
    }

    // MARK: - Subscription & Settlement

    func setArtifactSubscription(
        serverId: String,
        id: String,
        following: Bool
    ) async throws -> ArtifactSubscriptionResponse {
        var request = APIRequest(
            method: following ? "PUT" : "DELETE",
            path: "artifacts/\(Self.segment(id))/subscription"
        )
        request.serverScope = .explicit(serverId)
        return try await client.send(request, as: ArtifactSubscriptionResponse.self)
    }

    func setArtifactSettled(
        serverId: String,
        id: String,
        settled: Bool
    ) async throws -> ArtifactSettlementResponse {
        var request = APIRequest(
            method: settled ? "POST" : "DELETE",
            path: "artifacts/\(Self.segment(id))/settle"
        )
        request.serverScope = .explicit(serverId)
        return try await client.send(request, as: ArtifactSettlementResponse.self)
    }

    // MARK: - Object Activity State

    func markObjectActivityRead(
        serverId: String,
        objectId: String,
        requestId: String? = nil
    ) async throws {
        struct Body: Encodable {
            let kind: String
            let objectId: String
        }
        var request = try APIRequest.json(
            "POST",
            "objects/activity/read",
            body: Body(kind: "artifact", objectId: objectId)
        )
        request.serverScope = .explicit(serverId)
        if let requestId, !requestId.isEmpty {
            request.headers["X-Raft-Client-Request-Id"] = requestId
        }
        _ = try await client.send(request)
    }

    func markObjectActivityDone(
        serverId: String,
        objectId: String,
        throughSeq: String? = nil,
        requestId: String? = nil
    ) async throws {
        struct Body: Encodable {
            let kind: String
            let objectId: String
            let throughSeq: String?
        }
        let seq = throughSeq.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        var request = try APIRequest.json(
            "POST",
            "objects/activity/done",
            body: Body(kind: "artifact", objectId: objectId, throughSeq: seq)
        )
        request.serverScope = .explicit(serverId)
        if let requestId, !requestId.isEmpty {
            request.headers["X-Raft-Client-Request-Id"] = requestId
        }
        _ = try await client.send(request)
    }

    func markObjectActivityUndone(
        serverId: String,
        objectId: String,
        requestId: String? = nil
    ) async throws {
        struct Body: Encodable {
            let kind: String
            let objectId: String
        }
        var request = try APIRequest.json(
            "POST",
            "objects/activity/undone",
            body: Body(kind: "artifact", objectId: objectId)
        )
        request.serverScope = .explicit(serverId)
        if let requestId, !requestId.isEmpty {
            request.headers["X-Raft-Client-Request-Id"] = requestId
        }
        _ = try await client.send(request)
    }

    // MARK: - Artifact Images

    func artifactScreenshotData(
        serverId: String,
        id: String,
        fileId: String
    ) async throws -> Data {
        let path = "objects/artifact/\(Self.segment(id))/files/\(Self.segment(fileId))"
        var request = APIRequest.get(path, serverScope: .explicit(serverId))
        request.headers["Accept"] = "image/*"
        let response = try await client.send(request)
        guard response.data.count <= Self.artifactMaxImageBytes else {
            throw APIError.decoding(path: path, detail: "image exceeds 8 MiB limit", traceId: response.traceId)
        }
        let mime = Self.normalizedContentType(response.header("Content-Type"))
        guard let mime, Self.allowedScreenshotMIMEs.contains(mime) else {
            throw APIError.decoding(path: path, detail: "unsupported image Content-Type: \(mime ?? "missing")", traceId: response.traceId)
        }
        return response.data
    }

    func artifactCoverImageData(
        serverId: String,
        id: String,
        path filePath: String,
        version: Int? = nil
    ) async throws -> Data {
        let trimmed = filePath.trimmingCharacters(in: .whitespacesAndNewlines)
        let components = trimmed.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard !components.isEmpty,
              !components.contains(".."),
              let filename = components.last,
              let dot = filename.lastIndex(of: ".") else {
            throw APIError.decoding(path: "artifacts/{id}/files/{path}", detail: "invalid cover image path", traceId: nil)
        }
        let ext = String(filename[filename.index(after: dot)...]).lowercased()
        guard let expectedMIME = Self.coverImageExtensionToMIME[ext] else {
            throw APIError.decoding(path: "artifacts/{id}/files/{path}", detail: "unsupported cover image extension: \(ext)", traceId: nil)
        }

        let encodedPath = components.map(Self.segment).joined(separator: "/")
        let route = "artifacts/\(Self.segment(id))/files/\(encodedPath)"
        let query = version.map { [URLQueryItem(name: "version", value: String($0))] } ?? []
        var request = APIRequest.get(route, query: query, serverScope: .explicit(serverId))
        request.headers["Accept"] = "image/*"
        let response = try await client.send(request)

        guard response.data.count <= Self.artifactMaxImageBytes else {
            throw APIError.decoding(path: route, detail: "image exceeds 8 MiB limit", traceId: response.traceId)
        }
        let actualMIME = Self.normalizedContentType(response.header("Content-Type"))
        guard actualMIME == expectedMIME else {
            throw APIError.decoding(
                path: route,
                detail: "Content-Type \(actualMIME ?? "missing") does not match expected \(expectedMIME)",
                traceId: response.traceId
            )
        }
        return response.data
    }

    // MARK: - App Hosts Discovery

    func fetchAppHosts() async -> Set<String> {
        var hosts: Set<String> = []
        if let fallbackHost = client.transport.environment().webURL.host?.lowercased(), !fallbackHost.isEmpty {
            hosts.insert(fallbackHost)
        }

        var request = APIRequest.get("public/client-config", serverScope: .none)
        request.authenticated = false
        guard let response = try? await client.send(request),
              let json = JSONValue.parse(response.data)?.objectValue else {
            return hosts
        }

        let stringKeys = ["webUrl", "webOrigin", "appUrl", "appOrigin", "webHost", "appHost"]
        for key in stringKeys {
            if let value = json[key]?.stringValue, let host = Self.extractHost(from: value) {
                hosts.insert(host)
            }
        }
        let arrayKeys = ["appHosts", "webHosts", "webOrigins", "appOrigins"]
        for key in arrayKeys {
            if let values = json[key]?.arrayValue {
                for val in values {
                    if let str = val.stringValue, let host = Self.extractHost(from: str) {
                        hosts.insert(host)
                    }
                }
            }
        }
        return hosts
    }

    // MARK: - Private Helpers

    private static func resolveSummaryRef(from item: JSONValue, fallback: ArtifactSummaryRef?) -> ArtifactSummaryRef? {
        if let refObj = item["ref"]?.objectValue,
           let id = refObj["id"]?.stringValue, !id.isEmpty {
            let version = refObj["version"]?.int64Value.flatMap { Int(exactly: $0) }
            return ArtifactSummaryRef(id: id, version: version)
        }
        if let id = item["id"]?.stringValue, !id.isEmpty {
            let version = item["version"]?.int64Value.flatMap { Int(exactly: $0) }
            return ArtifactSummaryRef(id: id, version: version)
        }
        return fallback
    }

    private static func parseSummaryAnswer(from item: JSONValue) -> ArtifactSummaryAnswer {
        if item["ok"]?.boolValue == true {
            if let cardValue = item["summary"] ?? item["card"] ?? item["artifact"],
               let card = try? cardValue.decode(ArtifactCard.self) {
                return .ok(card)
            }
            return .unavailable
        }
        let reason = (item["reason"]?.stringValue ?? item["status"]?.stringValue ?? "").lowercased()
        switch reason {
        case "ok":
            if let cardValue = item["summary"] ?? item["card"] ?? item["artifact"],
               let card = try? cardValue.decode(ArtifactCard.self) {
                return .ok(card)
            }
            if let card = try? item.decode(ArtifactCard.self) {
                return .ok(card)
            }
            return .unavailable
        case "deleted":
            if let deletedValue = item["deleted"],
               let info = try? deletedValue.decode(ArtifactDeletedInfo.self),
               !info.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return .deleted(info)
            }
            return .unavailable
        default:
            return .unavailable
        }
    }

    private static func normalizedContentType(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let mediaType = raw.split(separator: ";", maxSplits: 1).first?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        return (mediaType?.isEmpty == false) ? mediaType : nil
    }

    private static func extractHost(from raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.contains("://") {
            return URLComponents(string: trimmed)?.host?.lowercased()
        }
        return URLComponents(string: "https://\(trimmed)")?.host?.lowercased()
    }
}

import Foundation

/// Thread-safe owner for an isolated `URLSession` so late HTTP/WebSocket/download task creation
/// after `invalidate()` fails cleanly instead of throwing an Obj-C `NSGenericException`.
final class ManagedURLSession: @unchecked Sendable {
    private final class TaskBox: @unchecked Sendable {
        private let lock = NSLock()
        private var task: URLSessionTask?
        private var cancelled = false

        func set(_ newTask: URLSessionTask) {
            let shouldCancel: Bool = lock.withLock {
                task = newTask
                return cancelled
            }
            if shouldCancel { newTask.cancel() }
        }

        func cancel() {
            let current: URLSessionTask? = lock.withLock {
                cancelled = true
                return task
            }
            current?.cancel()
        }
    }

    let session: URLSession
    private let ownsSession: Bool
    private let lock = NSLock()
    private var invalidated = false

    init(session: URLSession, ownsSession: Bool) {
        self.session = session
        self.ownsSession = ownsSession
    }

    var isInvalidated: Bool {
        lock.withLock { invalidated }
    }

    func makeWebSocketTask(with request: URLRequest) -> URLSessionWebSocketTask? {
        lock.withLock {
            guard !invalidated else { return nil }
            return session.webSocketTask(with: request)
        }
    }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        let taskBox = TaskBox()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let task: URLSessionDataTask? = lock.withLock {
                    guard !invalidated else { return nil }
                    let created = session.dataTask(with: request) { data, response, error in
                        if let error {
                            continuation.resume(throwing: error)
                        } else if let data, let response {
                            continuation.resume(returning: (data, response))
                        } else {
                            continuation.resume(throwing: URLError(.unknown))
                        }
                    }
                    created.resume()
                    return created
                }
                if let task {
                    taskBox.set(task)
                } else {
                    continuation.resume(throwing: URLError(.cancelled))
                }
            }
        } onCancel: {
            taskBox.cancel()
        }
    }

    /// Downloads `request` and invokes `moveTo` synchronously inside the completion handler before
    /// `URLSession` removes its temporary download file.
    func download(
        for request: URLRequest,
        moveTo destination: @escaping @Sendable (URL, URLResponse) throws -> URL
    ) async throws -> (URL, URLResponse) {
        let taskBox = TaskBox()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let task: URLSessionDownloadTask? = lock.withLock {
                    guard !invalidated else { return nil }
                    let created = session.downloadTask(with: request) { temporary, response, error in
                        if let error {
                            continuation.resume(throwing: error)
                        } else if let temporary, let response {
                            do {
                                let moved = try destination(temporary, response)
                                continuation.resume(returning: (moved, response))
                            } catch {
                                continuation.resume(throwing: error)
                            }
                        } else {
                            continuation.resume(throwing: URLError(.unknown))
                        }
                    }
                    created.resume()
                    return created
                }
                if let task {
                    taskBox.set(task)
                } else {
                    continuation.resume(throwing: URLError(.cancelled))
                }
            }
        } onCancel: {
            taskBox.cancel()
        }
    }

    func invalidate() {
        let shouldInvalidate: Bool = lock.withLock {
            let run = ownsSession && !invalidated
            invalidated = true
            return run
        }
        if shouldInvalidate {
            session.invalidateAndCancel()
        }
    }
}

/// The core for one account/environment: session, isolated HTTP/WebSocket URLSession, auth and API.
/// Built again when the account or environment changes, so nothing (tokens, cookies, HTTP caches,
/// sockets) crosses accounts or deployments.
struct CoreServices: Sendable {
    let environment: RaftEnvironment
    let appInfo: AppInfo
    private let managedSession: ManagedURLSession
    var urlSession: URLSession { managedSession.session }
    let session: SessionManager
    let http: RaftHTTPClient
    let auth: AuthService
    let api: RaftAPI

    /// An isolated `URLSession` with no shared cookies and no shared HTTP cache.
    static func makeIsolatedURLSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: configuration)
    }

    static func make(
        environment: RaftEnvironment,
        sessionKey: String? = nil,
        persistsToStore: Bool = true,
        appInfo: AppInfo = .current,
        secure: any SecureStore = KeychainStore(),
        transport: HTTPTransport? = nil,
        urlSession: URLSession? = nil
    ) -> CoreServices {
        let resolvedSession = urlSession ?? makeIsolatedURLSession()
        let ownsSession = urlSession == nil
        let managedSession = ManagedURLSession(session: resolvedSession, ownsSession: ownsSession)
        let resolvedTransport = transport ?? HTTPTransport(appInfo: appInfo, environment: { environment }) { request in
            try await managedSession.data(for: request)
        }
        let session = SessionManager(
            environment: environment,
            sessionKey: sessionKey,
            persistsToStore: persistsToStore,
            store: SessionVault(secure: secure),
            refresher: HTTPTokenRefresher(transport: resolvedTransport)
        )
        let http = RaftHTTPClient(transport: resolvedTransport, credentials: session)
        return CoreServices(
            environment: environment,
            appInfo: appInfo,
            managedSession: managedSession,
            session: session,
            http: http,
            auth: AuthService(client: http, session: session, appInfo: appInfo),
            api: RaftAPI(client: http)
        )
    }

    /// Releases the isolated `URLSession` created for this core (safe to call on switch / sign-out).
    func invalidateSession() {
        managedSession.invalidate()
    }

    /// A realtime client for `serverId` on this environment's socket origin, using the same
    /// isolated `URLSession` by default.
    func makeRealtime(serverId: String, connector: (any WebSocketConnector)? = nil) -> RealtimeClient {
        let managed = managedSession
        let resolvedConnector = connector ?? URLSessionWebSocketConnector(taskFactory: { request in
            managed.makeWebSocketTask(with: request)
        })
        return RealtimeClient(
            config: .init(socketBaseURL: environment.socketBaseURL, serverId: serverId, appInfo: appInfo),
            tokens: session,
            connector: resolvedConnector
        )
    }
}

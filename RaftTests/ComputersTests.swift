import Foundation
import Testing
@testable import Raft

// MARK: Computers (§22) tests

struct ComputerModelDecodingTests {
    @Test func decodesMachinesEnvelopeAndFields() throws {
        let json = """
        {
          "machines": [
            {
              "id": "m-1",
              "name": "Mac Studio",
              "status": "online",
              "statusVersion": 7,
              "runtimes": ["claude", "codex"],
              "runtimeVersions": { "claude": "1.0.50", "codex": "0.3.1" },
              "hostname": "studio.local",
              "os": "darwin",
              "osRelease": "macOS 15.4",
              "deviceClass": "desktop",
              "computerVersion": "0.18.2",
              "isComputer": true,
              "controlledByCurrentUser": true,
              "agentCount": 3,
              "diskStatus": { "availableBytes": 5000000000, "totalBytes": 100000000000 },
              "memoryStatus": { "availableBytes": 16000000000, "totalBytes": 64000000000 },
              "owner": { "id": "u-1", "name": "alice", "displayName": "Alice" },
              "computerUpgradeAvailable": true,
              "remoteUpgradeSupported": true,
              "upgradeScope": { "ok": true },
              "computerBroadcastPolicy": { "eligibility": "eligible", "targetVersion": "0.19.0" },
              "attention": {
                "count": 2,
                "items": [
                  { "code": "computer_update_available", "action": "update_computer" },
                  { "code": "runtime_auth_missing", "resource": "codex", "action": "sign_in" }
                ],
                "waitingAgents": 0
              }
            }
          ],
          "latestComputerVersion": "0.19.0"
        }
        """
        let response = try JSONDecoder().decode(ComputersListResponse.self, from: Data(json.utf8))
        #expect(response.latestComputerVersion == "0.19.0")
        #expect(response.machines.count == 1)
        let m = response.machines[0]
        #expect(m.id == "m-1")
        #expect(m.visibleName == "Mac Studio")
        #expect(m.isOnline)
        #expect(m.statusVersion == 7)
        #expect(m.agentCount == 3)
        #expect(m.diskStatus?.isLowDisk == true)
        #expect(m.memoryStatus?.usedPercent == 75)
        #expect(m.owner?.visibleName == "Alice")
        #expect(m.owner?.handle == "@alice")
        #expect(m.heroSubtitle == "macOS 15.4 · studio.local")
        #expect(m.deviceSymbol == "desktopcomputer")
    }

    @Test func decodesRuntimeUpgradeResults() {
        let upgraded = ComputerRuntimeUpgradeResult.decode(from: Data(#"{"result":{"kind":"upgraded","from":"1.0.1","to":"1.0.2"}}"#.utf8))
        #expect(upgraded == .upgraded(from: "1.0.1", to: "1.0.2"))

        let current = ComputerRuntimeUpgradeResult.decode(from: Data(#"{"result":{"kind":"current","version":"1.0.2"}}"#.utf8))
        #expect(current == .current(version: "1.0.2"))

        let failed = ComputerRuntimeUpgradeResult.decode(from: Data(#"{"result":{"kind":"failed","exitCode":1}}"#.utf8))
        #expect(failed == .failed(exitCode: 1))
    }
}

struct ComputerPermissionsTests {
    @Test func guestCannotViewMachines() {
        #expect(!ComputerPermissions.canViewMachines(serverRole: "guest"))
        #expect(ComputerPermissions.canViewMachines(serverRole: "member"))
        #expect(ComputerPermissions.canViewMachines(serverRole: "admin"))
        #expect(ComputerPermissions.canViewMachines(serverRole: "owner"))
    }

    @Test func controlRequiresAdminRoleOrControlledByCurrentUser() {
        let owned = ComputerMachine(id: "m-1", status: "online", isComputer: true, controlledByCurrentUser: true)
        let foreign = ComputerMachine(id: "m-2", status: "online", isComputer: true, controlledByCurrentUser: false)

        #expect(ComputerPermissions.canControl(machine: owned, serverRole: "member"))
        #expect(!ComputerPermissions.canControl(machine: foreign, serverRole: "member"))
        #expect(ComputerPermissions.canControl(machine: foreign, serverRole: "admin"))
        #expect(ComputerPermissions.canControl(machine: foreign, serverRole: "owner"))

        let offlineOwned = ComputerMachine(id: "m-3", status: "offline", isComputer: true, controlledByCurrentUser: true)
        #expect(!ComputerPermissions.canAct(machine: offlineOwned, serverRole: "owner"))

        let legacyDaemon = ComputerMachine(id: "m-4", status: "online", isComputer: false, controlledByCurrentUser: true)
        #expect(!ComputerPermissions.canAct(machine: legacyDaemon, serverRole: "owner"))
    }
}

struct ComputerAttentionTests {
    @Test func priorityOrderFollowsSpec() {
        let lowDisk = ComputerResourceStatus(availableBytes: 5, totalBytes: 100)
        let machine = ComputerMachine(
            id: "m-1",
            status: "online",
            diskStatus: lowDisk,
            attention: ComputerAttention(
                count: 2,
                items: [
                    ComputerAttentionItem(code: "computer_update_available", action: "update_computer"),
                    ComputerAttentionItem(code: "runtime_auth_missing", resource: "claude", action: "sign_in")
                ]
            )
        )
        let summary = ComputerAttentionResolver.resolve(machine: machine, canControl: true)
        #expect(summary != nil)
        #expect(summary?.primaryText == "Claude Code signed out")
        #expect(summary?.extraCount == 2) // 2 attention items + 1 low disk = 3 total -> +2
        #expect(summary?.formattedLine == "Claude Code signed out · +2")
    }

    @Test func lowDiskIgnoredWhenCannotControl() {
        let lowDisk = ComputerResourceStatus(availableBytes: 5, totalBytes: 100)
        let machine = ComputerMachine(id: "m-1", status: "online", diskStatus: lowDisk)
        #expect(ComputerAttentionResolver.needsAttention(machine: machine, canControl: true))
        #expect(!ComputerAttentionResolver.needsAttention(machine: machine, canControl: false))
    }

    @Test func memberActionOnlyFallbackShowsActorName() {
        let machine = ComputerMachine(
            id: "m-1",
            status: "online",
            attention: ComputerAttention(
                count: 1,
                items: [ComputerAttentionItem(code: nil, actor: "computer_owner", actorName: "Alice", action: "fix")]
            )
        )
        let summary = ComputerAttentionResolver.resolve(machine: machine, canControl: false)
        #expect(summary?.primaryText == "Needs attention · Alice can fix it")
        #expect(summary?.extraCount == 0)
    }

    @Test func offlineMachineHasNoAttention() {
        let machine = ComputerMachine(
            id: "m-1",
            status: "offline",
            attention: ComputerAttention(count: 1, items: [ComputerAttentionItem(code: "computer_too_old")])
        )
        #expect(!ComputerAttentionResolver.needsAttention(machine: machine, canControl: true))
        #expect(ComputerAttentionResolver.resolve(machine: machine, canControl: true) == nil)
    }
}

struct ComputerUpdateEligibilityTests {
    @Test func decisionOrderMatchesWeb() {
        // 1. versionGate reinstall wins over everything
        let reinstall = ComputerMachine(
            id: "m-1",
            status: "online",
            versionGate: ComputerVersionGate(action: "reinstall"),
            computerUpgradeAvailable: true,
            upgradeRequest: ComputerUpgradeRequest(id: "r1", targetVersion: "0.20.0", state: "pending"),
            remoteUpgradeSupported: true
        )
        #expect(ComputerUpdateEligibility.evaluate(machine: reinstall, latestComputerVersion: "0.20.0") == .reinstall)

        // 2. Pending upgradeRequest wins over managedByDesktop
        let upgrading = ComputerMachine(
            id: "m-2",
            status: "online",
            computerUpgradeAvailable: true,
            computerBroadcastPolicy: ComputerBroadcastPolicy(reasonCode: "managed_by_desktop"),
            upgradeRequest: ComputerUpgradeRequest(id: "r2", targetVersion: "0.20.0", state: "pending")
        )
        #expect(ComputerUpdateEligibility.evaluate(machine: upgrading, latestComputerVersion: "0.20.0") == .upgrading(targetVersion: "0.20.0"))

        // 3. Managed by Desktop
        let desktop = ComputerMachine(
            id: "m-3",
            status: "online",
            computerUpgradeAvailable: true,
            computerBroadcastPolicy: ComputerBroadcastPolicy(reasonCode: "managed_by_desktop")
        )
        #expect(ComputerUpdateEligibility.evaluate(machine: desktop, latestComputerVersion: "0.20.0") == .managedByDesktop)

        // 4. POST refusal (system service)
        let normal = ComputerMachine(
            id: "m-4",
            status: "online",
            computerUpgradeAvailable: true,
            computerBroadcastPolicy: ComputerBroadcastPolicy(eligibility: "eligible", targetVersion: "0.20.0"),
            upgradeScope: ComputerUpgradeScope(ok: true),
            remoteUpgradeSupported: true
        )
        #expect(ComputerUpdateEligibility.evaluate(machine: normal, latestComputerVersion: "0.20.0", refusal: .systemService) == .systemService(targetVersion: "0.20.0"))

        // 5. remoteUpgradeSupported == false -> manual
        let unsupported = ComputerMachine(
            id: "m-5",
            status: "online",
            computerUpgradeAvailable: true,
            remoteUpgradeSupported: false
        )
        #expect(ComputerUpdateEligibility.evaluate(machine: unsupported, latestComputerVersion: "0.20.0") == .manualUpgrade(targetVersion: "0.20.0"))

        // 6. upgradeScope.ok == false -> system service
        let badScope = ComputerMachine(
            id: "m-6",
            status: "online",
            computerUpgradeAvailable: true,
            upgradeScope: ComputerUpgradeScope(ok: false),
            remoteUpgradeSupported: true
        )
        #expect(ComputerUpdateEligibility.evaluate(machine: badScope, latestComputerVersion: "0.20.0") == .systemService(targetVersion: "0.20.0"))

        // 7. Broadcast platform_held -> manual
        let held = ComputerMachine(
            id: "m-7",
            status: "online",
            computerUpgradeAvailable: true,
            computerBroadcastPolicy: ComputerBroadcastPolicy(targetVersion: "0.20.0", reasonCode: "platform_held"),
            remoteUpgradeSupported: true
        )
        #expect(ComputerUpdateEligibility.evaluate(machine: held, latestComputerVersion: "0.20.0") == .manualUpgrade(targetVersion: "0.20.0"))

        // 8. One-click eligible
        #expect(ComputerUpdateEligibility.evaluate(machine: normal, latestComputerVersion: "0.20.0") == .oneClick(targetVersion: "0.20.0"))

        // 9. Up to date
        let upToDate = ComputerMachine(id: "m-8", status: "online", computerUpgradeAvailable: false)
        #expect(ComputerUpdateEligibility.evaluate(machine: upToDate, latestComputerVersion: "0.20.0") == .upToDate)
    }

    @Test func upgradeStepDerivation() {
        let draining = ComputerUpgradeRequest(id: "1", targetVersion: "0.20.0", state: "pending", phase: "draining", drainingAgentIds: ["a1", "a2"])
        #expect(ComputerUpgradeStep.derive(request: draining, isOnline: true, sawOffline: false) == .finishWork(waitingAgents: 2))

        let installing = ComputerUpgradeRequest(id: "2", targetVersion: "0.20.0", state: "pending", phase: "installing")
        #expect(ComputerUpgradeStep.derive(request: installing, isOnline: true, sawOffline: false) == .install)
        #expect(ComputerUpgradeStep.derive(request: installing, isOnline: false, sawOffline: true) == .reconnect)
    }
}

@MainActor
struct ComputersStoreTests {
    private func makeStore(role: String = "owner", readOnly: Bool = false) -> ComputersStore {
        let store = ComputersStore(
            api: nil,
            serverId: "srv-1",
            currentUserId: "u-1",
            preferences: .inMemory(readOnly: readOnly)
        )
        store.serverRole = role
        return store
    }

    @Test func groupsAndActionableAttentionCount() {
        let store = makeStore(role: "member")
        let mAttentionControlled = ComputerMachine(
            id: "m-1",
            name: "Alpha",
            status: "online",
            controlledByCurrentUser: true,
            attention: ComputerAttention(count: 1, items: [ComputerAttentionItem(code: "computer_update_available")])
        )
        let mAttentionForeign = ComputerMachine(
            id: "m-2",
            name: "Beta",
            status: "online",
            controlledByCurrentUser: false,
            attention: ComputerAttention(count: 1, items: [ComputerAttentionItem(actorName: "Admin", action: "fix")])
        )
        let mOnline = ComputerMachine(id: "m-3", name: "Gamma", status: "online")
        let mOffline = ComputerMachine(id: "m-4", name: "Delta", status: "offline")

        store.applyLoaded(ComputersListResponse(machines: [mOffline, mOnline, mAttentionForeign, mAttentionControlled]))

        #expect(store.groups.map(\.kind) == [.attention, .online, .offline])
        #expect(store.groups[0].machines.map(\.id) == ["m-1", "m-2"])
        // Only m-1 is controlled by the member, so actionableAttentionCount is 1 (not 2).
        #expect(store.actionableAttentionCount == 1)
    }

    @Test func applyStatusDropsStaleStatusVersion() {
        let store = makeStore()
        store.applyLoaded(ComputersListResponse(machines: [
            ComputerMachine(id: "m-1", name: "Box", status: "online", statusVersion: 5)
        ]))

        store.applyStatus(machineId: "m-1", status: "offline", statusVersion: 4)
        #expect(store.machine("m-1")?.isOnline == true)
        #expect(store.machine("m-1")?.statusVersion == 5)

        store.applyStatus(machineId: "m-1", status: "offline", statusVersion: 6)
        #expect(store.machine("m-1")?.isOnline == false)
        #expect(store.machine("m-1")?.statusVersion == 6)
    }

    @Test func readOnlyRefusesRestartAndUpgrade() async {
        let store = makeStore(readOnly: true)
        store.applyLoaded(ComputersListResponse(machines: [
            ComputerMachine(id: "m-1", name: "Box", status: "online", isComputer: true, controlledByCurrentUser: true)
        ]))

        do {
            try await store.restart(machineId: "m-1")
            Issue.record("Expected readOnly error")
        } catch let error as StoreError {
            #expect(error == .readOnly)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }

        do {
            try await store.upgrade(machineId: "m-1", targetVersion: "0.20.0")
            Issue.record("Expected readOnly error")
        } catch let error as StoreError {
            #expect(error == .readOnly)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test func actionErrorToastMapping() {
        let offline = APIError.http(status: 409, body: ServerErrorBody.parse(Data(#"{"code":"computer_offline"}"#.utf8)), traceId: nil)
        #expect(ComputersStore.actionErrorToast(error: offline, action: "restart", machineName: "Mac Mini", ownerName: "Alice") == "Couldn’t restart Mac Mini. It went offline.")

        let forbidden = APIError.http(status: 403, body: ServerErrorBody.parse(Data(#"{"code":"insufficient_role"}"#.utf8)), traceId: nil)
        #expect(ComputersStore.actionErrorToast(error: forbidden, action: "restart", machineName: "Mac Mini", ownerName: "Alice") == "Only admins and Alice can do this.")

        let rateLimited = APIError.http(status: 429, body: ServerErrorBody.parse(Data(#"{"code":"rate_limited"}"#.utf8)), traceId: nil)
        #expect(ComputersStore.actionErrorToast(error: rateLimited, action: "update", machineName: "Mac Mini", ownerName: nil) == "Too many requests. Try again in a minute.")
    }
}

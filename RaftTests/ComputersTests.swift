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

    @Test func applyLoadedAndUpgradeRequestRecognizeDoneAndSucceededLate() {
        let store = makeStore()
        let pending = ComputerUpgradeRequest(id: "req-1", targetVersion: "1.25.19", state: "pending", phase: "installing")
        store.applyLoaded(ComputersListResponse(machines: [
            ComputerMachine(id: "m-1", name: "Studio", status: "online", computerVersion: "1.25.18", upgradeRequest: pending),
            ComputerMachine(id: "m-2", name: "Mini", status: "online", computerVersion: "1.25.18", upgradeRequest: pending)
        ]))

        // applyLoaded transition: pending -> done
        let done = ComputerUpgradeRequest(id: "req-1", targetVersion: "1.25.19", state: "done")
        store.applyLoaded(ComputersListResponse(machines: [
            ComputerMachine(id: "m-1", name: "Studio", status: "online", computerVersion: "1.25.19", upgradeRequest: done),
            ComputerMachine(id: "m-2", name: "Mini", status: "online", computerVersion: "1.25.18", upgradeRequest: pending)
        ]))
        #expect(store.recentlyUpdated["m-1"] == "1.25.19")
        #expect(store.recentlyUpdated["m-2"] == nil)

        // applyUpgradeRequest transition: pending -> succeeded_late
        let late = ComputerUpgradeRequest(id: "req-1", targetVersion: "1.25.19", state: "succeeded_late")
        store.applyUpgradeRequest(machineId: "m-2", request: late)
        #expect(store.recentlyUpdated["m-2"] == "1.25.19")
    }
}

struct ComputerUpgradeOutcomeTests {
    @Test func upgradeRequestOutcomeClassification() {
        for state in ["done", "DONE", "succeeded_late", "Succeeded_Late", "succeeded", "completed", "applied"] {
            let req = ComputerUpgradeRequest(id: "1", targetVersion: "1.25.19", state: state)
            #expect(req.isSucceeded == true, "Expected \(state) to be succeeded")
            #expect(req.isFailed == false, "Expected \(state) not to be failed")
            #expect(req.isPending == false)
        }

        for state in ["failed", "FAILED", "no_response", "No_Response", "timed_out", "TIMED_OUT"] {
            let req = ComputerUpgradeRequest(id: "2", targetVersion: "1.25.19", state: state)
            #expect(req.isFailed == true, "Expected \(state) to be failed")
            #expect(req.isSucceeded == false)
            #expect(req.isPending == false)
        }

        for state in ["pending", "", "cancelled", "canceled", "unknown_future_state"] {
            let req = ComputerUpgradeRequest(id: "3", targetVersion: "1.25.19", state: state)
            #expect(req.isFailed == false, "Expected \(state) not to be failed")
            #expect(req.isSucceeded == false, "Expected \(state) not to be succeeded")
        }
    }

    @Test func semverAndIsOutcomeStillTrue() {
        let failed = ComputerUpgradeRequest(id: "1", targetVersion: "1.25.19", state: "failed")
        #expect(failed.isOutcomeStillTrue(currentVersion: "1.25.18") == true)
        #expect(failed.isOutcomeStillTrue(currentVersion: "v1.25.18") == true)
        #expect(failed.isOutcomeStillTrue(currentVersion: "V1.25.18+build.42") == true)
        #expect(failed.isOutcomeStillTrue(currentVersion: "1.25.19") == false)
        #expect(failed.isOutcomeStillTrue(currentVersion: "v1.25.19") == false)
        #expect(failed.isOutcomeStillTrue(currentVersion: "1.25.20") == false)
        #expect(failed.isOutcomeStillTrue(currentVersion: nil) == false)
        #expect(failed.isOutcomeStillTrue(currentVersion: "") == false)
        #expect(failed.isOutcomeStillTrue(currentVersion: "not-a-semver") == false)

        // Target with v prefix and build metadata
        let vTarget = ComputerUpgradeRequest(id: "2", targetVersion: "v1.25.19+sha.abc", state: "no_response")
        #expect(vTarget.isOutcomeStillTrue(currentVersion: "1.25.18") == true)
        #expect(vTarget.isOutcomeStillTrue(currentVersion: "1.25.19") == false)

        // Invalid target
        let badTarget = ComputerUpgradeRequest(id: "3", targetVersion: "1.25", state: "failed")
        #expect(badTarget.isOutcomeStillTrue(currentVersion: "1.24.0") == false)

        // Prerelease ordering: prerelease < release, numeric < lexical, numeric compared as integers
        let releaseTarget = ComputerUpgradeRequest(id: "4", targetVersion: "1.25.19", state: "timed_out")
        #expect(releaseTarget.isOutcomeStillTrue(currentVersion: "1.25.19-rc.1") == true)

        let preTarget = ComputerUpgradeRequest(id: "5", targetVersion: "1.25.19-rc.10", state: "failed")
        #expect(preTarget.isOutcomeStillTrue(currentVersion: "1.25.19-rc.2") == true)
        #expect(preTarget.isOutcomeStillTrue(currentVersion: "1.25.19-beta.1") == true)
        #expect(preTarget.isOutcomeStillTrue(currentVersion: "1.25.19-rc.10") == false)
        #expect(preTarget.isOutcomeStillTrue(currentVersion: "1.25.19") == false)

        #expect(ComputerSemver.compare("1.0.0-1", "1.0.0-alpha") == -1)
        #expect(ComputerSemver.compare("1.0.0-alpha", "1.0.0-alpha.1") == -1)
        #expect(ComputerSemver.compare("1.0.0-alpha.1", "1.0.0-alpha.beta") == -1)

        // Non-failed states always return false even when current < target
        let doneReq = ComputerUpgradeRequest(id: "6", targetVersion: "1.25.19", state: "done")
        #expect(doneReq.isOutcomeStillTrue(currentVersion: "1.25.18") == false)
        let pendingReq = ComputerUpgradeRequest(id: "7", targetVersion: "1.25.19", state: "pending")
        #expect(pendingReq.isOutcomeStillTrue(currentVersion: "1.25.18") == false)
    }

    @Test func shouldShowFailureBannerGating() {
        let activeFailure = ComputerUpgradeRequest(id: "1", targetVersion: "1.25.19", state: "failed")
        let staleFailure = ComputerUpgradeRequest(id: "2", targetVersion: "1.25.18", state: "failed")
        let doneReq = ComputerUpgradeRequest(id: "3", targetVersion: "1.25.19", state: "done")
        let lateReq = ComputerUpgradeRequest(id: "4", targetVersion: "1.25.19", state: "succeeded_late")

        func machine(version: String?, req: ComputerUpgradeRequest?) -> ComputerMachine {
            ComputerMachine(id: "m-1", name: "Mac Studio", status: "online", computerVersion: version, upgradeRequest: req)
        }

        // Done / succeeded_late never show failure banner
        #expect(!ComputerUpdateEligibility.shouldShowFailureBanner(
            machine: machine(version: "1.25.18", req: doneReq),
            eligibility: .oneClick(targetVersion: "1.25.19"),
            canControl: true
        ))
        #expect(!ComputerUpdateEligibility.shouldShowFailureBanner(
            machine: machine(version: "1.25.18", req: lateReq),
            eligibility: .oneClick(targetVersion: "1.25.19"),
            canControl: true
        ))

        // Hidden for .upToDate, .managedByDesktop, .upgrading
        #expect(!ComputerUpdateEligibility.shouldShowFailureBanner(
            machine: machine(version: "1.25.18", req: activeFailure),
            eligibility: .upToDate,
            canControl: true
        ))
        #expect(!ComputerUpdateEligibility.shouldShowFailureBanner(
            machine: machine(version: "1.25.18", req: activeFailure),
            eligibility: .managedByDesktop,
            canControl: true
        ))
        #expect(!ComputerUpdateEligibility.shouldShowFailureBanner(
            machine: machine(version: "1.25.18", req: activeFailure),
            eligibility: .upgrading(targetVersion: "1.25.19"),
            canControl: true
        ))

        // Hidden when currentVersion >= failed targetVersion (stale)
        #expect(!ComputerUpdateEligibility.shouldShowFailureBanner(
            machine: machine(version: "1.25.19", req: activeFailure),
            eligibility: .oneClick(targetVersion: "1.25.20"),
            canControl: true
        ))
        #expect(!ComputerUpdateEligibility.shouldShowFailureBanner(
            machine: machine(version: "1.25.19", req: staleFailure),
            eligibility: .manualUpgrade(targetVersion: "1.25.20"),
            canControl: true
        ))

        // Hidden when canControl == false
        #expect(!ComputerUpdateEligibility.shouldShowFailureBanner(
            machine: machine(version: "1.25.18", req: activeFailure),
            eligibility: .oneClick(targetVersion: "1.25.19"),
            canControl: false
        ))

        // Shown for active failure + eligible update states + canControl == true
        for eligibility in [
            ComputerUpdateEligibility.oneClick(targetVersion: "1.25.19"),
            .manualUpgrade(targetVersion: "1.25.19"),
            .systemService(targetVersion: "1.25.19"),
            .reinstall
        ] {
            #expect(ComputerUpdateEligibility.shouldShowFailureBanner(
                machine: machine(version: "1.25.18", req: activeFailure),
                eligibility: eligibility,
                canControl: true
            ))
        }
    }

    @Test func inlineCodeSegmentsParser() {
        let english = InlineCodeText.segments(
            "Still on v1.25.18. On my_mac_studio, run `raft-computer status` to check, then tap Update to try again."
        )
        #expect(english.count == 3)
        #expect(english[0].text == "Still on v1.25.18. On my_mac_studio, run ")
        #expect(english[0].isCode == false)
        #expect(english[1].text == "raft-computer status")
        #expect(english[1].isCode == true)
        #expect(english[2].text == " to check, then tap Update to try again.")
        #expect(english[2].isCode == false)

        let chinese = InlineCodeText.segments(
            "当前仍是 v1.25.18。请在 my_mac_studio 上运行 `raft-computer status` 查看，然后点“更新”重试。"
        )
        #expect(chinese.count == 3)
        #expect(chinese[0].text == "当前仍是 v1.25.18。请在 my_mac_studio 上运行 ")
        #expect(chinese[0].isCode == false)
        #expect(chinese[1].text == "raft-computer status")
        #expect(chinese[1].isCode == true)
        #expect(chinese[2].text == " 查看，然后点“更新”重试。")
        #expect(chinese[2].isCode == false)

        let unmatched = InlineCodeText.segments("Run `raft-computer status without closing")
        #expect(unmatched.count == 1)
        #expect(unmatched[0].text == "Run `raft-computer status without closing")
        #expect(unmatched[0].isCode == false)

        let emptyTicks = InlineCodeText.segments("Keep `` literal and `ok` code")
        #expect(emptyTicks.count == 3)
        #expect(emptyTicks[0].text == "Keep `` literal and ")
        #expect(emptyTicks[0].isCode == false)
        #expect(emptyTicks[1].text == "ok")
        #expect(emptyTicks[1].isCode == true)
        #expect(emptyTicks[2].text == " code")
        #expect(emptyTicks[2].isCode == false)

        let shortCmd = InlineCodeText.nonBreakingCodeSpan("raft-computer status")
        #expect(shortCmd == "raft\u{2060}-\u{2060}computer\u{00A0}status")

        let longCmd = String(repeating: "a-b ", count: 12)
        #expect(InlineCodeText.nonBreakingCodeSpan(longCmd) == longCmd)
    }
}

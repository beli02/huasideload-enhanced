import Foundation

// Router-owned outbound path. PlatformFeature forwards this to the existing WatchAppBridge;
// tests replace it with a recorder. Data is already serialized and size-checked.
@MainActor
protocol PlatformOutbound: AnyObject {
    func sendPlatformMessage(_ data: Data, to package: String, timeoutMillis: Int) async -> Bool
}

// Routes incoming platform requests to registered services, enforcing verified identity,
// per-app grants, one coordinated deadline, bounded inbox, session/epoch freshness,
// duplicate-command protection and exact UTF-8 size limits.
@MainActor
final class ServiceRouter {
    let registry: ServiceRegistry
    let permissions: PermissionStore
    let clock: PlatformClock
    let knownPackages: Set<String>
    var identityVerifier: AppIdentityVerifier
    weak var outbound: PlatformOutbound?
    var log: (LogKind, String) -> Void

    private static let inboxCapacity = 8
    // A slow service (e.g. an external API request) may occupy at most this many inbox slots,
    // leaving the rest of the per-package inbox available to unrelated services.
    private static let serviceInboxCapacity = 4
    private static let dedupeTTLMillis: Int64 = 10 * 60 * 1000
    private static let maxDedupeEntries = 128
    private static let maxRetiredSessions = 32

    private final class CompletionBox {
        var continuation: CheckedContinuation<ServicePayload, Never>?
        var timerTask: Task<Void, Never>?
        var finished = false

        func setTimer(_ task: Task<Void, Never>) {
            if finished {
                task.cancel()
            } else {
                timerTask = task
            }
        }

        func finish(_ payload: ServicePayload) {
            guard !finished else { return }
            finished = true
            timerTask?.cancel()
            timerTask = nil
            continuation?.resume(returning: payload)
            continuation = nil
        }
    }

    private final class InFlight {
        let task: Task<ServicePayload, Never>
        let sid: String
        let epoch: Int
        let serviceID: String
        let isMutation: Bool
        var superseded = false
        private var waiters: [UUID: CompletionBox] = [:]

        init(task: Task<ServicePayload, Never>, sid: String, epoch: Int, serviceID: String, isMutation: Bool) {
            self.task = task
            self.sid = sid
            self.epoch = epoch
            self.serviceID = serviceID
            self.isMutation = isMutation
        }

        func addWaiter(_ id: UUID, box: CompletionBox) {
            waiters[id] = box
        }

        func removeWaiter(_ id: UUID) {
            waiters.removeValue(forKey: id)
        }

        // Cancel the owned service work and immediately release every plan waiter. The service
        // task itself may ignore cancellation; its eventual result is discarded because the
        // entry is marked superseded.
        func abort(_ payload: ServicePayload = .failure(code: .canceled)) {
            superseded = true
            task.cancel()
            let boxes = waiters.values
            waiters.removeAll()
            boxes.forEach { $0.finish(payload) }
        }
    }

    private final class PackageState {
        var currentSID: String?
        var retiredSIDs: Set<String> = []
        var retiredOrder: [String] = []
        var epoch = 0
        var activeCount = 0
        var serviceActive: [String: Int] = [:]
        var tasks: [UUID: InFlight] = [:]
        var reads: [String: InFlight] = [:]
        var activeMutations: [String: InFlight] = [:]

        func retire(_ sid: String, limit: Int) {
            guard !sid.isEmpty, !retiredSIDs.contains(sid) else { return }
            retiredSIDs.insert(sid)
            retiredOrder.append(sid)
            while retiredOrder.count > limit {
                retiredSIDs.remove(retiredOrder.removeFirst())
            }
        }
    }

    private struct ReplyAddress {
        let svc: String
        let sid: String
        let id: Int
    }

    private struct DedupeKey: Hashable {
        let package: String
        let fingerprint: String
        let serviceID: String
        let cid: String
    }

    private enum DedupeEntry {
        case inFlight(InFlight)
        case completed(ServicePayload, at: Int64)
        case unknown
    }

    private struct DedupeRecord {
        var entry: DedupeEntry
        var touchedAt: Int64
        var order: Int64
    }

    private var states: [String: PackageState] = [:]
    private var dedupe: [DedupeKey: DedupeRecord] = [:]
    private var dedupeOrder: Int64 = 0

    init(registry: ServiceRegistry,
         permissions: PermissionStore,
         identityVerifier: AppIdentityVerifier,
         clock: PlatformClock = .live,
         knownPackages: Set<String> = []) {
        self.registry = registry
        self.permissions = permissions
        self.identityVerifier = identityVerifier
        self.clock = clock
        self.knownPackages = knownPackages
        self.log = { _, _ in }
    }

    // MARK: - Entry point

    /// Returns false only for messages that do not belong to the platform (legacy features).
    /// `claimedFingerprint` is the transport-provided P2P source fingerprint TLV (0x05), if any.
    func handle(_ message: [String: Any], from package: String, claimedFingerprint: String? = nil) async -> Bool {
        guard message["svc"] != nil else { return false }
        reconcilePermissions()

        guard let svc = message["svc"] as? String, ProtocolCodec.isServiceID(svc),
              let sid = message["sid"] as? String, ProtocolCodec.isSessionID(sid),
              let id = intValue(message["id"]), (1...32767).contains(id),
              let encoded = ProtocolCodec.encode(message) else {
            log(.error, "Dropped malformed platform message from \(package)")
            return true
        }
        let address = ReplyAddress(svc: svc, sid: sid, id: id)

        // Exact serialized UTF-8 bytes. The bridge also rejects raw >1000-byte platform
        // frames before parsing; this canonical check covers callers that hand us a dictionary.
        if encoded.count > ProtocolCodec.maxMessageBytes {
            log(.error, "Platform request from \(package) is \(encoded.count) UTF-8 bytes; limit \(ProtocolCodec.maxMessageBytes)")
            await send(.failure(code: .tooBig), address: address, package: package, deadline: nil)
            return true
        }

        guard intValue(message["v"]) == ProtocolCodec.version else {
            await send(.failure(code: .ver), address: address, package: package, deadline: nil)
            return true
        }
        guard message["t"] as? String == "req" else {
            await send(.failure(code: .bad), address: address, package: package, deadline: nil)
            return true
        }
        guard let rawDL = numberValue(message["dl"]) else {
            await send(.failure(code: .bad), address: address, package: package, deadline: nil)
            return true
        }
        guard rawDL > 0 else {
            await send(.failure(code: .timeout), address: address, package: package, deadline: nil)
            return true
        }
        let deadlineMillis = min(rawDL, ProtocolCodec.hardMaxDeadlineMillis)
        let deadline = ServiceDeadline(atMillis: clock.now() + deadlineMillis)
        guard let op = message["op"] as? String, ProtocolCodec.isOperation(op) else {
            await send(.failure(code: .bad), address: address, package: package, deadline: deadline)
            return true
        }
        var args: [String: Any] = [:]
        if let rawArgs = message["a"] {
            guard let dict = rawArgs as? [String: Any] else {
                await send(.failure(code: .bad), address: address, package: package, deadline: deadline)
                return true
            }
            args = dict
        }
        var cid: String?
        if let rawCID = message["cid"] {
            guard let value = rawCID as? String, ProtocolCodec.isCommandID(value) else {
                await send(.failure(code: .bad), address: address, package: package, deadline: deadline)
                return true
            }
            cid = value
        }

        guard let service = registry.service(id: svc) else {
            await send(.failure(code: .nosvc), address: address, package: package, deadline: deadline)
            return true
        }
        guard registry.isEnabled(serviceID: svc) else {
            await send(.failure(code: .disabled), address: address, package: package, deadline: deadline)
            return true
        }

        let status = identityVerifier.status(for: package, claimedFingerprint: claimedFingerprint)
        let identity: VerifiedAppIdentity?
        switch service.access {
        case .open:
            identity = status.verifiedIdentity
        case .perApp:
            guard case .verified(let verified) = status else {
                log(.info, "Refused \(svc) for \(package): app identity not verified")
                await send(.failure(code: .unverified), address: address, package: package, deadline: deadline)
                return true
            }
            guard permissions.isGranted(verified, .perApp, serviceID: svc) else {
                await send(.failure(code: .denied), address: address, package: package, deadline: deadline)
                return true
            }
            identity = verified
        }

        let isMutation = service.mutatingOps.contains(op)
        if isMutation && cid == nil {
            await send(.failure(code: .bad), address: address, package: package, deadline: deadline)
            return true
        }

        let state = stateFor(package)

        // Page sessions: a new sid retires the previous one and cancels its work; a delayed
        // request from a retired or superseded session is stale and never dispatched.
        if state.retiredSIDs.contains(sid) {
            await send(.failure(code: .stale), address: address, package: package, deadline: deadline)
            return true
        }
        if let current = state.currentSID, current != sid {
            state.retire(current, limit: Self.maxRetiredSessions)
            state.currentSID = sid
            cancelTasks(in: state, where: { $0.sid != sid })
        } else if state.currentSID == nil {
            state.currentSID = sid
        }

        if state.activeCount >= Self.inboxCapacity {
            log(.error, "Inbox full for \(package); rejecting \(svc)/\(op)")
            await send(.failure(code: .busy), address: address, package: package, deadline: deadline)
            return true
        }
        if (state.serviceActive[svc] ?? 0) >= Self.serviceInboxCapacity {
            log(.info, "Service inbox full for \(package)/\(svc); rejecting \(op)")
            await send(.failure(code: .busy), address: address, package: package, deadline: deadline)
            return true
        }
        state.activeCount += 1
        state.serviceActive[svc, default: 0] += 1
        defer {
            state.activeCount -= 1
            let left = (state.serviceActive[svc] ?? 1) - 1
            state.serviceActive[svc] = left > 0 ? left : nil
        }

        let now = clock.now()
        let dedupeKey: DedupeKey? = isMutation && cid != nil
            ? DedupeKey(package: identity?.package ?? package,
                        fingerprint: identity?.certificateFingerprint ?? "unverified",
                        serviceID: svc,
                        cid: cid!)
            : nil

        if let dedupeKey {
            pruneDedupe(now: now, reserve: dedupe[dedupeKey] == nil ? 1 : 0)
            if let record = dedupe[dedupeKey] {
                switch record.entry {
                case .completed(let cached, let at):
                    if now - at <= Self.dedupeTTLMillis {
                        log(.info, "Duplicate command \(svc)/\(op) cid=\(cid ?? "") returned from dedupe")
                        await send(cached, address: address, package: package, deadline: deadline)
                        return true
                    }
                    dedupe.removeValue(forKey: dedupeKey)
                case .inFlight(let existing):
                    if existing.epoch == state.epoch && existing.sid == sid {
                        let payload = await waitForShared(existing, deadline: deadline)
                        if !existing.superseded, state.epoch == existing.epoch, state.currentSID == sid {
                            await send(payload, address: address, package: package, deadline: deadline)
                        }
                    } else {
                        await send(.failure(code: .busy), address: address, package: package, deadline: deadline)
                    }
                    return true
                case .unknown:
                    await send(.failure(code: .busy), address: address, package: package, deadline: deadline)
                    return true
                }
            }
            if state.activeMutations[svc] != nil {
                await send(.failure(code: .busy), address: address, package: package, deadline: deadline)
                return true
            }
        }

        // Command supersedes in-flight idempotent reads for this app.
        if isMutation {
            let reads = Array(state.reads.values)
            state.reads.removeAll()
            for read in reads {
                read.abort()
            }
        }

        let readKey = isMutation ? nil : readKey(serviceID: svc, op: op, args: args)
        if let readKey, let existing = state.reads[readKey], !existing.superseded {
            let payload = await waitForShared(existing, deadline: deadline)
            if !existing.superseded, state.epoch == existing.epoch, state.currentSID == sid {
                await send(payload, address: address, package: package, deadline: deadline)
            }
            return true
        }

        let request = ServiceRequest(version: ProtocolCodec.version, id: id, sid: sid, cid: cid, op: op, args: args)
        let context = ServiceContext(identity: identity, sessionID: sid, deadline: deadline, clock: clock, package: package)
        let token = UUID()
        let task = Task { await service.handle(request, context: context) }
        let entry = InFlight(task: task, sid: sid, epoch: state.epoch, serviceID: svc, isMutation: isMutation)
        state.tasks[token] = entry
        if isMutation {
            state.activeMutations[svc] = entry
            if let dedupeKey { storeDedupe(dedupeKey, entry: .inFlight(entry), at: now) }
        } else if let readKey {
            state.reads[readKey] = entry
        }

        let payload = await waitForOwned(entry, deadline: deadline)

        state.tasks.removeValue(forKey: token)
        if isMutation {
            if state.activeMutations[svc] === entry { state.activeMutations[svc] = nil }
            if let dedupeKey {
                let finishedAt = clock.now()
                if entry.superseded || state.epoch != entry.epoch || payload.errorCode == .canceled
                    || payload.errorCode == .timeout || finishedAt >= deadline.atMillis {
                    // It may have reached the service: never replay it; let fresh state resolve the UI.
                    storeDedupe(dedupeKey, entry: .unknown, at: finishedAt)
                } else {
                    storeDedupe(dedupeKey, entry: .completed(payload, at: finishedAt), at: finishedAt)
                }
            }
        }
        if let readKey, state.reads[readKey] === entry {
            state.reads.removeValue(forKey: readKey)
        }

        if entry.superseded { return true }
        guard state.epoch == entry.epoch, state.currentSID == sid else { return true }
        await send(payload, address: address, package: package, deadline: deadline)
        return true
    }

    // MARK: - Sessions / connection

    func connectionLost() {
        for state in states.values {
            state.epoch += 1
            cancelTasks(in: state, where: { _ in true })
            state.reads.removeAll()
            state.currentSID = nil
            state.retiredSIDs.removeAll()
            state.retiredOrder.removeAll()
        }
        registry.connectionLost()
    }

    private func cancelTasks(in state: PackageState, where matches: (InFlight) -> Bool) {
        for entry in state.tasks.values where matches(entry) {
            entry.abort()
        }
        let matchingReads = state.reads.filter { matches($0.value) }
        for entry in matchingReads.values {
            entry.abort()
        }
        // The starting handler cleans up by identity; removing here unblocks a later request immediately.
        let supersededKeys = state.reads.filter { $0.value.superseded }.map(\.key)
        for key in supersededKeys {
            state.reads.removeValue(forKey: key)
        }
    }

    private func stateFor(_ package: String) -> PackageState {
        if let state = states[package] { return state }
        let state = PackageState()
        states[package] = state
        return state
    }

    // MARK: - Task waiting

    // Own task: the router cancels service work when the deadline wins. Shared waiters are
    // registered on the same in-flight entry so disconnect/supersede can release all of them
    // immediately even when a service ignores cancellation.
    private func waitForOwned(_ entry: InFlight, deadline: ServiceDeadline) async -> ServicePayload {
        await wait(entry: entry, ownsTask: true, deadline: deadline)
    }

    // Another request's single-flight read: a waiter timing out must not cancel the shared work.
    private func waitForShared(_ entry: InFlight, deadline: ServiceDeadline) async -> ServicePayload {
        await wait(entry: entry, ownsTask: false, deadline: deadline)
    }

    private func wait(entry: InFlight, ownsTask: Bool, deadline: ServiceDeadline) async -> ServicePayload {
        if entry.superseded { return .failure(code: .canceled) }
        let remaining = deadline.remainingMillis(clock: clock)
        if remaining <= 0 {
            if ownsTask { entry.task.cancel() }
            return .failure(code: .timeout)
        }
        let waiterID = UUID()
        let result: ServicePayload = await withCheckedContinuation { continuation in
            let box = CompletionBox()
            box.continuation = continuation
            entry.addWaiter(waiterID, box: box)
            Task {
                let payload = await entry.task.value
                box.finish(payload)
            }
            let timer = Task { [clock] in
                do { try await clock.sleep(remaining) } catch { return }
                if ownsTask { entry.task.cancel() }
                box.finish(.failure(code: .timeout))
            }
            box.setTimer(timer)
        }
        entry.removeWaiter(waiterID)
        return result
    }

    // MARK: - Outbound

    private func send(_ payload: ServicePayload, address: ReplyAddress, package: String, deadline: ServiceDeadline?) async {
        let remaining: Int64
        if let deadline {
            remaining = deadline.remainingMillis(clock: clock)
            guard remaining > 0 else {
                log(.info, "Suppressed late response \(address.svc)/id=\(address.id) for \(package)")
                return
            }
        } else {
            remaining = 1000
        }
        guard let data = ProtocolCodec.responseData(svc: address.svc, sid: address.sid, id: address.id, payload: payload),
              data.count <= ProtocolCodec.maxMessageBytes else {
            log(.error, "Could not encode a bounded response for \(address.svc)/id=\(address.id)")
            return
        }
        guard let outbound else { return }
        let timeout = Int(max(1, min(remaining, Int64(Int32.max))))
        let delivered = await outbound.sendPlatformMessage(data, to: package, timeoutMillis: timeout)
        if !delivered {
            log(.error, "Platform response \(address.svc)/id=\(address.id) could not be sent to \(package)")
        }
    }

    // MARK: - Helpers

    func knownStatuses() -> [AppIdentityStatus] {
        reconcilePermissions()
        let packages = Set(knownPackages).union(identityVerifier.installedPackages ?? [])
        return identityVerifier.installedStatuses(for: Array(packages))
    }

    // Keep persisted per-app grants in sync with installed identities and registered services.
    func reconcilePermissions() {
        guard let identities = identityVerifier.knownIdentities else { return }
        permissions.retain(identities: identities, serviceIDs: Set(registry.services.map(\.id)))
    }

    private func readKey(serviceID: String, op: String, args: [String: Any]) -> String {
        let argsText = ProtocolCodec.encode(args).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        return "\(serviceID)|\(op)|\(argsText)"
    }

    private func storeDedupe(_ key: DedupeKey, entry: DedupeEntry, at now: Int64) {
        dedupeOrder &+= 1
        dedupe[key] = DedupeRecord(entry: entry, touchedAt: now, order: dedupeOrder)
    }

    private func pruneDedupe(now: Int64, reserve: Int = 0) {
        dedupe = dedupe.filter { _, record in
            if case .inFlight = record.entry { return true }
            return now - record.touchedAt <= Self.dedupeTTLMillis
        }
        let target = max(0, Self.maxDedupeEntries - max(0, reserve))
        guard dedupe.count > target else { return }
        var removable: [(key: DedupeKey, touchedAt: Int64, order: Int64)] = []
        for (key, record) in dedupe {
            if case .inFlight = record.entry { continue }
            removable.append((key, record.touchedAt, record.order))
        }
        removable.sort { lhs, rhs in
            lhs.touchedAt != rhs.touchedAt ? lhs.touchedAt < rhs.touchedAt : lhs.order < rhs.order
        }
        var overflow = dedupe.count - target
        for item in removable where overflow > 0 {
            dedupe.removeValue(forKey: item.key)
            overflow -= 1
        }
    }

    private func numberValue(_ raw: Any?) -> Int64? {
        guard let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let value = number.int64Value
        guard number.doubleValue == Double(value) else { return nil }
        return value
    }

    private func intValue(_ raw: Any?) -> Int? {
        guard let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let value = number.intValue
        guard number.doubleValue == Double(value) else { return nil }
        return value
    }
}

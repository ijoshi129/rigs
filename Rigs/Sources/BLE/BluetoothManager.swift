import CoreBluetooth
import Foundation
import Observation
import RigKit

struct DiscoveredPeripheral: Identifiable, Equatable, Sendable {
    let id: UUID
    let name: String
    var rssi: Int
    let looksLikeSwitch2: Bool
}

/// Finds, connects, and keeps hold of the Switch 2.
///
/// Connect scans and takes the first rig it hears. After that the rig is
/// remembered, and a pending `connect` is always outstanding while it is out
/// of range or off, so it reattaches on its own with no timeout. CoreBluetooth
/// callbacks arrive on the main queue and hop onto the main actor.
///
/// There is one connect attempt at a time. Each takes a token from `gate`;
/// a newer attempt, a cancel, or Bluetooth going away makes the token stale,
/// and a stale attempt stops without touching the state its successor owns.
@MainActor @Observable
final class BluetoothManager: NSObject {
    private(set) var bluetoothState: CBManagerState = .unknown
    /// Every nearby peripheral, for the "show every nearby device" list.
    private(set) var nearby: [DiscoveredPeripheral] = []
    private(set) var isSearching = false
    private(set) var isReconnecting = false
    /// The rig's name from when it's found until it's set up, for the connect screen.
    private(set) var connectingTo: String?
    var lastError: String?

    private(set) var controller: Switch2Controller?

    private let log: SessionLog
    private var central: CBCentralManager!
    private var transport: PeripheralTransport?
    private var peripheral: CBPeripheral?
    /// The one caller waiting for `didConnect`, and the attempt tokens.
    private let gate = ConnectGate()
    /// True from the start of an attempt until it succeeds, fails or is dropped.
    private var settingUp = false
    private var searchTimeout: Task<Void, Never>?
    private var listAll = false
    private var forgotten = false

    private let rememberedKey = "rigs.remembered"
    private let diag = Diagnostics.shared

    init(log: SessionLog) {
        self.log = log
        super.init()
        central = CBCentralManager(delegate: self, queue: .main, options: [CBCentralManagerOptionShowPowerAlertKey: true])
    }

    var isReady: Bool { bluetoothState == .poweredOn }
    var hasRemembered: Bool { rememberedID != nil }
    /// The rig's name while a background reconnect is waiting for it.
    var reconnectingTo: String? { isReconnecting ? peripheral?.name ?? "your rig" : nil }

    private var rememberedID: UUID? {
        get { UserDefaults.standard.string(forKey: rememberedKey).flatMap(UUID.init(uuidString:)) }
        set { UserDefaults.standard.set(newValue?.uuidString, forKey: rememberedKey) }
    }

    // MARK: Finding the rig

    /// Scans and connects to the first Switch 2 it hears. With `everything`,
    /// lists every nearby peripheral instead so the user can pick.
    func search(everything: Bool = false) {
        guard isReady else {
            diag.record(.error, "search refused: Bluetooth is \(Self.describe(bluetoothState))")
            lastError = bluetoothState == .unauthorized
                ? "Rigs isn't allowed to use Bluetooth. Turn it on in Settings › Rigs."
                : "Bluetooth is off. Turn it on in Control Center."
            return
        }
        // A second tap while a tapped connect opens would start a scan nobody stops.
        guard connectingTo == nil else {
            diag.record(.app, "search ignored: already connecting")
            return
        }
        // A background reconnect can wait forever; a tap means "try now".
        if isReconnecting, controller?.connected != true {
            diag.record(.ble, "cancelling the background reconnect for a fresh scan")
            dropAttempt()
        } else if transport != nil {
            diag.record(.app, "search ignored: already connected")
            return
        }
        endScan()
        nearby.removeAll()
        listAll = everything
        isSearching = true
        lastError = nil
        forgotten = false
        diag.record(.ble, everything ? "scan started (listing every device)" : "scan started")
        // No service filter: the rig doesn't always put its service in the advertisement.
        central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        if !everything {
            searchTimeout = Task { [weak self] in
                try? await Task.sleep(for: .seconds(15))
                guard !Task.isCancelled, let self, isSearching else { return }
                endScan()
                diag.record(.error, "scan timed out after 15 s with no Switch 2")
                lastError = "No Switch 2 found. Is it on, with pairing turned on?"
                // The scan replaced the background reconnect; put it back so
                // a remembered rig still reattaches when it turns up.
                reconnectRemembered()
            }
        }
    }

    /// Stops a scan. A remembered rig goes back to being waited for.
    func stopSearch() {
        endScan()
        reconnectRemembered()
    }

    private func endScan() {
        searchTimeout?.cancel()
        searchTimeout = nil
        if isSearching {
            if isReady { central.stopScan() }
            diag.record(.ble, "scan stopped")
        }
        isSearching = false
    }

    /// Connects to a peripheral picked from the `nearby` list.
    func connect(to id: UUID) {
        guard isReady, connectingTo == nil, controller?.connected != true else {
            diag.record(.app, "connect ignored: already connecting or connected")
            return
        }
        endScan()
        guard let p = central.retrievePeripherals(withIdentifiers: [id]).first else {
            reconnectRemembered()
            return
        }
        startConnect(p, userInitiated: true)
    }

    // MARK: Reconnecting

    /// Called when Bluetooth powers on, after every unexpected drop, and
    /// whenever a scan or a tapped connect ends with nothing connected.
    private func reconnectRemembered() {
        guard isReady, !forgotten, !isSearching, !settingUp, connectingTo == nil, transport == nil,
              let id = rememberedID,
              let p = central.retrievePeripherals(withIdentifiers: [id]).first else { return }
        diag.record(.ble, "reconnecting to remembered rig \(Self.short(id))")
        startConnect(p, userInitiated: false)
    }

    /// Ends the attempt in flight, if any, and closes its half-open link.
    /// Whoever was waiting for the link is resumed, never left hanging.
    private func dropAttempt() {
        gate.cancel()
        settingUp = false
        isReconnecting = false
        connectingTo = nil
        if let p = peripheral, isReady { central.cancelPeripheralConnection(p) }
        transport?.linkDropped()
        transport = nil
        peripheral = nil
    }

    /// Forgets the rig: disconnects and stops reconnecting.
    func forget() async {
        forgotten = true
        diag.record(.app, "rig forgotten")
        rememberedID = nil
        Switch2Controller.forgetSnapshot()
        endScan()
        let ctl = controller
        controller = nil
        ctl?.shutDown()
        let device = ctl?.device
        dropAttempt()
        await device?.disconnect()
    }

    // MARK: Connection

    /// Starts the one connect attempt. The token is taken here, before any
    /// suspension, so nothing can slip in between deciding and connecting.
    private func startConnect(_ p: CBPeripheral, userInitiated: Bool) {
        if settingUp || transport != nil {
            dropAttempt()
            controller?.markDisconnected()
        }
        let token = gate.begin()
        settingUp = true
        peripheral = p
        isReconnecting = !userInitiated
        connectingTo = userInitiated ? p.name ?? "your rig" : nil
        diag.record(.ble, "connecting to \(p.name ?? "unnamed") \(Self.short(p.identifier))\(userInitiated ? "" : " (background)")")
        let t = PeripheralTransport(peripheral: p, central: central)
        transport = t
        Task { await setUp(p, t, token: token, userInitiated: userInitiated) }
    }

    private func setUp(_ p: CBPeripheral, _ t: PeripheralTransport, token: Int, userInitiated: Bool) async {
        do {
            // A user-initiated connect gives up after 20 s; a reconnect waits for as long as it takes.
            try await gate.wait(token, timeout: userInitiated ? .seconds(20) : nil) {
                central.connect(p, options: nil)
            }
            try check(token)

            try await t.discover(services: Switch2.UUIDs.optionalServices)
            try check(token)
            diag.record(.ble, t.discoveredSummary())
            guard let chars = Switch2.Characteristics.all.first(where: { t.hasCharacteristic($0.notify) && t.hasCharacteristic($0.write) }) else {
                throw RigKitError.unsupported("This doesn't look like a Switch 2: none of its Bluetooth services match.")
            }
            diag.record(.ble, "using \(Diagnostics.name(chars.write)) / \(Diagnostics.name(chars.notify))")
            let device = Switch2Device(transport: LoggingTransport(t), characteristics: chars)
            let ctl = controller ?? Switch2Controller(name: p.name ?? "Switch 2", log: log, remembers: true)
            ctl.attach(device)
            controller = ctl
            try await device.connect()
            try check(token)
            rememberedID = p.identifier
            settingUp = false
            isReconnecting = false
            connectingTo = nil
            lastError = nil
            diag.record(.ble, "set up; waiting for the rig's state dump")
        } catch {
            // Superseded by a newer attempt, a cancel, or Bluetooth going
            // away: whoever did that owns the state now.
            guard gate.isCurrent(token) else { return }
            diag.record(.error, "connect failed: \(error)")
            settingUp = false
            connectingTo = nil
            // Don't leave a half-set-up link open; the retry starts clean.
            // This also resumes anything still waiting on the dead transport.
            t.linkDropped()
            if transport === t { transport = nil }
            controller?.markDisconnected()
            if isReady { central.cancelPeripheralConnection(p) }
            if userInitiated { lastError = describe(error) }
            // Keep trying in the background; after a tapped connect that
            // means going back to waiting for the remembered rig, if any.
            try? await Task.sleep(for: .seconds(userInitiated ? 1 : 3))
            guard gate.isCurrent(token) else { return }
            reconnectRemembered()
        }
    }

    private func check(_ token: Int) throws {
        guard gate.isCurrent(token) else { throw CancellationError() }
    }

    /// The link is gone: fail everything waiting on it and say so.
    private func linkDown() {
        transport?.linkDropped()
        transport = nil
        controller?.markDisconnected()
        // An attempt still setting up notices through its transport and
        // retries by itself; an established link starts a reconnect here.
        if !settingUp {
            peripheral = nil
            reconnectRemembered()
        }
    }

    /// Bluetooth was switched off or reset. CoreBluetooth drops every link
    /// and every pending connect without a callback, so clean up here or
    /// nothing would ever reconnect when it comes back.
    private func bluetoothWentAway() {
        let wasBusy = isSearching || connectingTo != nil
        if settingUp || transport != nil || wasBusy {
            diag.record(.ble, "Bluetooth went away; dropping the link")
        }
        searchTimeout?.cancel()
        searchTimeout = nil
        isSearching = false
        dropAttempt()
        controller?.markDisconnected()
        if wasBusy { lastError = "Bluetooth is off. Turn it on in Control Center." }
    }

    private static func short(_ id: UUID) -> String { String(id.uuidString.prefix(8)) }

    nonisolated static func describe(_ state: CBManagerState) -> String {
        switch state {
        case .poweredOn: "on"
        case .poweredOff: "off"
        case .unauthorized: "not allowed"
        case .unsupported: "unsupported"
        case .resetting: "resetting"
        default: "unknown"
        }
    }

    private func describe(_ error: any Error) -> String {
        switch error {
        case RigKitError.timeout: "The Switch 2 timed out. Is it on, nearby, and closed in the Dr. Dabber app?"
        case RigKitError.notConnected: "The Switch 2 dropped the connection during setup. Try again."
        case RigKitError.unsupported(let why): why
        default: "Couldn't connect: \(error.localizedDescription)"
        }
    }

    nonisolated fileprivate static func looksLikeSwitch2(name: String?, services: [CBUUID]) -> Bool {
        let known = [Switch2.UUIDs.controlService, Switch2.UUIDs.fallbackService, Switch2.UUIDs.goService].map { CBUUID(nsuuid: $0) }
        if services.contains(where: known.contains) { return true }
        guard let name else { return false }
        return ["Switch", "SW2", "Dr", "DD"].contains { name.hasPrefix($0) }
    }
}

// MARK: - CBCentralManagerDelegate

extension BluetoothManager: CBCentralManagerDelegate {
    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        let state = central.state
        MainActor.assumeIsolated {
            bluetoothState = state
            diag.record(.ble, "Bluetooth is \(Self.describe(state))")
            if state == .poweredOn {
                reconnectRemembered()
            } else {
                bluetoothWentAway()
            }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                                    advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let services = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID]) ?? []
        let name = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name
        let id = peripheral.identifier
        let rssi = RSSI.intValue
        let match = Self.looksLikeSwitch2(name: name, services: services)
        let serviceList = services.map(\.uuidString).joined(separator: ", ")
        MainActor.assumeIsolated {
            guard isSearching else { return }
            diag.record(.ble, "heard \(name ?? "unnamed") \(Self.short(id)) \(rssi) dBm services [\(serviceList)]\(match ? " ← Switch 2" : "")")
            if listAll {
                guard name != nil || match else { return }
                if let i = nearby.firstIndex(where: { $0.id == id }) {
                    nearby[i].rssi = rssi
                } else {
                    nearby.append(DiscoveredPeripheral(id: id, name: name ?? "Unnamed", rssi: rssi, looksLikeSwitch2: match))
                    nearby.sort { ($0.looksLikeSwitch2 ? 1 : 0, $0.rssi) > ($1.looksLikeSwitch2 ? 1 : 0, $1.rssi) }
                }
            } else if match, let p = self.central.retrievePeripherals(withIdentifiers: [id]).first {
                endScan()
                startConnect(p, userInitiated: true)
            }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        let id = peripheral.identifier
        MainActor.assumeIsolated {
            guard id == self.peripheral?.identifier else {
                // A connect that finished after it was given up on. The rig
                // takes one connection at a time, so don't sit on it.
                diag.record(.ble, "link up for \(Self.short(id)), which nobody is waiting for; closing it")
                if let stray = self.central.retrievePeripherals(withIdentifiers: [id]).first {
                    self.central.cancelPeripheralConnection(stray)
                }
                return
            }
            diag.record(.ble, "link up")
            gate.open()
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: (any Error)?) {
        let reason = error.map { "\($0.localizedDescription)" } ?? "no reason given"
        let id = peripheral.identifier
        MainActor.assumeIsolated {
            diag.record(.error, "failed to connect: \(reason)")
            guard id == self.peripheral?.identifier else { return }
            gate.fail(error ?? RigKitError.notConnected)
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: (any Error)?) {
        let reason = error.map { "\($0.localizedDescription)" } ?? "clean disconnect"
        let clean = error == nil
        let id = peripheral.identifier
        MainActor.assumeIsolated {
            // While a connect is waiting, this is the echo of a cancelled
            // link, not the one being opened; a failed open reports didFailToConnect.
            guard !gate.isWaiting else {
                diag.record(.ble, "ignored stale disconnect: \(reason)")
                return
            }
            // A disconnect with no error is one this app asked for. If it
            // arrives while a new link is being set up, it is the echo of
            // the cancel that came before it, not the new link dropping.
            if settingUp, clean {
                diag.record(.ble, "ignored the echo of an earlier cancel during setup")
                return
            }
            if let ours = self.peripheral?.identifier, ours != id {
                diag.record(.ble, "ignored disconnect of another device \(Self.short(id))")
                return
            }
            diag.record(clean ? .ble : .error, "link down: \(reason)")
            linkDown()
        }
    }
}

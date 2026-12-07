import Foundation
import CoreBluetooth

/// What the dash's centre guidance view should show. Strings are already
/// formatted for the dash slots (see `DashFormatter`).
struct DashGuidance: Equatable {
    var icon: UInt8
    var distance: String
    var road: String
    var eta: String
    var remaining: String
}

/// Owns the BLE link to the bike's BCCU: scanning, connecting, the crypto
/// handshake, and every encrypted write. iOS port of the Android app's
/// `BccuConnectionService` (core path only).
final class BikeConnection: NSObject, ObservableObject {

    enum State: Equatable {
        case bluetoothOff
        case unauthorized
        case idle
        case scanning
        case connecting
        case handshaking
        case authenticated
    }

    struct Discovered: Identifiable, Equatable {
        let id: UUID
        let name: String
        var rssi: Int
        var looksLikeBike: Bool
    }

    // MARK: Published state

    @Published private(set) var state: State = .idle
    @Published private(set) var discovered: [Discovered] = []
    /// Name the dash advertises over Bluetooth (e.g. "KTM3638").
    @Published private(set) var bikeName: String?
    /// Rider-chosen name for the saved bike (e.g. "My Duke"); nil = use the Bluetooth name.
    @Published private(set) var nickname: String? = UserDefaults.standard.string(forKey: "bikeNickname")

    /// What to call the bike everywhere in the UI.
    var displayName: String? { nickname ?? bikeName }

    func setNickname(_ name: String?) {
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        nickname = (trimmed?.isEmpty ?? true) ? nil : trimmed
        UserDefaults.standard.set(nickname, forKey: "bikeNickname")
    }
    @Published private(set) var lastButtons: Set<BccuProtocol.HandlebarButton> = []
    @Published var leftHandTraffic: Bool = UserDefaults.standard.bool(forKey: "leftHandTraffic") {
        didSet { UserDefaults.standard.set(leftHandTraffic, forKey: "leftHandTraffic") }
    }

    var savedBikeID: UUID? {
        get { UserDefaults.standard.string(forKey: "savedBikeID").flatMap(UUID.init(uuidString:)) }
        set { UserDefaults.standard.set(newValue?.uuidString, forKey: "savedBikeID") }
    }

    var isAuthenticated: Bool { state == .authenticated }

    // MARK: Timing (from the reference app's field-tuned constants)

    private let handshakeTimeoutKnown: TimeInterval = 25
    private let handshakeTimeoutFirstPair: TimeInterval = 75
    private let retryCooldownFirst: TimeInterval = 15
    private let retryCooldownLater: TimeInterval = 45
    private let greetingDuration: TimeInterval = 6

    // MARK: BLE objects

    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var characteristics: [CBUUID: CBCharacteristic] = [:]
    private var userWantsConnection = false

    // MARK: Session crypto

    private var tempIv: [UInt8]?
    private var tempSecret: [UInt8]?
    private var sessionKeys: [[UInt8]]?
    private var activeKey: [UInt8]?
    private var handshakeRecoveries = 0
    private var handshakeTimer: DispatchWorkItem?
    private var retryTimer: DispatchWorkItem?

    // MARK: Dash state

    private var currentGuidance: DashGuidance?
    private var sentGuidance: DashGuidance?
    private var greetingTimer: DispatchWorkItem?
    private var bannerClearTimer: DispatchWorkItem?

    // MARK: GATT op queue (one in flight, coalescing repeated writes to the same slot)

    private enum Op {
        case write(CBUUID, [UInt8], coalesce: Bool)
        case subscribe(CBUUID)
    }
    private var queue: [Op] = []
    private var opInFlight = false

    override init() {
        super.init()
        central = CBCentralManager(
            delegate: self,
            queue: nil,
            options: [CBCentralManagerOptionRestoreIdentifierKey: "KTMNav.central"]
        )
    }

    // MARK: - Public API

    func startScan() {
        guard central.state == .poweredOn else { return }
        discovered.removeAll()
        if central.isScanning { central.stopScan() }
        central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        if peripheral == nil { state = .scanning }
        AppLog.log("BLE", "Scanning for KTM / Husqvarna dashes")
    }

    func stopScan() {
        if central.isScanning { central.stopScan() }
        if state == .scanning { state = .idle }
    }

    /// Pair with a dash picked from the scan list (remembered for auto-reconnect).
    func connect(to id: UUID) {
        stopScan()
        if savedBikeID != id {
            if let old = savedBikeID { KeyStore.delete(for: old) }
            savedBikeID = id
            setNickname(nil)
        }
        guard let p = central.retrievePeripherals(withIdentifiers: [id]).first else {
            AppLog.log("BLE", "!! Peripheral \(id) not known to iOS - scan again")
            return
        }
        userWantsConnection = true
        handshakeRecoveries = 0
        connect(p)
    }

    /// Re-connect to the remembered dash. iOS keeps the request pending until the bike
    /// advertises, so this also covers ignition-off / ignition-on cycles.
    func reconnectSaved() {
        guard central.state == .poweredOn, let id = savedBikeID, peripheral == nil else { return }
        guard let p = central.retrievePeripherals(withIdentifiers: [id]).first else { return }
        userWantsConnection = true
        connect(p)
    }

    func disconnect() {
        userWantsConnection = false
        retryTimer?.cancel()
        if let p = peripheral { central.cancelPeripheralConnection(p) }
        resetSession()
        peripheral = nil
        state = .idle
    }

    func forgetBike() {
        disconnect()
        if let id = savedBikeID { KeyStore.delete(for: id) }
        savedBikeID = nil
        bikeName = nil
        setNickname(nil)
    }

    /// Show guidance on the dash centre view (nil = navigation ended, blank it).
    func show(_ guidance: DashGuidance?) {
        currentGuidance = guidance
        guard isAuthenticated else { return }
        greetingTimer?.cancel()
        guard let g = guidance else {
            clearGuidance()
            return
        }
        let last = sentGuidance
        if last == nil { sendNavigationState(guidanceOn: true) }
        if last?.icon != g.icon { writeData(BccuProtocol.turnIcon, BccuProtocol.turnIconPayload(g.icon)) }
        if last?.distance != g.distance { writeLabel(BccuProtocol.turnDistance, g.distance, BccuProtocol.turnDistanceMax) }
        if last?.road != g.road { writeLabel(BccuProtocol.turnRoad, g.road, BccuProtocol.turnRoadMax) }
        if last?.eta != g.eta { writeLabel(BccuProtocol.eta, g.eta, BccuProtocol.etaMax) }
        if last?.remaining != g.remaining { writeLabel(BccuProtocol.remainingDistance, g.remaining, BccuProtocol.remainingDistanceMax) }
        sentGuidance = g
    }

    /// Bottom-banner message on the dash (max 16 chars, ~13 visible), auto-cleared.
    func showBanner(_ text: String, icon: BccuProtocol.NotificationIcon = .information, seconds: TimeInterval = 5) {
        guard isAuthenticated else { return }
        bannerClearTimer?.cancel()
        let clean = BccuProtocol.asciiClean(text)
        writeData(BccuProtocol.notification, BccuProtocol.notificationPayload(icon, text: clean))
        let work = DispatchWorkItem { [weak self] in
            // Clear the way BikeConnect does: keep a valid icon, visibility OFF.
            self?.writeData(BccuProtocol.notification, BccuProtocol.notificationPayload(icon, text: "", visibility: .off))
        }
        bannerClearTimer = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    /// Developer helper: put one raw icon + texts on the dash.
    func sendTest(icon: UInt8, distance: String, road: String) {
        guard isAuthenticated else { return }
        greetingTimer?.cancel()
        sendNavigationState(guidanceOn: true)
        writeData(BccuProtocol.turnIcon, BccuProtocol.turnIconPayload(icon))
        writeLabel(BccuProtocol.turnDistance, distance, BccuProtocol.turnDistanceMax)
        writeLabel(BccuProtocol.turnRoad, road, BccuProtocol.turnRoadMax)
        sentGuidance = nil
    }

    func clearDash() {
        guard isAuthenticated else { return }
        clearGuidance()
    }

    // MARK: - Connection internals

    private func connect(_ p: CBPeripheral) {
        retryTimer?.cancel()
        peripheral = p
        p.delegate = self
        bikeName = p.name ?? bikeName
        state = .connecting
        AppLog.log("BLE", "Connecting to \(p.name ?? p.identifier.uuidString)")
        central.connect(p, options: nil)
    }

    private func resetSession() {
        handshakeTimer?.cancel(); handshakeTimer = nil
        greetingTimer?.cancel(); bannerClearTimer?.cancel()
        tempIv = nil; tempSecret = nil; sessionKeys = nil; activeKey = nil
        characteristics.removeAll()
        queue.removeAll(); opInFlight = false
        sentGuidance = nil
    }

    private var isKnownBike: Bool {
        guard let id = peripheral?.identifier else { return false }
        return KeyStore.load(for: id) != nil
    }

    private func startHandshakeTimeout() {
        handshakeTimer?.cancel()
        let budget = isKnownBike ? handshakeTimeoutKnown : handshakeTimeoutFirstPair
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.state != .authenticated, let p = self.peripheral else { return }
            self.handshakeRecoveries += 1
            let cooldown = self.handshakeRecoveries <= 1 ? self.retryCooldownFirst : self.retryCooldownLater
            AppLog.log("Auth", "Handshake didn't complete in \(Int(budget))s - dropping link, retry in \(Int(cooldown))s (attempt \(self.handshakeRecoveries))")
            self.central.cancelPeripheralConnection(p)
            self.scheduleRetry(after: cooldown)
        }
        handshakeTimer = work
        DispatchQueue.main.asyncAfter(deadline: .now() + budget, execute: work)
    }

    private func scheduleRetry(after delay: TimeInterval) {
        retryTimer?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.retryTimer = nil
            guard self.userWantsConnection, let p = self.peripheral, p.state == .disconnected else { return }
            self.connect(p)
        }
        retryTimer = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    // MARK: - Handshake

    private func handleAuth(_ value: [UInt8]) {
        guard let iv = tempIv, let secret = tempSecret else {
            // Step 1: bike nonce m1 -> reply with our nonce m2, derive temp IV/secret.
            guard value.count >= 16 else { return }
            AppLog.log("Auth", "Received m1 (bike nonce)")
            let m1 = Array(value.prefix(16))
            let m2 = BccuCrypto.randomBytes(16)
            let t = BccuCrypto.tempIvAndSecret(m1: m1, m2: m2)
            tempIv = t.iv
            tempSecret = t.secret
            enqueue(.write(BccuProtocol.authReply, m2, coalesce: false))
            return
        }

        guard let decrypted = try? BccuCrypto.aes(value, key: secret, iv: iv, encrypt: false), decrypted.count >= 3 else {
            AppLog.log("Auth", "!! Could not decrypt control message (\(value.count) bytes)")
            return
        }
        let cmd = decrypted[2]

        switch cmd {
        case BccuProtocol.cmdHello:
            let pool = peripheral.flatMap { KeyStore.load(for: $0.identifier) }
            if let pool, handshakeRecoveries == 0 {
                sessionKeys = pool
                AppLog.log("Auth", "HELLO from known bike - using stored key pool (silent reconnect)")
                replyControl(BccuProtocol.cmdGenerateKeys)
            } else {
                AppLog.log("Auth", "HELLO - echoing HELLO; confirm 'add device' on the dash if asked")
                replyControl(BccuProtocol.cmdHello)
            }

        case BccuProtocol.cmdGenerateKeys:
            AppLog.log("Auth", "GENERATE_KEYS - deriving session keys")
            let keys = BccuCrypto.deriveSessionKeys(
                challenge: decrypted,
                mirrored: BccuCrypto.mirrored(decrypted),
                tempIv: iv,
                tempSecret: secret
            )
            sessionKeys = keys
            if let id = peripheral?.identifier { KeyStore.save(pool: keys, for: id) }
            replyControl(BccuProtocol.cmdKeysGenerated)

        case 16...31:
            let idx = Int(cmd & 0x0F)
            guard let keys = sessionKeys, idx < keys.count else {
                AppLog.log("Auth", "!! Bike selected key \(idx) but there is no key pool")
                return
            }
            activeKey = keys[idx]
            replyControl(BccuProtocol.cmdKeyAckBase | UInt8(idx))
            if state != .authenticated { didAuthenticate(keyIndex: idx) }

        default:
            AppLog.log("Auth", "Unhandled control cmd \(cmd)")
        }
    }

    private func replyControl(_ command: UInt8) {
        guard let iv = tempIv, let secret = tempSecret,
              let enc = try? BccuCrypto.aes(BccuCrypto.controlMessage(command), key: secret, iv: iv, encrypt: true)
        else { return }
        enqueue(.write(BccuProtocol.authReply, enc, coalesce: false))
    }

    private func didAuthenticate(keyIndex: Int) {
        AppLog.log("Auth", ">>> AUTHENTICATED <<< (key index \(keyIndex))")
        handshakeTimer?.cancel(); handshakeTimer = nil
        handshakeRecoveries = 0
        state = .authenticated
        if characteristics[BccuProtocol.rcmRemoteControl] != nil { enqueue(.subscribe(BccuProtocol.rcmRemoteControl)) }

        if let g = currentGuidance {
            sentGuidance = nil
            show(g)
        } else {
            sendNavigationState(guidanceOn: true)
            sendGreeting()
        }
    }

    // MARK: - Dash writes

    private func sendNavigationState(guidanceOn: Bool) {
        writeData(BccuProtocol.navigationState,
                  BccuProtocol.navigationStatePayload(guidanceOn: guidanceOn, gpsIconOn: true),
                  coalesce: false)
    }

    private func sendGreeting() {
        // Text only: keep the turn icon hidden.
        writeData(BccuProtocol.turnIcon, BccuProtocol.turnIconPayload(BccuProtocol.TurnIcon.undefined.rawValue, visibility: .off))
        let name = (UserDefaults.standard.string(forKey: "riderName") ?? "").trimmingCharacters(in: .whitespaces)
        let greeting = name.isEmpty ? "Ready to Race?" : "Hi \(name)! Ready to Race?"
        AppLog.log("Dash", "Greeting: \"\(greeting)\"")
        writeLabel(BccuProtocol.turnRoad, greeting, BccuProtocol.turnRoadMax)
        writeData(BccuProtocol.turnDistance, BccuProtocol.labelPayload("", maxLen: BccuProtocol.turnDistanceMax, visibility: .off))
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.currentGuidance == nil else { return }
            self.clearGuidance()
        }
        greetingTimer = work
        DispatchQueue.main.asyncAfter(deadline: .now() + greetingDuration, execute: work)
    }

    /// Blank the centre view the way the official app does: every label empty + OFF,
    /// turn icon UNDEFINED + OFF.
    private func clearGuidance() {
        AppLog.log("Dash", "Clearing centre guidance")
        writeData(BccuProtocol.turnIcon, BccuProtocol.turnIconPayload(BccuProtocol.TurnIcon.undefined.rawValue, visibility: .off))
        for (uuid, max) in [(BccuProtocol.turnDistance, BccuProtocol.turnDistanceMax),
                            (BccuProtocol.turnInfo, BccuProtocol.turnInfoMax),
                            (BccuProtocol.turnRoad, BccuProtocol.turnRoadMax),
                            (BccuProtocol.eta, BccuProtocol.etaMax),
                            (BccuProtocol.remainingDistance, BccuProtocol.remainingDistanceMax)] {
            writeData(uuid, BccuProtocol.labelPayload("", maxLen: max, visibility: .off))
        }
        sentGuidance = nil
    }

    private func writeLabel(_ uuid: CBUUID, _ text: String, _ maxLen: Int) {
        // A truly empty string doesn't blank a slot on the dash - a single space does.
        var clean = BccuProtocol.asciiClean(text)
        if clean.isEmpty { clean = " " }
        writeData(uuid, BccuProtocol.labelPayload(clean, maxLen: maxLen))
    }

    private func writeData(_ uuid: CBUUID, _ payload: [UInt8], coalesce: Bool = true) {
        guard let key = activeKey, let iv = tempIv,
              let enc = try? BccuCrypto.encryptData(payload, key: key, iv: iv) else { return }
        enqueue(.write(uuid, enc, coalesce: coalesce))
    }

    // MARK: - GATT queue

    private func enqueue(_ op: Op) {
        if case let .write(uuid, data, true) = op,
           let i = queue.firstIndex(where: { if case let .write(u, _, true) = $0 { return u == uuid } else { return false } }) {
            queue[i] = .write(uuid, data, coalesce: true) // newer value replaces the stale one
        } else {
            queue.append(op)
        }
        pump()
    }

    private func pump() {
        guard !opInFlight, !queue.isEmpty, let p = peripheral, p.state == .connected else { return }
        let op = queue.removeFirst()
        switch op {
        case let .write(uuid, data, _):
            guard let c = characteristics[uuid] else {
                AppLog.log("BLE", "!! Characteristic \(uuid) missing, write skipped")
                pump(); return
            }
            opInFlight = true
            p.writeValue(Data(data), for: c, type: .withResponse)
        case let .subscribe(uuid):
            guard let c = characteristics[uuid] else {
                AppLog.log("BLE", "!! Characteristic \(uuid) missing, cannot subscribe")
                pump(); return
            }
            opInFlight = true
            p.setNotifyValue(true, for: c)
        }
    }

    private func opFinished() {
        opInFlight = false
        pump()
    }

    private func handleRcm(_ value: [UInt8]) {
        guard let key = activeKey, let iv = tempIv,
              let plain = try? BccuCrypto.decryptData(value, key: key, iv: iv) else { return }
        let rcm = BccuProtocol.parseRcm(plain)
        lastButtons = rcm.pressed
    }
}

// MARK: - CBCentralManagerDelegate

extension BikeConnection: CBCentralManagerDelegate {

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            if state == .bluetoothOff || state == .unauthorized { state = .idle }
            if let p = peripheral, p.state != .disconnected, state != .authenticated {
                // Restored after a background relaunch mid-session: the session keys are
                // gone, so drop the link and let a fresh connect redo the handshake.
                central.cancelPeripheralConnection(p)
            } else {
                reconnectSaved()
            }
        case .unauthorized:
            state = .unauthorized
        default:
            resetSession()
            peripheral = nil
            state = .bluetoothOff
        }
    }

    func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        // App relaunched in the background by iOS for a pending BLE event.
        if let restored = (dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral])?.first,
           restored.identifier == savedBikeID {
            peripheral = restored
            restored.delegate = self
            userWantsConnection = true
            AppLog.log("BLE", "Restored peripheral from background relaunch")
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let name = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name
        guard let name, !name.isEmpty else { return }
        let lower = name.lowercased()
        let bike = lower.contains("ktm") || lower.contains("hqv") || lower.contains("husqvarna")
            || peripheral.identifier == savedBikeID
        let entry = Discovered(id: peripheral.identifier, name: name, rssi: RSSI.intValue, looksLikeBike: bike)
        if let i = discovered.firstIndex(where: { $0.id == entry.id }) {
            discovered[i] = entry
        } else {
            discovered.append(entry)
        }
        discovered.sort { ($0.looksLikeBike ? 1 : 0, $0.rssi) > ($1.looksLikeBike ? 1 : 0, $1.rssi) }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        AppLog.log("BLE", "Connected - discovering services")
        state = .handshaking
        bikeName = peripheral.name ?? bikeName
        startHandshakeTimeout()
        peripheral.discoverServices([BccuProtocol.mainService, BccuProtocol.rcmService])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        AppLog.log("BLE", "!! Failed to connect: \(error?.localizedDescription ?? "unknown")")
        resetSession()
        state = .connecting
        scheduleRetry(after: 3)
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        AppLog.log("BLE", "Disconnected \(error.map { "(\($0.localizedDescription))" } ?? "")")
        if state == .authenticated { handshakeRecoveries = 0 }
        resetSession()
        guard userWantsConnection, peripheral.identifier == savedBikeID else {
            state = .idle
            return
        }
        state = .connecting
        // If a handshake-timeout retry is already scheduled, let its cooldown run.
        if retryTimer == nil || retryTimer?.isCancelled == true {
            // Pending connect: iOS links up the moment the dash advertises again.
            central.connect(peripheral, options: nil)
        }
    }
}

// MARK: - CBPeripheralDelegate

extension BikeConnection: CBPeripheralDelegate {

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        let services = peripheral.services ?? []
        AppLog.log("BLE", "Services: \(services.map { $0.uuid.uuidString }.joined(separator: ", "))")
        guard services.contains(where: { $0.uuid == BccuProtocol.mainService }) else {
            AppLog.log("BLE", "!! Navigation service (0700) not found - unsupported dash, or the nav feature isn't active")
            return
        }
        for s in services { peripheral.discoverCharacteristics(nil, for: s) }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        for c in service.characteristics ?? [] { characteristics[c.uuid] = c }
        if service.uuid == BccuProtocol.mainService {
            AppLog.log("BLE", "Max write length: \(peripheral.maximumWriteValueLength(for: .withResponse)) bytes")
            // Subscribing to AUTH_REQUEST starts the handshake (bike sends m1).
            // On first use iOS shows its pairing prompt and the dash asks to "add device".
            enqueue(.subscribe(BccuProtocol.authRequest))
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        if let error {
            AppLog.log("BLE", "!! Subscribe \(characteristic.uuid) failed: \(error.localizedDescription)")
        } else {
            AppLog.log("BLE", "Subscribed to \(characteristic.uuid)")
        }
        opFinished()
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        if let error { AppLog.log("BLE", "!! Write \(characteristic.uuid) failed: \(error.localizedDescription)") }
        opFinished()
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard error == nil, let data = characteristic.value else { return }
        let bytes = [UInt8](data)
        switch characteristic.uuid {
        case BccuProtocol.authRequest: handleAuth(bytes)
        case BccuProtocol.rcmRemoteControl: handleRcm(bytes)
        default: break
        }
    }
}

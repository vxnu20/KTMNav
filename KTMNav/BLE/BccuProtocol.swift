import Foundation
import CoreBluetooth

/// GATT layout and wire formats for the Gen-3 KTM / Husqvarna dash (BCCU).
/// Ported byte-for-byte from the Android reference app
/// (github.com/Pavanayi1/KTM-Nav-GEN3, `ble/BccuProtocol.kt`).
enum BccuProtocol {

    private static func uuid(_ suffix: String) -> CBUUID {
        CBUUID(string: "71CED1AC-\(suffix)-44F5-9454-806FF70B3E02")
    }

    // MARK: Services / characteristics

    static let mainService = uuid("0700")
    static let authRequest = uuid("0701")      // bike -> phone (indicate)
    static let authReply = uuid("0702")        // phone -> bike (write)
    static let navigationState = uuid("0703")
    static let turnIcon = uuid("0704")
    static let turnDistance = uuid("0705")
    static let turnInfo = uuid("0706")
    static let turnRoad = uuid("0707")
    static let eta = uuid("0708")
    static let remainingDistance = uuid("0709")
    static let notification = uuid("070A")
    static let tbtNavRequest = uuid("070B")
    static let tbtNavResponse = uuid("070C")

    static let rcmService = uuid("0100")
    static let rcmRemoteControl = uuid("0103")

    static let prpcService = uuid("0600")
    static let baseService = uuid("0000")

    // MARK: Handshake command codes (byte[2] of a decrypted control message)

    static let cmdHello: UInt8 = 0
    static let cmdGenerateKeys: UInt8 = 1
    static let cmdKeysGenerated: UInt8 = 2
    static let cmdKeyAckBase: UInt8 = 16   // 16 | keyIndex (0-15)

    // MARK: Enums

    enum TurnIcon: UInt8, CaseIterable {
        case unknown = 0, undefined = 1, goStraight = 2, uturnRight = 3, uturnLeft = 4
        case keepRight = 5, lightRight = 6, quiteRight = 7, heavyRight = 8, keepMiddle = 9
        case keepLeft = 10, lightLeft = 11, quiteLeft = 12, heavyLeft = 13
        case enterHighwayRightLane = 14, enterHighwayLeftLane = 15
        case leaveHighwayRightLane = 16, leaveHighwayLeftLane = 17
        case highwayKeepRight = 18, highwayKeepLeft = 19
        case start = 20, end = 21, ferry = 22, passStation = 23, headTo = 24, changeLine = 25
        // Roundabout sectors 1...16, right-hand traffic = 26...41, left-hand traffic = 42...57.
        // Represented by raw values; use `roundabout(exit:leftHandTraffic:)`.

        static func roundabout(exit: Int, leftHandTraffic: Bool) -> UInt8 {
            let idx = UInt8(min(max(exit, 1), 16))
            return (leftHandTraffic ? 41 : 25) + idx
        }
    }

    enum NotificationIcon: UInt8 {
        case unknown = 0, rerouting = 1, waypoint = 2, targetReached = 3
        case gpsLost = 4, warning = 5, information = 6, speed = 7
    }

    /// NOT a boolean - values from the official app's `Visibility.binary()`.
    enum Visibility: UInt8 {
        case off = 1, half = 2, full = 3
    }

    enum HandlebarButton: Int, CaseIterable {
        case set = 0, back = 1, down = 2, up = 3
    }

    // MARK: Slot widths (characters) from the official app's label classes

    static let turnDistanceMax = 8
    static let turnInfoMax = 16
    static let turnRoadMax = 32
    static let etaMax = 8
    static let remainingDistanceMax = 8
    static let notificationMax = 16

    // MARK: Payload builders (plaintext - encrypt with BccuCrypto.encryptData before writing)

    /// [visibility][icon]
    static func turnIconPayload(_ icon: UInt8, visibility: Visibility = .full) -> [UInt8] {
        [visibility.rawValue, icon]
    }

    /// [visibility][icon][UTF-8 text, max 16 chars]
    static func notificationPayload(_ icon: NotificationIcon, text: String, visibility: Visibility = .full) -> [UInt8] {
        let t = String(text.prefix(notificationMax))
        return [visibility.rawValue, icon.rawValue] + Array(t.utf8)
    }

    /// [bit0 = guidanceOn | bit1 = gpsIconOn][volume 0-100, 255 = unset]
    static func navigationStatePayload(guidanceOn: Bool, gpsIconOn: Bool, volume: UInt8 = 255) -> [UInt8] {
        let flags: UInt8 = (guidanceOn ? 1 : 0) | ((gpsIconOn ? 1 : 0) << 1)
        return [flags, volume]
    }

    /// Shared [visibility][UTF-8 text] shape for 0705/0706/0707/0708/0709.
    static func labelPayload(_ text: String, maxLen: Int, visibility: Visibility = .full) -> [UInt8] {
        [visibility.rawValue] + Array(elipse(text, maxLen).utf8)
    }

    /// Official-app truncation: fits -> unchanged, else cut to maxLen-3 and append "...".
    static func elipse(_ text: String, _ maxLen: Int) -> String {
        if text.count <= maxLen { return text }
        if maxLen <= 3 { return String(text.prefix(maxLen)) }
        return String(text.prefix(maxLen - 3)) + "..."
    }

    /// The dash font is ASCII only: map anything else to a space, collapse whitespace.
    static func asciiClean(_ s: String) -> String {
        let folded = s.folding(options: [.diacriticInsensitive, .widthInsensitive], locale: nil)
        let mapped = String(folded.unicodeScalars.map { (32...126).contains($0.value) ? Character($0) : " " })
        return mapped.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
    }

    /// Decrypted+unframed RCM payload: byte16 == 0xFF -> active, byte17 = pressed bitmask.
    static func parseRcm(_ v: [UInt8]) -> (active: Bool, pressed: Set<HandlebarButton>) {
        let active = v.count > 16 && v[16] == 0xFF
        let mask = v.count > 17 ? Int(v[17]) : 0
        let pressed = Set(HandlebarButton.allCases.filter { (mask >> $0.rawValue) & 1 == 1 })
        return (active, pressed)
    }
}

import AppKit
import CoreServices
import Foundation

struct MusicProcess: Equatable, Sendable {
    static let bundleID = "com.apple.Music"

    let pid: pid_t
    let launchedAt: Date?

    static var running: Self? {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .first { !$0.isTerminated }
            .map { Self(pid: $0.processIdentifier, launchedAt: $0.launchDate) }
    }

    func isRunning() -> Bool {
        guard let app = NSRunningApplication(processIdentifier: pid) else { return false }
        return app.bundleIdentifier == Self.bundleID && !app.isTerminated && app.launchDate == launchedAt
    }
}

struct MusicSession: Equatable, Sendable {
    let process: MusicProcess
    let generation: UInt64
}

enum MusicEventError: LocalizedError, Equatable {
    case processGone, consentNeeded, permissionDenied, timedOut, trackChanged, unsupported, malformedReply
    case appleEvent(OSStatus)

    init(status: OSStatus) {
        switch status {
        case -600, -609: self = .processGone
        case OSStatus(errAEEventWouldRequireUserConsent): self = .consentNeeded
        case OSStatus(errAEEventNotPermitted): self = .permissionDenied
        case OSStatus(errAETimeout): self = .timedOut
        default: self = .appleEvent(status)
        }
    }

    var errorDescription: String? {
        switch self {
        case .processGone: "Music is no longer available."
        case .consentNeeded: "Allow TuneBar to control Music."
        case .permissionDenied: "Music automation requires permission in System Settings."
        case .timedOut: "Music took too long to respond."
        case .trackChanged: "The active track changed."
        case .unsupported: "This action is unavailable for the active track."
        case .malformedReply: "Music returned an unexpected response."
        case .appleEvent(let code): "Music could not complete the request (\(code))."
        }
    }
}

protocol MusicEvents: Sendable {
    func requestConsent(for session: MusicSession) async throws
    func read(_ session: MusicSession) async throws -> MediaSnapshot?
    func send(_ command: MediaCommand, track: TrackIdentity, session: MusicSession) async throws
    func artwork(for track: TrackIdentity, session: MusicSession) async throws -> Data?
}

final class NativeMusicEvents: MusicEvents, Sendable {
    private let queue = DispatchQueue(label: "local.tunebar.music-events", qos: .userInitiated)

    func requestConsent(for session: MusicSession) async throws {
        try await onQueue {
            guard session.process.isRunning() else { throw MusicEventError.processGone }
            let address = NSAppleEventDescriptor(processIdentifier: session.process.pid)
            let status = AEDeterminePermissionToAutomateTarget(
                address.aeDesc, AEEventClass(typeWildCard), AEEventID(typeWildCard), true
            )
            guard status == noErr else { throw MusicEventError(status: status) }
        }
    }

    func read(_ session: MusicSession) async throws -> MediaSnapshot? {
        try await onQueue { try Transaction(session: session).snapshot() }
    }

    func artwork(for track: TrackIdentity, session: MusicSession) async throws -> Data? {
        try await onQueue { try Transaction(session: session).artwork(for: track) }
    }

    func send(_ command: MediaCommand, track: TrackIdentity, session: MusicSession) async throws {
        try await onQueue { try Transaction(session: session).send(command, expectedTrack: track) }
    }

    private func onQueue<Value: Sendable>(_ work: @escaping @Sendable () throws -> Value) async throws -> Value {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { continuation.resume(with: Result(catching: work)) }
        }
    }
}

private struct Transaction {
    private enum Property: UInt32 {
        // Music.app's installed scripting dictionary.
        case currentTrack = 0x7054726b    // pTrk
        case playbackState = 0x70506c53  // pPlS
        case position = 0x70506f73       // pPos
        case title = 0x706e616d          // pnam
        case artist = 0x70417274         // pArt
        case album = 0x70416c62          // pAlb
        case duration = 0x70447572       // pDur
        case persistentID = 0x70504953   // pPIS
        case rawArtwork = 0x70526177     // pRaw
        case shuffle = 0x70536845        // pShE
        case repeatMode = 0x70527074     // pRpt
        case favorite = 0x704c6f76       // pLov
        case volume = 0x70566f6c         // pVol
    }

    private let session: MusicSession
    private let address: NSAppleEventDescriptor
    private let deadline = ContinuousClock.now + .milliseconds(2_500)

    init(session: MusicSession) {
        self.session = session
        address = NSAppleEventDescriptor(processIdentifier: session.process.pid)
    }

    func snapshot() throws -> MediaSnapshot? {
        guard let track = try currentTrack() else { return nil }
        let title = try field(.title, of: track)?.stringValue
        let artist = try field(.artist, of: track)?.stringValue
        let album = try field(.album, of: track)?.stringValue
        let duration = try number(.duration, of: track)
        let identity = try identity(of: track)
        let playback = try playbackState()
        let position = try number(.position)
        let sampledAt = ContinuousClock.now
        let options = MusicOptions(
            shuffle: (try? field(.shuffle)?.coerce(toDescriptorType: DescType(typeBoolean)))?.booleanValue,
            repeatMode: (try? field(.repeatMode)).flatMap { Self.repeatMode(for: $0.enumCodeValue) },
            favorite: (try? field(.favorite, of: track)?.coerce(toDescriptorType: DescType(typeBoolean)))?.booleanValue,
            volume: (try? field(.volume)?.coerce(toDescriptorType: DescType(typeSInt32))).map { Int($0.int32Value) }
        )
        guard let after = try currentTrack(), track.data == after.data else {
            throw MusicEventError.trackChanged
        }

        return MediaSnapshot(
            identity: identity,
            title: title ?? "Unknown track", artist: artist, album: album,
            durationSeconds: duration, positionSeconds: position, sampledAt: sampledAt, playback: playback,
            capabilities: MediaCapabilities(
                canPlay: true, canPause: true, canNext: true, canPrevious: true,
                canSeek: duration != nil && position != nil
            ),
            options: options
        )
    }

    func artwork(for expectedTrack: TrackIdentity) throws -> Data? {
        guard let track = try currentTrack(), try identity(of: track) == expectedTrack else {
            throw MusicEventError.trackChanged
        }
        let artwork = try objectSpecifier(
            desiredClass: 0x63417274, // cArt
            keyForm: DescType(formAbsolutePosition),
            keyData: NSAppleEventDescriptor(int32: 1),
            container: track
        )
        guard let raw = try field(.rawArtwork, of: artwork) else { return nil }
        let byteCount = AEGetDescDataSize(raw.aeDesc)
        guard byteCount > 0, byteCount <= ArtworkDecoder.maximumBytes else { return nil }
        guard let after = try currentTrack(), track.data == after.data else {
            throw MusicEventError.trackChanged
        }
        return raw.data
    }

    private func identity(of track: NSAppleEventDescriptor) throws -> TrackIdentity {
        let itemKey: String
        let persistentID = try field(.persistentID, of: track)?.stringValue
        if let persistentID, !persistentID.isEmpty, persistentID.contains(where: { $0 != "0" }) {
            itemKey = "music:\(persistentID)"
        } else {
            itemKey = "specifier:\(track.data.base64EncodedString())"
        }
        return TrackIdentity(sessionGeneration: session.generation, itemKey: itemKey)
    }

    func send(_ command: MediaCommand, expectedTrack: TrackIdentity) throws {
        let transportID: AEEventID? = switch command {
        case .play: 0x506c6179 // Play
        case .pause: 0x50617573 // Paus
        case .next: 0x4e657874 // Next
        case .previous: 0x50726576 // Prev
        default: nil
        }
        if let transportID {
            guard let track = try currentTrack(), try identity(of: track) == expectedTrack,
                  let after = try currentTrack(), track.data == after.data else {
                throw MusicEventError.trackChanged
            }
            _ = try reply(to: makeEvent(class: 0x686f6f6b, id: transportID)) // hook
            return
        }

        guard let snapshot = try snapshot(), snapshot.identity == expectedTrack else {
            throw MusicEventError.trackChanged
        }
        switch command {
        case .seek(let seconds):
            guard snapshot.canSeek, seconds.isFinite, let duration = snapshot.durationSeconds else {
                throw MusicEventError.unsupported
            }
            try set(.position, to: NSAppleEventDescriptor(double: min(max(seconds, 0), duration)))
            return
        case .setShuffle(let value):
            guard snapshot.options.shuffle != nil else { throw MusicEventError.unsupported }
            try set(.shuffle, to: NSAppleEventDescriptor(boolean: value))
            return
        case .setRepeat(let mode):
            guard snapshot.options.repeatMode != nil else { throw MusicEventError.unsupported }
            try set(.repeatMode, to: NSAppleEventDescriptor(enumCode: Self.repeatCode(for: mode)))
            return
        case .setFavorite(let value):
            guard snapshot.options.favorite != nil,
                  let track = try currentTrack(), try identity(of: track) == snapshot.identity else {
                throw MusicEventError.trackChanged
            }
            try set(.favorite, to: NSAppleEventDescriptor(boolean: value), of: track)
            return
        case .setVolume(let value):
            guard snapshot.options.volume != nil else { throw MusicEventError.unsupported }
            try set(.volume, to: NSAppleEventDescriptor(int32: Int32(min(max(0, value), 100))))
            return
        default:
            throw MusicEventError.unsupported
        }
    }

    private static let repeatCodes: [MusicRepeat: DescType] = [
        .off: 0x6b52704f, // kRpO
        .one: 0x6b527031, // kRp1
        .all: 0x6b416c6c, // kAll
    ]

    private static func repeatMode(for code: DescType) -> MusicRepeat? {
        repeatCodes.first { $0.value == code }?.key
    }

    private static func repeatCode(for mode: MusicRepeat) -> DescType {
        repeatCodes[mode, default: 0x6b52704f]
    }

    private func set(_ name: Property, to value: NSAppleEventDescriptor, of container: NSAppleEventDescriptor? = nil) throws {
        let event = makeEvent(class: AEEventClass(kAECoreSuite), id: AEEventID(kAESetData))
        event.setParam(try property(name, of: container), forKeyword: AEKeyword(keyDirectObject))
        event.setParam(value, forKeyword: AEKeyword(keyAEData))
        _ = try reply(to: event)
    }

    private func currentTrack() throws -> NSAppleEventDescriptor? {
        guard let track = try field(.currentTrack) else { return nil }
        guard track.descriptorType == typeObjectSpecifier, !track.data.isEmpty else {
            throw MusicEventError.malformedReply
        }
        return track
    }

    private func playbackState() throws -> PlaybackState {
        let descriptor = try get(.playbackState)
        switch descriptor?.enumCodeValue {
        case 0x6b505350: return .playing // kPSP
        case 0x6b505370: return .paused  // kPSp
        case 0x6b505353: return .stopped // kPSS
        default: return .unknown
        }
    }

    private func number(_ name: Property, of container: NSAppleEventDescriptor? = nil) throws -> Double? {
        try field(name, of: container)?.coerce(toDescriptorType: DescType(typeIEEE64BitFloatingPoint))?.doubleValue
    }

    private func field(_ name: Property, of container: NSAppleEventDescriptor? = nil) throws -> NSAppleEventDescriptor? {
        do {
            let result = try get(name, of: container)
            guard let result, result.descriptorType != typeNull else { return nil }
            if result.descriptorType == typeType && result.typeCodeValue == 0x6d736e67 { return nil } // msng
            return result
        } catch MusicEventError.appleEvent(OSStatus(errAENoSuchObject)) {
            return nil
        } catch MusicEventError.appleEvent(OSStatus(errAEEventNotHandled)) where name != .currentTrack {
            return nil
        }
    }

    private func get(_ name: Property, of container: NSAppleEventDescriptor? = nil) throws -> NSAppleEventDescriptor? {
        let event = makeEvent(class: AEEventClass(kAECoreSuite), id: AEEventID(kAEGetData))
        event.setParam(try property(name, of: container), forKeyword: AEKeyword(keyDirectObject))
        return try reply(to: event).paramDescriptor(forKeyword: AEKeyword(keyDirectObject))
    }

    private func property(_ name: Property, of container: NSAppleEventDescriptor? = nil) throws -> NSAppleEventDescriptor {
        try objectSpecifier(
            desiredClass: DescType(cProperty),
            keyForm: DescType(formPropertyID),
            keyData: NSAppleEventDescriptor(typeCode: name.rawValue),
            container: container ?? NSAppleEventDescriptor.null()
        )
    }

    private func objectSpecifier(
        desiredClass: DescType, keyForm: DescType, keyData: NSAppleEventDescriptor, container: NSAppleEventDescriptor
    ) throws -> NSAppleEventDescriptor {
        let record = NSAppleEventDescriptor.record()
        record.setDescriptor(NSAppleEventDescriptor(typeCode: desiredClass), forKeyword: AEKeyword(keyAEDesiredClass))
        record.setDescriptor(NSAppleEventDescriptor(enumCode: keyForm), forKeyword: AEKeyword(keyAEKeyForm))
        record.setDescriptor(keyData, forKeyword: AEKeyword(keyAEKeyData))
        record.setDescriptor(container, forKeyword: AEKeyword(keyAEContainer))
        // The four-field record above is a standard Apple Event object specifier.
        guard let specifier = record.coerce(toDescriptorType: DescType(typeObjectSpecifier)) else {
            throw MusicEventError.malformedReply
        }
        return specifier
    }

    private func makeEvent(class eventClass: AEEventClass, id: AEEventID) -> NSAppleEventDescriptor {
        NSAppleEventDescriptor(eventClass: eventClass, eventID: id, targetDescriptor: address,
                               returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
    }

    private func reply(to event: NSAppleEventDescriptor) throws -> NSAppleEventDescriptor {
        guard session.process.isRunning() else { throw MusicEventError.processGone }
        let left = ContinuousClock.now.duration(to: deadline).components
        let seconds = Double(left.seconds) + Double(left.attoseconds) / 1e18
        guard seconds > 0 else { throw MusicEventError.timedOut }

        var rawReply = AEDesc()
        let mode = AESendMode(kAEWaitReply | kAENeverInteract | kAEDoNotPromptForUserConsent)
        let status = AESendMessage(event.aeDesc, &rawReply, mode, Int(ceil(seconds * 60)))
        guard status == noErr else {
            AEDisposeDesc(&rawReply)
            throw MusicEventError(status: status)
        }
        let response = NSAppleEventDescriptor(aeDescNoCopy: &rawReply)
        if let code = response.paramDescriptor(forKeyword: AEKeyword(keyErrorNumber))?.int32Value, code != noErr {
            throw MusicEventError(status: code)
        }
        return response
    }
}

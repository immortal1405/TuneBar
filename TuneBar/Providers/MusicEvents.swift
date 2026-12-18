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

enum MusicOptionSupport {
    static let radioTunerPlaylistClass: DescType = 0x63525450 // cRTP

    static func isSupported(hasFiniteDuration: Bool, playlistClass: DescType?) -> Bool {
        hasFiniteDuration && playlistClass != radioTunerPlaylistClass
    }
}

enum MusicEventError: LocalizedError, Equatable {
    case processGone, consentNeeded, permissionDenied, timedOut, trackChanged, unsupported, malformedReply
    case settingUnconfirmed(String)
    case seekUnconfirmed
    case playbackUnconfirmed
    case outputUnconfirmed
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
        case .settingUnconfirmed(let setting): "Music didn’t change \(setting) for this playback."
        case .seekUnconfirmed: "Music didn’t confirm the seek. Showing its actual playback position."
        case .playbackUnconfirmed: "Music didn’t confirm the playback change."
        case .outputUnconfirmed: "Music didn’t confirm the audio output change."
        case .appleEvent(let code): "Music could not complete the request (\(code))."
        }
    }
}

enum MusicSnapshotDetail: Hashable, Sendable {
    case playback, options, shuffle, loop, favorite

    func merging(_ readback: MusicOptions, into current: MusicOptions) -> MusicOptions {
        var merged = current
        switch self {
        case .playback: break
        case .options: return readback
        case .shuffle: merged.shuffle = readback.shuffle
        case .loop: merged.repeatMode = readback.repeatMode
        case .favorite: merged.favorite = readback.favorite
        }
        return merged
    }
}

protocol MusicEvents: Sendable {
    func requestConsent(for session: MusicSession) async throws
    func read(_ session: MusicSession) async throws -> MediaSnapshot?
    func readAfterCommand(_ session: MusicSession) async throws -> MediaSnapshot?
    func sample(_ session: MusicSession, reusing previous: MediaSnapshot?, detail: MusicSnapshotDetail,
                afterCommand: Bool) async throws -> MediaSnapshot?
    func send(_ command: MediaCommand, track: TrackIdentity, session: MusicSession) async throws
    func sendTransport(_ command: MediaCommand, previousTrack: TrackIdentity, session: MusicSession) async throws
    func artwork(for track: TrackIdentity, session: MusicSession) async throws -> Data?
    func outputs(_ session: MusicSession) async throws -> [MusicOutput]
    func isOutputSelected(_ output: MusicOutput, session: MusicSession) async throws -> Bool
}

extension MusicEvents {
    func readAfterCommand(_ session: MusicSession) async throws -> MediaSnapshot? {
        try await read(session)
    }

    func sample(_ session: MusicSession, reusing previous: MediaSnapshot?, detail: MusicSnapshotDetail,
                afterCommand: Bool) async throws -> MediaSnapshot? {
        if afterCommand { return try await readAfterCommand(session) }
        return try await read(session)
    }

    func sendTransport(_ command: MediaCommand, previousTrack: TrackIdentity, session: MusicSession) async throws {
        try await send(command, track: previousTrack, session: session)
    }

    func isOutputSelected(_ output: MusicOutput, session: MusicSession) async throws -> Bool {
        try await outputs(session).contains { $0.id == output.id && $0.name == output.name && $0.selected }
    }
}

final class NativeMusicEvents: MusicEvents, Sendable {
    private let queue = DispatchQueue(label: "local.tunebar.music-events", qos: .userInitiated)
    private let artworkQueue = DispatchQueue(label: "local.tunebar.music-artwork", qos: .utility)
    private let commandQueue = DispatchQueue(label: "local.tunebar.music-commands", qos: .userInitiated)
    private let confirmationQueue = DispatchQueue(label: "local.tunebar.music-confirmation", qos: .userInitiated)
    private let outputQueue = DispatchQueue(label: "local.tunebar.music-outputs", qos: .userInitiated)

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
        try await onQueue(artworkQueue) { try Transaction(session: session).artwork(for: track) }
    }

    func readAfterCommand(_ session: MusicSession) async throws -> MediaSnapshot? {
        try await onQueue(commandQueue) { try Transaction(session: session).snapshot() }
    }

    func sample(_ session: MusicSession, reusing previous: MediaSnapshot?, detail: MusicSnapshotDetail,
                afterCommand: Bool) async throws -> MediaSnapshot? {
        // Readbacks must not occupy the queue used to dispatch clicks.
        let target = afterCommand ? confirmationQueue : queue
        return try await onQueue(target) { try Transaction(session: session).snapshot(reusing: previous, detail: detail) }
    }

    func send(_ command: MediaCommand, track: TrackIdentity, session: MusicSession) async throws {
        try await onQueue(commandQueue) { try Transaction(session: session).send(command, expectedTrack: track) }
    }

    func sendTransport(_ command: MediaCommand, previousTrack: TrackIdentity, session: MusicSession) async throws {
        try await onQueue(commandQueue) { try Transaction(session: session).send(command, expectedTrack: nil) }
    }

    func outputs(_ session: MusicSession) async throws -> [MusicOutput] {
        try await onQueue(outputQueue) { try Transaction(session: session).outputs() }
    }

    func isOutputSelected(_ output: MusicOutput, session: MusicSession) async throws -> Bool {
        try await onQueue(outputQueue) { try Transaction(session: session).isOutputSelected(output) }
    }

    private func onQueue<Value: Sendable>(
        _ target: DispatchQueue? = nil, _ work: @escaping @Sendable () throws -> Value
    ) async throws -> Value {
        try await withCheckedThrowingContinuation { continuation in
            (target ?? queue).async { continuation.resume(with: Result(catching: work)) }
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
        case databaseID = 0x70444944     // pDID
        case rawArtwork = 0x70526177     // pRaw
        case pictureArtwork = 0x70504354 // pPCT
        case artworkDownloaded = 0x70446c41 // pDlA
        case currentPlaylist = 0x70506c61 // pPla
        case objectClass = 0x70636c73    // pcls
        case shuffle = 0x70536845        // pShE
        case repeatMode = 0x70527074     // pRpt
        case favorite = 0x704c6f76       // pLov
        case properties = 0x70414c4c     // pALL
        case currentOutputs = 0x70415044 // pAPD
        case id = 0x49442020             // ID
        case available = 0x70417661      // pAva
        case supportsAudio = 0x70417564  // pAud
        case selected = 0x73656c63       // selc
    }

    private let session: MusicSession
    private let address: NSAppleEventDescriptor
    private let deadline = ContinuousClock.now + .milliseconds(2_500)

    init(session: MusicSession) {
        self.session = session
        address = NSAppleEventDescriptor(processIdentifier: session.process.pid)
    }

    func snapshot(reusing previous: MediaSnapshot? = nil, detail: MusicSnapshotDetail = .options) throws -> MediaSnapshot? {
        guard let track = try currentTrack() else { return nil }
        let identity = try identity(of: track)
        let cached = previous?.identity == identity ? previous : nil
        let title: String?
        let artist: String?
        let album: String?
        let duration: Double?
        if let cached {
            title = cached.title == "Unknown track" ? try field(.title, of: track)?.stringValue : cached.title
            artist = cached.artist
            album = cached.album
            duration = try cached.durationSeconds ?? number(.duration, of: track)
        } else {
            title = try field(.title, of: track)?.stringValue
            artist = try field(.artist, of: track)?.stringValue
            album = try field(.album, of: track)?.stringValue
            duration = try number(.duration, of: track)
        }
        let hasFiniteDuration = duration.map { $0.isFinite && $0 > 0 } ?? false
        let options = options(for: track, refreshing: cached == nil ? .options : detail,
                              previous: cached?.options, hasFiniteDuration: hasFiniteDuration)
        let playback = try playbackState()
        let position = try number(.position)
        let sampledAt = ContinuousClock.now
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

    private func options(for track: NSAppleEventDescriptor, refreshing detail: MusicSnapshotDetail,
                         previous: MusicOptions?, hasFiniteDuration: Bool) -> MusicOptions {
        let readsShuffle = detail == .options || detail == .shuffle
        let readsLoop = detail == .options || detail == .loop
        var result = previous ?? MusicOptions()
        if readsShuffle || readsLoop {
            let playlistClass = hasFiniteDuration ? currentPlaylistClass() : nil
            let supported = MusicOptionSupport.isSupported(
                hasFiniteDuration: hasFiniteDuration,
                playlistClass: playlistClass
            )
            if readsShuffle {
                result.shuffle = supported
                    ? (try? field(.shuffle)?.coerce(toDescriptorType: DescType(typeBoolean)))?.booleanValue
                    : nil
            }
            if readsLoop {
                result.repeatMode = supported
                    ? (try? field(.repeatMode)).flatMap { Self.repeatMode(for: $0.enumCodeValue) }
                    : nil
            }
        }
        if detail == .options || detail == .favorite {
            result.favorite = (try? field(.favorite, of: track)?.coerce(toDescriptorType: DescType(typeBoolean)))?.booleanValue
        }
        return result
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
        if let downloaded = (try? field(.artworkDownloaded, of: artwork)?
            .coerce(toDescriptorType: DescType(typeBoolean)))?.booleanValue,
           !downloaded {
            // Music.app can expose stale image bytes from an earlier song when artwork is not downloaded.
            return nil
        }
        for property in [Property.rawArtwork, .pictureArtwork] {
            guard let descriptor = try? field(property, of: artwork) else { continue }
            let byteCount = AEGetDescDataSize(descriptor.aeDesc)
            guard byteCount > 0, byteCount <= ArtworkDecoder.maximumBytes else { continue }
            let data = descriptor.data
            guard ArtworkDecoder.canRead(data) else { continue }
            guard let after = try currentTrack(), track.data == after.data else {
                throw MusicEventError.trackChanged
            }
            return data
        }
        return nil
    }

    private func currentPlaylistClass() -> DescType? {
        guard let playlist = try? field(.currentPlaylist) else { return nil }
        return try? field(.objectClass, of: playlist)?.typeCodeValue
    }

    private func supportsPlaybackOptions(for track: NSAppleEventDescriptor) throws -> Bool {
        let duration = try number(.duration, of: track)
        let hasFiniteDuration = duration.map { $0.isFinite && $0 > 0 } ?? false
        guard hasFiniteDuration else { return false }
        return MusicOptionSupport.isSupported(hasFiniteDuration: true, playlistClass: currentPlaylistClass())
    }

    private func identity(of track: NSAppleEventDescriptor) throws -> TrackIdentity {
        let itemKey: String
        let persistentID = try field(.persistentID, of: track)?.stringValue
        if let persistentID, !persistentID.isEmpty, persistentID.contains(where: { $0 != "0" }) {
            itemKey = "music:\(persistentID)"
        } else if let databaseID = try? field(.databaseID, of: track)?.int32Value, databaseID > 0 {
            itemKey = "database:\(databaseID)"
        } else {
            itemKey = "specifier:\(track.data.base64EncodedString())"
        }
        return TrackIdentity(sessionGeneration: session.generation, itemKey: itemKey)
    }

    func send(_ command: MediaCommand, expectedTrack: TrackIdentity?) throws {
        if case .selectOutput(let output) = command {
            guard let expectedTrack else { throw MusicEventError.trackChanged }
            try selectOutput(output, expectedTrack: expectedTrack)
            return
        }
        let transportID: AEEventID? = switch command {
        case .play: 0x506c6179 // Play
        case .pause: 0x50617573 // Paus
        case .next: 0x4e657874 // Next
        case .previous: 0x50726576 // Prev
        default: nil
        }
        if let transportID {
            if let expectedTrack { _ = try checkedTrack(expectedTrack) }
            _ = try reply(to: makeEvent(class: 0x686f6f6b, id: transportID)) // hook
            return
        }

        guard let expectedTrack else { throw MusicEventError.trackChanged }
        let track = try checkedTrack(expectedTrack)
        switch command {
        case .seek(let seconds):
            guard seconds.isFinite, let duration = try number(.duration, of: track), duration.isFinite, duration > 0,
                  let position = try number(.position), position.isFinite, position >= 0 else {
                throw MusicEventError.unsupported
            }
            try ensureCurrent(track)
            try set(.position, to: NSAppleEventDescriptor(double: min(max(seconds, 0), duration)))
            return
        case .setShuffle(let value):
            guard try supportsPlaybackOptions(for: track),
                  (try? field(.shuffle)?.coerce(toDescriptorType: DescType(typeBoolean))) != nil else {
                throw MusicEventError.unsupported
            }
            try ensureCurrent(track)
            try set(.shuffle, to: NSAppleEventDescriptor(boolean: value))
            return
        case .setRepeat(let mode):
            guard try supportsPlaybackOptions(for: track),
                  (try? field(.repeatMode)).flatMap({ Self.repeatMode(for: $0.enumCodeValue) }) != nil else {
                throw MusicEventError.unsupported
            }
            try ensureCurrent(track)
            try set(.repeatMode, to: NSAppleEventDescriptor(enumCode: Self.repeatCode(for: mode)))
            return
        case .setFavorite(let value):
            guard try field(.favorite, of: track)?.coerce(toDescriptorType: DescType(typeBoolean)) != nil else {
                throw MusicEventError.unsupported
            }
            try ensureCurrent(track)
            try set(.favorite, to: NSAppleEventDescriptor(boolean: value), of: track)
            return
        default:
            throw MusicEventError.unsupported
        }
    }

    private static let outputClass: DescType = 0x63415044 // cAPD

    func outputs() throws -> [MusicOutput] {
        try records(of: Self.outputClass).compactMap(Self.output)
    }

    func isOutputSelected(_ output: MusicOutput) throws -> Bool {
        let destination = try object(Self.outputClass, id: output.id)
        guard let record = try field(.properties, of: destination), let current = Self.output(record) else { return false }
        return current.id == output.id && current.name == output.name && current.selected
    }

    private static func output(_ record: NSAppleEventDescriptor) -> MusicOutput? {
        guard record.forKeyword(Property.available.rawValue)?.booleanValue == true,
              record.forKeyword(Property.supportsAudio.rawValue)?.booleanValue == true,
              let id = record.forKeyword(Property.id.rawValue)?.int32Value,
              let name = record.forKeyword(Property.title.rawValue)?.stringValue, !name.isEmpty,
              let selected = record.forKeyword(Property.selected.rawValue)?.booleanValue else { return nil }
        return MusicOutput(id: id, name: name, selected: selected)
    }

    private func selectOutput(_ output: MusicOutput, expectedTrack: TrackIdentity) throws {
        let destination = try object(Self.outputClass, id: output.id)
        guard let record = try field(.properties, of: destination),
              let current = Self.output(record), current.name == output.name else {
            throw MusicEventError.unsupported
        }
        _ = try checkedTrack(expectedTrack)
        let selection = NSAppleEventDescriptor.list()
        selection.insert(destination, at: 1)
        try set(.currentOutputs, to: selection)
    }

    private func checkedTrack(_ expectedTrack: TrackIdentity) throws -> NSAppleEventDescriptor {
        guard let track = try currentTrack(), try identity(of: track) == expectedTrack else {
            throw MusicEventError.trackChanged
        }
        try ensureCurrent(track)
        return track
    }

    private func ensureCurrent(_ track: NSAppleEventDescriptor) throws {
        guard let after = try currentTrack(), track.data == after.data else { throw MusicEventError.trackChanged }
    }

    private func object(_ type: DescType, id: Int32) throws -> NSAppleEventDescriptor {
        try objectSpecifier(
            desiredClass: type, keyForm: DescType(formUniqueID), keyData: NSAppleEventDescriptor(int32: id),
            container: NSAppleEventDescriptor.null()
        )
    }

    private func records(of type: DescType) throws -> [NSAppleEventDescriptor] {
        let ordinal = NSAppleEventDescriptor(enumCode: DescType(kAEAll))
        guard let all = NSAppleEventDescriptor(descriptorType: DescType(typeAbsoluteOrdinal), data: ordinal.data) else {
            throw MusicEventError.malformedReply
        }
        let collection = try objectSpecifier(
            desiredClass: type, keyForm: DescType(formAbsolutePosition),
            keyData: all, container: NSAppleEventDescriptor.null()
        )
        guard let list = try field(.properties, of: collection), list.descriptorType == typeAEList else {
            throw MusicEventError.malformedReply
        }
        return (0..<list.numberOfItems).compactMap { list.atIndex($0 + 1) }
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
        guard kill(session.process.pid, 0) == 0 || errno == EPERM else { throw MusicEventError.processGone }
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

import Foundation
import AVFoundation
import MediaPlayer
import Observation
import ShelfCore
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

public enum SleepTimer: Equatable, Sendable {
    case off
    case at(Date)
    case endOfChapter

    public var label: String? {
        switch self {
        case .off: nil
        case .endOfChapter: "end of chapter"
        case .at(let d): "\(max(1, Int(d.timeIntervalSinceNow / 60) + 1)) min"
        }
    }
}

/// Plays an audiobook's tracks one after another (downloaded file if there is one, else streamed), with
/// lock screen / Control Center controls, speed, skip 15/30, sleep timer, and position saved to the library.
@MainActor @Observable
public final class AudioPlayer {
    public private(set) var itemID: String?
    public private(set) var tracks: [AudioTrack] = []
    public private(set) var trackIndex = 0
    public private(set) var time: TimeInterval = 0
    public private(set) var trackDuration: TimeInterval = 0
    public private(set) var isPlaying = false
    public private(set) var isBuffering = false
    public private(set) var error: String?
    public var rate: Float = 1 { didSet { if isPlaying { player.rate = rate }; UserDefaults.standard.set(rate, forKey: "playbackRate"); updateNowPlaying() } }
    public private(set) var sleep: SleepTimer = .off
    /// Player volume 0…1 (the Mac Now Playing window has a volume row; iPhone uses the system volume).
    public var volume: Float = 1 { didSet { player.volume = volume } }

    public static let rates: [Float] = [0.75, 1, 1.1, 1.25, 1.5, 1.75, 2]

    @ObservationIgnored private let player = AVPlayer()
    @ObservationIgnored private let library: LibraryStore
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var endObserver: NSObjectProtocol?
    @ObservationIgnored private var statusObservation: NSKeyValueObservation?
    @ObservationIgnored private var lastSave = Date.distantPast
    @ObservationIgnored private var artwork: MPMediaItemArtwork?
    @ObservationIgnored private var commandsReady = false

    public init(library: LibraryStore) {
        self.library = library
        let saved = UserDefaults.standard.float(forKey: "playbackRate")
        rate = saved > 0 ? saved : 1
        player.automaticallyWaitsToMinimizeStalling = true
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main) { [weak self] t in
            MainActor.assumeIsolated { self?.tick(t.seconds) }
        }
    }

    public var item: ShelfItem? { itemID.flatMap { library.item($0) } }
    public var track: AudioTrack? { tracks.indices.contains(trackIndex) ? tracks[trackIndex] : nil }
    public var bookDuration: TimeInterval { tracks.compactMap(\.duration).reduce(0, +) }
    public var elapsedInBook: TimeInterval { tracks.prefix(trackIndex).compactMap(\.duration).reduce(0, +) + time }
    public var remainingInBook: TimeInterval { max(0, bookDuration - elapsedInBook) }
    public var remainingInTrack: TimeInterval { max(0, (trackDuration > 0 ? trackDuration : track?.duration ?? 0) - time) }

    // MARK: Loading

    /// Opens an audiobook at its saved spot. `autoplay` starts playback.
    public func open(_ item: ShelfItem, autoplay: Bool = true) {
        guard !item.tracks.isEmpty else { error = "No chapters to play"; return }
        if itemID == item.id {
            if autoplay { play() }
            return
        }
        saveNow()
        setupSession()
        itemID = item.id
        tracks = item.tracks
        error = nil
        let pos = item.position
        let index = min(max(pos?.chapter ?? 0, 0), tracks.count - 1)
        load(index, at: pos?.progression ?? 0, play: autoplay)
        loadArtwork(item.book.coverURL)
        library.update(item.id) { $0.lastOpened = .now }
        setupRemoteCommands()
    }

    private func load(_ index: Int, at seconds: TimeInterval, play: Bool) {
        guard let item, tracks.indices.contains(index) else { return }
        trackIndex = index
        time = seconds
        trackDuration = tracks[index].duration ?? 0
        let url = library.playableURL(item, tracks[index])
        let playerItem = AVPlayerItem(url: url)
        statusObservation = playerItem.observe(\.status) { [weak self] it, _ in
            let failed = it.status == .failed
            if failed { NSLog("Shelf player: item failed: %@", String(describing: it.error)) }
            let dur = it.duration.seconds
            Task { @MainActor in
                guard let self else { return }
                if failed { self.error = "Couldn't play this chapter"; self.isPlaying = false }
                if dur.isFinite, dur > 0 { self.trackDuration = dur }
                self.updateNowPlaying()
            }
        }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: playerItem, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.trackEnded() }
        }
        player.replaceCurrentItem(with: playerItem)
        if seconds > 0 { player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600)) }
        if play { self.play() } else { updateNowPlaying() }
    }

    private func trackEnded() {
        if sleep == .endOfChapter { sleep = .off; pause(); next(play: false); return }
        if trackIndex + 1 < tracks.count { next(play: true) } else {
            isPlaying = false
            if let id = itemID { library.setFinished(id, true) }
            save(force: true)
        }
    }

    // MARK: Controls

    public func play() {
        guard player.currentItem != nil else { return }
        setupSession()
        player.playImmediately(atRate: rate)
        NSLog("Shelf player: play at %.2f, item status %d", rate, player.currentItem?.status.rawValue ?? -1)
        isPlaying = true
        updateNowPlaying()
    }

    public func pause() {
        NSLog("Shelf player: pause")
        player.pause()
        isPlaying = false
        save(force: true)
        updateNowPlaying()
    }

    public func toggle() { isPlaying ? pause() : play() }

    public func skip(_ seconds: TimeInterval) {
        var target = time + seconds
        if target < 0, trackIndex > 0 {
            let prev = tracks[trackIndex - 1].duration ?? 0
            load(trackIndex - 1, at: max(0, prev + target), play: isPlaying); return
        }
        let dur = trackDuration > 0 ? trackDuration : .infinity
        if target >= dur { if trackIndex + 1 < tracks.count { load(trackIndex + 1, at: target - dur, play: isPlaying) }; return }
        target = max(0, target)
        seek(to: target)
    }

    public func seek(to seconds: TimeInterval) {
        time = seconds
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        updateNowPlaying()
        save(force: true)
    }

    public func next(play: Bool? = nil) { if trackIndex + 1 < tracks.count { load(trackIndex + 1, at: 0, play: play ?? isPlaying) } }
    public func previous() {
        if time > 5 || trackIndex == 0 { seek(to: 0) } else { load(trackIndex - 1, at: 0, play: isPlaying) }
    }
    public func jump(to index: Int) { load(index, at: 0, play: true); save(force: true) }

    public func setSleep(_ timer: SleepTimer) { sleep = timer }

    public func close() {
        pause()
        player.replaceCurrentItem(with: nil)
        itemID = nil
        tracks = []
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    // MARK: Ticking, saving

    private func tick(_ seconds: Double) {
        guard itemID != nil, seconds.isFinite else { return }
        time = seconds
        isBuffering = player.timeControlStatus == .waitingToPlayAtSpecifiedRate
        if case .at(let date) = sleep, date <= .now { sleep = .off; pause() }
        save()
    }

    private func save(force: Bool = false) {
        guard let id = itemID, force || Date.now.timeIntervalSince(lastSave) > 5 else { return }
        lastSave = .now
        let total = bookDuration > 0 ? elapsedInBook / bookDuration : Double(trackIndex) / Double(max(tracks.count, 1))
        let label = track?.title
        library.update(id) { $0.position = ReadingPosition(chapter: trackIndex, progression: time, total: min(total, 1), label: label) }
    }

    public func saveNow() { save(force: true) }

    /// One-line state for tests: playing flag, time, AVPlayer status and why it's waiting.
    public var debugState: String {
        "playing=\(isPlaying) time=\(time) rate=\(player.rate) tcs=\(player.timeControlStatus.rawValue) wait=\(player.reasonForWaitingToPlay?.rawValue ?? "-") item=\(player.currentItem?.status.rawValue ?? -1) err=\(String(describing: player.currentItem?.error)) url=\((player.currentItem?.asset as? AVURLAsset)?.url.absoluteString ?? "-")"
    }

    // MARK: System integration

    private func setupSession() {
        #if os(iOS)
        let s = AVAudioSession.sharedInstance()
        try? s.setCategory(.playback, mode: .spokenAudio, policy: .longFormAudio)
        try? s.setActive(true)
        #endif
    }

    private func loadArtwork(_ url: URL?) {
        artwork = nil
        guard let url else { return }
        Task {
            guard let img = try? await ImageLoader.shared.image(url) else { return }
            self.artwork = Self.makeArtwork(img)
            self.updateNowPlaying()
        }
    }

    /// MediaPlayer calls the image closure on its own queue, so it must not be main-actor isolated.
    nonisolated static func makeArtwork(_ img: PlatformImage) -> MPMediaItemArtwork {
        nonisolated(unsafe) let image = img
        return MPMediaItemArtwork(boundsSize: img.size) { @Sendable _ in image }
    }

    private func updateNowPlaying() {
        guard let item, let track else { return }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyAlbumTitle: item.book.title,
            MPMediaItemPropertyArtist: item.book.authorLine,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: time,
            MPMediaItemPropertyPlaybackDuration: trackDuration,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? Double(rate) : 0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: Double(rate),
            MPNowPlayingInfoPropertyChapterNumber: trackIndex,
            MPNowPlayingInfoPropertyChapterCount: tracks.count,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
        ]
        if let artwork { info[MPMediaItemPropertyArtwork] = artwork }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        #if os(macOS)
        MPNowPlayingInfoCenter.default().playbackState = isPlaying ? .playing : .paused
        #endif
    }

    private func setupRemoteCommands() {
        guard !commandsReady else { return }
        commandsReady = true
        let c = MPRemoteCommandCenter.shared()
        c.playCommand.addTarget { [weak self] _ in MainActor.assumeIsolated { self?.play() }; return .success }
        c.pauseCommand.addTarget { [weak self] _ in MainActor.assumeIsolated { self?.pause() }; return .success }
        c.togglePlayPauseCommand.addTarget { [weak self] _ in MainActor.assumeIsolated { self?.toggle() }; return .success }
        c.skipForwardCommand.preferredIntervals = [30]
        c.skipForwardCommand.addTarget { [weak self] _ in MainActor.assumeIsolated { self?.skip(30) }; return .success }
        c.skipBackwardCommand.preferredIntervals = [15]
        c.skipBackwardCommand.addTarget { [weak self] _ in MainActor.assumeIsolated { self?.skip(-15) }; return .success }
        c.nextTrackCommand.addTarget { [weak self] _ in MainActor.assumeIsolated { self?.next() }; return .success }
        c.previousTrackCommand.addTarget { [weak self] _ in MainActor.assumeIsolated { self?.previous() }; return .success }
        c.changePlaybackPositionCommand.addTarget { [weak self] e in
            guard let e = e as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            MainActor.assumeIsolated { self?.seek(to: e.positionTime) }
            return .success
        }
        c.changePlaybackRateCommand.supportedPlaybackRates = Self.rates.map { NSNumber(value: $0) }
        c.changePlaybackRateCommand.addTarget { [weak self] e in
            guard let e = e as? MPChangePlaybackRateCommandEvent else { return .commandFailed }
            MainActor.assumeIsolated { self?.rate = e.playbackRate }
            return .success
        }
    }
}

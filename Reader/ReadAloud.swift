import AVFoundation
import MediaPlayer
import Observation
import UIKit

#if canImport(MLXAudioTTS) && canImport(MLXAudioCore)
import MLXAudioCore
import MLXAudioTTS
#endif

// MARK: - What the reader page offers to the read-aloud engine

@MainActor
protocol ReadAloudBridge: AnyObject {
    /// Splits the open section into sentences. Returns the sentences and the one to start from.
    func speechPrepare(fromCurrentPage: Bool, completion: @escaping @MainActor ([String], Int, [Bool]) -> Void)
    /// Highlights a sentence and turns to the page it starts on. Calls back with the later page
    /// the sentence runs onto (if any) and how far through the sentence the page break falls (0 to 1).
    func speechHighlight(_ index: Int, completion: @escaping @MainActor (Int?, Double) -> Void)
    func speechShowPage(_ target: Int)
    func speechClear()
    /// Opens the next section. Calls back with false at the end of the book.
    func speechAdvanceToNextSection(completion: @escaping @MainActor (Bool) -> Void)
}

/// Anything that can read a list of sentences aloud, one at a time.
@MainActor
protocol SentenceSpeaking: AnyObject {
    var onSentenceStart: ((Int) -> Void)? { get set }
    var onFinished: (() -> Void)? { get set }
    /// For each sentence: does it end a paragraph? Used to pace the pauses.
    var paragraphEnds: [Bool] { get set }
    func apply(voice: AVSpeechSynthesisVoice?, rate: Float)
    func start(texts: [String], from index: Int)
    func stop()
    func pause()
    func resume()
}

// MARK: - Voice choice

enum SleepTimerOption: Equatable {
    case off
    case minutes(Int)
    case endOfChapter
}

enum NaturalVoice {
    /// True when the voice package is linked into the app.
    static var isAvailable: Bool {
        #if canImport(MLXAudioTTS) && canImport(MLXAudioCore)
        return true
        #else
        return false
        #endif
    }
}

enum ReadAloudSettings {
    static let highlightKey = "folio.readAloud.highlight"
    static let rateKey = "folio.readAloud.rate"
}

enum ReadAloudVoice {
    /// The best installed Apple voice for the device language (premium, then enhanced, then standard).
    /// Novelty voices are left out.
    static func best() -> AVSpeechSynthesisVoice? {
        let language = AVSpeechSynthesisVoice.currentLanguageCode()
        let languagePrefix = String(language.prefix(2))
        let installed = AVSpeechSynthesisVoice.speechVoices().filter {
            $0.identifier.hasPrefix("com.apple.voice.")
        }

        func highestQuality(in voices: [AVSpeechSynthesisVoice]) -> AVSpeechSynthesisVoice? {
            voices.max { $0.quality.rawValue < $1.quality.rawValue }
        }

        if let exact = highestQuality(in: installed.filter { $0.language == language }) {
            return exact
        }
        if let close = highestQuality(in: installed.filter { $0.language.hasPrefix(languagePrefix) }) {
            return close
        }
        return AVSpeechSynthesisVoice(language: language)
    }
}

// MARK: - Speaks a list of sentences, a few ahead so there are no gaps

@MainActor
final class SentenceSpeaker: NSObject, SentenceSpeaking, AVSpeechSynthesizerDelegate {
    var voice: AVSpeechSynthesisVoice?
    var rate: Float = AVSpeechUtteranceDefaultSpeechRate
    var onSentenceStart: ((Int) -> Void)?
    var onFinished: (() -> Void)?
    var paragraphEnds: [Bool] = []

    private let synthesizer = AVSpeechSynthesizer()
    private var texts: [String] = []
    private var indexByUtterance: [ObjectIdentifier: Int] = [:]
    private var nextToQueue = 0
    private var currentIndex = 0
    private let lookahead = 5

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    func apply(voice: AVSpeechSynthesisVoice?, rate: Float) {
        self.voice = voice
        self.rate = rate
    }

    func start(texts: [String], from index: Int) {
        stop()
        if synthesizer.isPaused {
            _ = synthesizer.continueSpeaking()
        }
        self.texts = texts
        currentIndex = index
        nextToQueue = index
        topUp()
    }

    func stop() {
        indexByUtterance.removeAll()
        _ = synthesizer.stopSpeaking(at: .immediate)
    }

    func pause() {
        _ = synthesizer.pauseSpeaking(at: .word)
    }

    func resume() {
        _ = synthesizer.continueSpeaking()
    }

    /// Keeps a few sentences queued after the one being spoken.
    private func topUp() {
        while nextToQueue < texts.count, nextToQueue - currentIndex < lookahead {
            let utterance = AVSpeechUtterance(string: SpeechTextCleaner.clean(texts[nextToQueue], neural: false))
            utterance.voice = voice
            utterance.rate = rate
            let endsParagraph = paragraphEnds.indices.contains(nextToQueue) && paragraphEnds[nextToQueue]
            utterance.postUtteranceDelay = endsParagraph ? 0.45 : 0.08
            indexByUtterance[ObjectIdentifier(utterance)] = nextToQueue
            synthesizer.speak(utterance)
            nextToQueue += 1
        }
    }

    private func handleStart(_ id: ObjectIdentifier) {
        guard let index = indexByUtterance[id] else { return }
        currentIndex = index
        topUp()
        onSentenceStart?(index)
    }

    private func handleFinish(_ id: ObjectIdentifier) {
        guard let index = indexByUtterance.removeValue(forKey: id) else { return }
        if index == texts.count - 1 {
            onFinished?()
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor [weak self] in
            self?.handleStart(id)
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor [weak self] in
            self?.handleFinish(id)
        }
    }
}

// MARK: - The read-aloud controller

@MainActor
@Observable
final class ReadAloudController {
    enum Mode: Equatable {
        case stopped
        case preparing
        case speaking
        case paused
    }

    private(set) var mode: Mode = .stopped
    var isActive: Bool { mode != .stopped }
    private(set) var sleepTimer: SleepTimerOption = .off
    private(set) var naturalVoiceStatus = ""

    @ObservationIgnored weak var bridge: ReadAloudBridge?
    @ObservationIgnored private var speaker: (any SentenceSpeaking)?
    @ObservationIgnored private var speakerIsNatural = false
    @ObservationIgnored private var naturalFailedThisSession = false
    @ObservationIgnored private var paragraphEnds: [Bool] = [] {
        didSet { speaker?.paragraphEnds = paragraphEnds }
    }
    @ObservationIgnored private var pageTurnTask: Task<Void, Never>?
    @ObservationIgnored private var texts: [String] = []
    @ObservationIgnored private var currentIndex = 0
    @ObservationIgnored private var needsRestart = false
    @ObservationIgnored private var restartTask: Task<Void, Never>?
    @ObservationIgnored private var pauseWhenReady = false
    @ObservationIgnored private var sleepTask: Task<Void, Never>?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var remoteTokens: [(command: MPRemoteCommand, token: Any)] = []
    @ObservationIgnored private var nowPlayingTitle = ""
    @ObservationIgnored private var nowPlayingAuthor = ""
    @ObservationIgnored private var nowPlayingArtwork: MPMediaItemArtwork?

    // MARK: Controls

    func configureNowPlaying(title: String, author: String, coverURL: URL?) {
        nowPlayingTitle = title
        nowPlayingAuthor = author
        if let coverURL, let data = try? Data(contentsOf: coverURL), let image = UIImage(data: data) {
            nowPlayingArtwork = Self.makeArtwork(from: image)
        }
    }

    /// Built outside the main actor on purpose: iOS calls the image closure on a background queue,
    /// and a closure tied to the main actor would crash the app there.
    nonisolated private static func makeArtwork(from image: UIImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }

    func toggle() {
        switch mode {
        case .stopped: start()
        case .speaking: pause()
        case .paused: resume()
        case .preparing: pauseWhenReady.toggle()
        }
    }

    func start() {
        guard mode == .stopped, bridge != nil else { return }
        mode = .preparing
        ensureSpeaker()
        speaker?.apply(voice: configuredVoice(), rate: configuredRate())
        activateAudioSession()
        registerRemoteCommands()
        observeAudioSession()
        updateNowPlaying()
        prepareAndSpeak(fromCurrentPage: true)
    }

    func pause() {
        switch mode {
        case .speaking:
            pageTurnTask?.cancel()
            speaker?.pause()
            mode = .paused
            updateNowPlaying()
        case .preparing:
            // Between chapters: pause as soon as the next one is ready.
            pauseWhenReady = true
        default:
            break
        }
    }

    func resume() {
        switch mode {
        case .paused:
            if needsRestart {
                needsRestart = false
                prepareAndSpeak(fromCurrentPage: true)
            } else {
                speaker?.resume()
                mode = .speaking
                updateNowPlaying()
            }
        case .preparing:
            pauseWhenReady = false
        case .stopped:
            start()
        default:
            break
        }
    }

    func stop() {
        guard mode != .stopped else { return }
        restartTask?.cancel()
        sleepTask?.cancel()
        sleepTask = nil
        pageTurnTask?.cancel()
        sleepTimer = .off
        pauseWhenReady = false
        naturalVoiceStatus = ""
        speaker?.stop()
        bridge?.speechClear()
        mode = .stopped
        texts = []
        needsRestart = false
        removeAudioSessionObservers()
        unregisterRemoteCommands()
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        deactivateAudioSession()
    }

    func skipForward() {
        skip(by: 1)
    }

    func skipBackward() {
        skip(by: -1)
    }

    /// Called when you turn the page yourself: reading moves to where you are now.
    func userNavigated() {
        guard mode == .speaking || mode == .paused else { return }
        restartTask?.cancel()
        speaker?.stop()
        bridge?.speechClear()

        if mode == .paused {
            needsRestart = true
            return
        }
        restartTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 450_000_000)
            guard !Task.isCancelled, let self, self.mode == .speaking else { return }
            self.prepareAndSpeak(fromCurrentPage: true)
        }
    }

    /// The audio route changed (for example headphones): start again from the sentence being read.
    private func restartReadingFromCurrent() {
        guard mode == .speaking, !texts.isEmpty else { return }
        speaker?.start(texts: texts, from: currentIndex)
    }

    // MARK: Engine choice

    /// The natural voice is the default. Apple voices are only used if it isn't available or fails.
    private func wantsNaturalVoice() -> Bool {
        NaturalVoice.isAvailable && !naturalFailedThisSession
    }

    private func makeNaturalSpeaker() -> any SentenceSpeaking {
        #if canImport(MLXAudioTTS) && canImport(MLXAudioCore)
        let natural = NaturalSentenceSpeaker(synthesize: { text, url in
            try await NaturalVoiceSynthesizer.shared.synthesize(text, to: url)
        })
        natural.onStatus = { [weak self] message in
            self?.naturalVoiceStatus = message
        }
        natural.onFailure = { [weak self] reason in
            self?.naturalVoiceFailed(reason)
        }
        natural.onNeedsRestart = { [weak self] in
            self?.restartReadingFromCurrent()
        }
        return natural
        #else
        return SentenceSpeaker()
        #endif
    }

    /// The natural voice could not run: carry on with Apple voices so reading never stops.
    private func naturalVoiceFailed(_ reason: String) {
        naturalFailedThisSession = true
        naturalVoiceStatus = "The natural voice isn't available (\(reason)). Using Apple voices instead."
        guard isActive, !texts.isEmpty else { return }
        speaker?.stop()
        speaker = nil
        ensureSpeaker()
        speaker?.apply(voice: configuredVoice(), rate: configuredRate())
        if mode == .speaking {
            speaker?.start(texts: texts, from: currentIndex)
        }
    }

    // MARK: Sleep timer

    func setSleepTimer(_ option: SleepTimerOption) {
        sleepTask?.cancel()
        sleepTask = nil
        sleepTimer = option
        if case .minutes(let minutes) = option {
            sleepTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(minutes) * 60 * 1_000_000_000)
                guard !Task.isCancelled else { return }
                self?.sleepTimerFired()
            }
        }
    }

    private func sleepTimerFired() {
        guard sleepTimer != .off else { return }
        stop()
    }

    // MARK: Voice settings    // MARK: Voice settings

    /// Applies a new voice or speed. If it is reading, the current sentence restarts with the change.
    func settingsChanged() {
        // The voice type may have changed (natural or Apple).
        if speaker != nil, speakerIsNatural != wantsNaturalVoice() {
            speaker?.stop()
            speaker = nil
            ensureSpeaker()
        }
        speaker?.apply(voice: configuredVoice(), rate: configuredRate())
        if mode == .speaking, !texts.isEmpty {
            speaker?.start(texts: texts, from: currentIndex)
        }
    }

    private func configuredVoice() -> AVSpeechSynthesisVoice? {
        ReadAloudVoice.best()
    }

    private func configuredRate() -> Float {
        let stored = UserDefaults.standard.double(forKey: ReadAloudSettings.rateKey)
        return stored > 0 ? Float(stored) : AVSpeechUtteranceDefaultSpeechRate
    }

    // MARK: Reading flow

    private func ensureSpeaker() {
        let wantsNatural = wantsNaturalVoice()
        if speaker != nil, speakerIsNatural == wantsNatural { return }

        speaker?.stop()
        speakerIsNatural = wantsNatural
        let newSpeaker: any SentenceSpeaking = wantsNatural ? makeNaturalSpeaker() : SentenceSpeaker()
        newSpeaker.onSentenceStart = { [weak self] index in
            self?.sentenceStarted(index)
        }
        newSpeaker.onFinished = { [weak self] in
            self?.sectionFinished()
        }
        newSpeaker.paragraphEnds = paragraphEnds
        speaker = newSpeaker
    }

    private func prepareAndSpeak(fromCurrentPage: Bool) {
        guard let bridge else {
            stop()
            return
        }
        mode = .preparing
        bridge.speechPrepare(fromCurrentPage: fromCurrentPage) { [weak self] sentences, startIndex, ends in
            guard let self, self.mode != .stopped else { return }
            if sentences.isEmpty {
                // Nothing to read here (a cover or picture page): move on.
                self.advanceToNextSection()
                return
            }
            self.texts = sentences
            self.paragraphEnds = ends
            self.currentIndex = min(max(0, startIndex), sentences.count - 1)
            if self.pauseWhenReady {
                // You asked to pause while the next chapter was loading.
                self.pauseWhenReady = false
                self.needsRestart = true
                self.mode = .paused
                self.updateNowPlaying()
                return
            }
            self.mode = .speaking
            self.speaker?.start(texts: sentences, from: self.currentIndex)
            self.updateNowPlaying()
        }
    }

    private func advanceToNextSection() {
        guard let bridge, mode != .stopped else { return }
        bridge.speechAdvanceToNextSection { [weak self] advanced in
            guard let self, self.mode != .stopped else { return }
            if advanced {
                self.prepareAndSpeak(fromCurrentPage: false)
            } else {
                self.stop()   // end of the book
            }
        }
    }

    private func sentenceStarted(_ index: Int) {
        // A sentence slipped through just as you paused: hold it.
        if mode == .paused {
            speaker?.pause()
            return
        }
        currentIndex = index
        if speakerIsNatural {
            naturalVoiceStatus = ""
        }
        pageTurnTask?.cancel()
        bridge?.speechHighlight(index) { [weak self] laterPage, fraction in
            guard let self, let laterPage, self.currentIndex == index, self.mode == .speaking else { return }
            // The sentence runs onto the next page: turn to it when the voice gets there.
            guard let natural = self.speaker as? NaturalSentenceSpeaker,
                  let duration = natural.duration(of: index)
            else { return }
            let delay = max(0.25, duration * fraction)
            self.pageTurnTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                guard !Task.isCancelled, let self, self.currentIndex == index, self.mode == .speaking else { return }
                self.bridge?.speechShowPage(laterPage)
            }
        }
    }

    private func sectionFinished() {
        bridge?.speechClear()
        if sleepTimer == .endOfChapter {
            stop()
            return
        }
        advanceToNextSection()
    }

    private func skip(by delta: Int) {
        guard isActive, !texts.isEmpty, !needsRestart else { return }
        let target = currentIndex + delta
        if target >= texts.count {
            speaker?.stop()
            sectionFinished()
            return
        }
        currentIndex = max(0, target)
        mode = .speaking
        speaker?.start(texts: texts, from: currentIndex)
        updateNowPlaying()
    }

    // MARK: Audio session

    private func activateAudioSession() {
        AudioSessionControl.activate()
    }

    private func deactivateAudioSession() {
        AudioSessionControl.deactivate()
    }

    private func observeAudioSession() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default

        observers.append(
            center.addObserver(
                forName: AVAudioSession.interruptionNotification,
                object: nil,
                queue: .main
            ) { [weak self] note in
                let type = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? NSNumber)?.uintValue
                let options = (note.userInfo?[AVAudioSessionInterruptionOptionKey] as? NSNumber)?.uintValue
                Task { @MainActor in
                    self?.handleInterruption(type: type, options: options)
                }
            }
        )

        observers.append(
            center.addObserver(
                forName: AVAudioSession.routeChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] note in
                let reason = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? NSNumber)?.uintValue
                Task { @MainActor in
                    self?.handleRouteChange(reason: reason)
                }
            }
        )
    }

    private func removeAudioSessionObservers() {
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
        observers.removeAll()
    }

    private func handleInterruption(type: UInt?, options: UInt?) {
        guard let type, let interruption = AVAudioSession.InterruptionType(rawValue: type) else { return }
        switch interruption {
        case .began:
            pause()
        case .ended:
            let resumeOptions = AVAudioSession.InterruptionOptions(rawValue: options ?? 0)
            if resumeOptions.contains(.shouldResume), mode == .paused {
                activateAudioSession()
                resume()
            }
        @unknown default:
            break
        }
    }

    private func handleRouteChange(reason: UInt?) {
        // Headphones unplugged: stop talking out loud.
        if reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue {
            pause()
        }
    }

    // MARK: Lock screen

    private func registerRemoteCommands() {
        guard remoteTokens.isEmpty else { return }
        let center = MPRemoteCommandCenter.shared()
        addRemote(center.playCommand) { $0.resume() }
        addRemote(center.pauseCommand) { $0.pause() }
        addRemote(center.togglePlayPauseCommand) { $0.toggle() }
        addRemote(center.nextTrackCommand) { $0.skipForward() }
        addRemote(center.previousTrackCommand) { $0.skipBackward() }
    }

    private func addRemote(
        _ command: MPRemoteCommand,
        action: @escaping @MainActor (ReadAloudController) -> Void
    ) {
        command.isEnabled = true
        let trigger: @Sendable () -> Void = { [weak self] in
            Task { @MainActor in
                if let controller = self {
                    action(controller)
                }
            }
        }
        let token = command.addTarget(handler: Self.remoteHandler(trigger))
        remoteTokens.append((command: command, token: token))
    }

    /// Built outside the main actor on purpose: iOS calls lock screen commands on a background queue.
    nonisolated private static func remoteHandler(
        _ trigger: @escaping @Sendable () -> Void
    ) -> @Sendable (MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus {
        return { _ in
            trigger()
            return .success
        }
    }

    private func unregisterRemoteCommands() {
        for item in remoteTokens {
            item.command.removeTarget(item.token)
        }
        remoteTokens.removeAll()
    }

    private func updateNowPlaying() {
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: nowPlayingTitle,
            MPMediaItemPropertyArtist: nowPlayingAuthor,
            MPNowPlayingInfoPropertyPlaybackRate: mode == .speaking ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue
        ]
        if let nowPlayingArtwork {
            info[MPMediaItemPropertyArtwork] = nowPlayingArtwork
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = mode == .speaking ? .playing : .paused
    }
}


/// Reads sentences with a neural voice. It makes the audio a few sentences ahead, trims the silence the
/// voice adds at the start and end, adds its own pauses so the pacing is the same every time, and plays
/// everything through one audio engine with no gaps between sentences.
@MainActor
final class NaturalSentenceSpeaker: NSObject, SentenceSpeaking {
    var onSentenceStart: ((Int) -> Void)?
    var onFinished: (() -> Void)?
    var onStatus: ((String) -> Void)?
    var onFailure: ((String) -> Void)?
    var onNeedsRestart: (() -> Void)?
    var paragraphEnds: [Bool] = []

    private let synthesize: @Sendable (String, URL) async throws -> Void
    private let engine = AVAudioEngine()
    private let playerNode = AVAudioPlayerNode()
    private let timePitch = AVAudioUnitTimePitch()
    private var graphFormat: AVAudioFormat?
    private var configObserver: NSObjectProtocol?

    private var texts: [String] = []
    private var generation = 0
    private var nextToSynthesize = 0
    private var nextToSchedule = 0
    private var playingIndex = 0
    private var readyBuffers: [Int: (speech: AVAudioPCMBuffer, pause: AVAudioPCMBuffer)] = [:]
    private var scheduled: Set<Int> = []
    private var awaitingStart: Int?
    private var isSynthesizing = false
    private var isPaused = false
    private var hasStartedPlayback = false
    private var consecutiveFailures = 0
    private var durations: [Int: Double] = [:]
    private var speed = 1.0
    private let lookahead = 4

    init(synthesize: @escaping @Sendable (String, URL) async throws -> Void) {
        self.synthesize = synthesize
        super.init()
        engine.attach(playerNode)
        engine.attach(timePitch)
        timePitch.pitch = 0
    }

    func apply(voice: AVSpeechSynthesisVoice?, rate: Float) {
        // The speed slider uses Apple's scale (0.5 is normal). Turn it into a multiplier.
        speed = min(max(1 + Double(rate - 0.5) * 2, 0.5), 2.0)
        timePitch.rate = Float(speed)
    }

    func start(texts: [String], from index: Int) {
        stop()
        guard !texts.isEmpty else { return }
        self.texts = texts
        nextToSynthesize = index
        nextToSchedule = index
        playingIndex = index
        isPaused = false
        onStatus?("Preparing the natural voice. The first time, this downloads the voice and can take a few minutes.")
        pump()
    }

    func stop() {
        generation += 1
        playerNode.stop()
        if engine.isRunning {
            engine.stop()
        }
        readyBuffers.removeAll()
        scheduled.removeAll()
        durations.removeAll()
        awaitingStart = nil
        isSynthesizing = false
        hasStartedPlayback = false
        consecutiveFailures = 0
        texts = []
    }

    func pause() {
        isPaused = true
        playerNode.pause()
    }

    func resume() {
        isPaused = false
        guard hasStartedPlayback else {
            pump()
            return
        }
        if startEngine() {
            playerNode.play()
        }
    }

    /// How many seconds the speech for a sentence lasts at the current speed.
    func duration(of index: Int) -> Double? {
        durations[index]
    }

    // MARK: Flow

    private func pump() {
        scheduleReadyBuffers()
        synthesizeNextIfNeeded()
    }

    private func scheduleReadyBuffers() {
        while let item = readyBuffers.removeValue(forKey: nextToSchedule) {
            let index = nextToSchedule
            ensureGraph(format: item.speech.format)
            guard startEngine() else { return }
            let token = generation

            playerNode.scheduleBuffer(item.speech, completionHandler: nil)
            let finished: @Sendable () -> Void = { [weak self] in
                Task { @MainActor in
                    self?.sentenceFinishedPlaying(index, token: token)
                }
            }
            playerNode.scheduleBuffer(
                item.pause,
                completionCallbackType: .dataPlayedBack,
                completionHandler: Self.completionHandler(finished)
            )
            scheduled.insert(index)
            durations[index] = Double(item.speech.frameLength) / item.speech.format.sampleRate / speed
            nextToSchedule += 1

            if !hasStartedPlayback {
                hasStartedPlayback = true
                if !isPaused {
                    playerNode.play()
                }
                notifyStart(index)
            } else if awaitingStart == index {
                awaitingStart = nil
                notifyStart(index)
            }
        }
    }

    private func notifyStart(_ index: Int) {
        playingIndex = index
        onSentenceStart?(index)
    }

    private func sentenceFinishedPlaying(_ index: Int, token: Int) {
        guard token == generation else { return }
        scheduled.remove(index)
        if index >= texts.count - 1 {
            onFinished?()
            return
        }
        let next = index + 1
        if scheduled.contains(next) {
            notifyStart(next)
        } else {
            // The next sentence isn't ready yet. Its highlight starts when its audio does.
            awaitingStart = next
        }
        pump()
    }

    /// Built outside the main actor on purpose: audio calls this on its own queue.
    nonisolated private static func completionHandler(
        _ action: @escaping @Sendable () -> Void
    ) -> @Sendable (AVAudioPlayerNodeCompletionCallbackType) -> Void {
        return { _ in action() }
    }

    private func synthesizeNextIfNeeded() {
        guard !isSynthesizing,
              nextToSynthesize < texts.count,
              nextToSynthesize - playingIndex < lookahead
        else { return }

        isSynthesizing = true
        let index = nextToSynthesize
        let raw = texts[index]
        let paragraphEnd = paragraphEnds.indices.contains(index) && paragraphEnds[index]
        let token = generation
        let work = synthesize

        Task { [weak self] in
            var buffers: [AVAudioPCMBuffer] = []
            var failure: String?
            for (number, piece) in SpeechTextCleaner.pieces(from: raw).enumerated() {
                let url = FileManager.default.temporaryDirectory
                    .appendingPathComponent("natural-\(token)-\(index)-\(number).wav")
                do {
                    try await work(piece, url)
                    if let buffer = Self.loadTrimmedBuffer(at: url) {
                        buffers.append(buffer)
                    }
                } catch {
                    failure = error.localizedDescription
                }
                try? FileManager.default.removeItem(at: url)
                if failure != nil { break }
            }
            self?.synthesisFinished(
                index: index,
                raw: raw,
                paragraphEnd: paragraphEnd,
                buffers: buffers,
                failure: failure,
                token: token
            )
        }
    }

    private func synthesisFinished(
        index: Int,
        raw: String,
        paragraphEnd: Bool,
        buffers: [AVAudioPCMBuffer],
        failure: String?,
        token: Int
    ) {
        guard token == generation else { return }
        isSynthesizing = false

        if let failure {
            consecutiveFailures += 1
            if consecutiveFailures >= 3 {
                onFailure?(failure)
                return
            }
        } else {
            consecutiveFailures = 0
        }

        let format = buffers.first?.format
            ?? graphFormat
            ?? AVAudioFormat(standardFormatWithSampleRate: 32_000, channels: 1)
        guard let format,
              let speech = Self.joined(buffers, gap: 0.12) ?? Self.silence(seconds: 0.05, format: format),
              let pause = Self.silence(seconds: pauseDuration(for: raw, paragraphEnd: paragraphEnd), format: format)
        else {
            onFailure?("the audio could not be prepared")
            return
        }

        readyBuffers[index] = (speech, pause)
        nextToSynthesize = index + 1
        pump()
    }

    // MARK: Audio engine

    private func ensureGraph(format: AVAudioFormat) {
        if let graphFormat,
           graphFormat.sampleRate == format.sampleRate,
           graphFormat.channelCount == format.channelCount {
            return
        }
        if engine.isRunning {
            engine.stop()
        }
        engine.disconnectNodeOutput(playerNode)
        engine.disconnectNodeOutput(timePitch)
        engine.connect(playerNode, to: timePitch, format: format)
        engine.connect(timePitch, to: engine.mainMixerNode, format: format)
        graphFormat = format
        observeConfigurationChanges()
    }

    private func startEngine() -> Bool {
        if engine.isRunning { return true }
        do {
            engine.prepare()
            try engine.start()
            return true
        } catch {
            onFailure?("the audio engine couldn't start: \(error.localizedDescription)")
            return false
        }
    }

    private func observeConfigurationChanges() {
        guard configObserver == nil else { return }
        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.onNeedsRestart?()
            }
        }
    }

    // MARK: Pacing and audio helpers

    /// The same pause every time for the same kind of ending, instead of whatever the voice happens to add.
    private func pauseDuration(for text: String, paragraphEnd: Bool) -> Double {
        let closers = CharacterSet(charactersIn: "\"'\u{201D}\u{2019})]}")
        var trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while let lastScalar = trimmed.unicodeScalars.last, closers.contains(lastScalar) {
            trimmed.unicodeScalars.removeLast()
        }
        let last = trimmed.last ?? " "
        var seconds: Double
        switch last {
        case ".", "!", "?", "\u{2026}": seconds = 0.32
        case ":", ";": seconds = 0.26
        case ",", "\u{2014}", "\u{2013}": seconds = 0.2
        default: seconds = 0.5
        }
        if paragraphEnd {
            seconds = max(seconds, 0.65)
        }
        return seconds
    }

    /// Reads a voice file, cuts the silence off both ends and softens the edges so there are no clicks.
    private static func loadTrimmedBuffer(at url: URL) -> AVAudioPCMBuffer? {
        guard let file = try? AVAudioFile(forReading: url) else { return nil }
        let format = file.processingFormat
        let frameCount = AVAudioFrameCount(file.length)
        guard frameCount > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount),
              (try? file.read(into: buffer)) != nil,
              let channels = buffer.floatChannelData
        else { return nil }

        let count = Int(buffer.frameLength)
        let threshold: Float = 0.006
        var first = 0
        while first < count, abs(channels[0][first]) < threshold { first += 1 }
        var last = count - 1
        while last > first, abs(channels[0][last]) < threshold { last -= 1 }
        guard first < last else { return nil }

        let padding = Int(format.sampleRate * 0.02)
        let start = max(0, first - padding)
        let end = min(count - 1, last + padding)
        let length = end - start + 1
        guard let trimmed = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(length)),
              let trimmedChannels = trimmed.floatChannelData
        else { return buffer }

        let fade = max(1, min(Int(format.sampleRate * 0.008), length / 2))
        for channel in 0..<Int(format.channelCount) {
            let source = channels[channel] + start
            let target = trimmedChannels[channel]
            target.update(from: source, count: length)
            for i in 0..<fade {
                let gain = Float(i) / Float(fade)
                target[i] *= gain
                target[length - 1 - i] *= gain
            }
        }
        trimmed.frameLength = AVAudioFrameCount(length)
        return trimmed
    }

    private static func silence(seconds: Double, format: AVAudioFormat) -> AVAudioPCMBuffer? {
        let frames = AVAudioFrameCount(max(1, seconds * format.sampleRate))
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames),
              let channels = buffer.floatChannelData
        else { return nil }
        for channel in 0..<Int(format.channelCount) {
            channels[channel].update(repeating: 0, count: Int(frames))
        }
        buffer.frameLength = frames
        return buffer
    }

    /// Joins the parts of a long sentence with a short gap.
    private static func joined(_ buffers: [AVAudioPCMBuffer], gap: Double) -> AVAudioPCMBuffer? {
        guard let first = buffers.first else { return nil }
        if buffers.count == 1 { return first }
        let format = first.format
        let gapFrames = Int(gap * format.sampleRate)
        let total = buffers.reduce(0) { $0 + Int($1.frameLength) } + gapFrames * (buffers.count - 1)
        guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(total)),
              let outputChannels = output.floatChannelData
        else { return first }

        var cursor = 0
        for (number, buffer) in buffers.enumerated() {
            let length = Int(buffer.frameLength)
            for channel in 0..<Int(format.channelCount) {
                guard let source = buffer.floatChannelData?[channel] else { continue }
                (outputChannels[channel] + cursor).update(from: source, count: length)
                if number < buffers.count - 1 {
                    (outputChannels[channel] + cursor + length).update(repeating: 0, count: gapFrames)
                }
            }
            cursor += length + (number < buffers.count - 1 ? gapFrames : 0)
        }
        output.frameLength = AVAudioFrameCount(total)
        return output
    }
}

#if canImport(MLXAudioTTS) && canImport(MLXAudioCore)
/// Makes speech with an on-device neural model (downloaded from Hugging Face the first time).
actor NaturalVoiceSynthesizer {
    static let shared = NaturalVoiceSynthesizer()

    private var model: SopranoModel?

    func synthesize(_ text: String, to url: URL) async throws {
        if model == nil {
            model = try await SopranoModel.fromPretrained("mlx-community/Soprano-80M-bf16")
        }
        guard let model else { return }
        let audio = try await model.generate(
            text: text,
            parameters: GenerateParameters(maxTokens: 1200, temperature: 0.5, topP: 0.9)
        )
        try saveAudioArray(audio, sampleRate: Double(model.sampleRate), to: url)
    }
}
#endif


// MARK: - Getting text ready to be spoken

private extension String {
    func replacing(_ pattern: String, with template: String, options: NSRegularExpression.Options = []) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else { return self }
        return regex.stringByReplacingMatches(
            in: self,
            options: [],
            range: NSRange(location: 0, length: (self as NSString).length),
            withTemplate: template
        )
    }
}

/// Cleans book text before it is spoken: curly quotes, dashes, superscripts and similar things
/// make voices stumble or skip words.
@MainActor
enum SpeechTextCleaner {
    private static let prefixes = ["un", "non", "anti", "pseudo", "semi", "over", "under", "counter", "inter", "multi", "mis", "dis"]

    static func clean(_ input: String, neural: Bool) -> String {
        var text = input

        // 2. Superscripts such as 23ʳᵈ: keep them apart from the number, then turn them into normal letters.
        text = text.replacing(
            "([0-9A-Za-z])([\\u00B2\\u00B3\\u00B9\\u02B0-\\u02B8\\u1D2C-\\u1D6A\\u2070-\\u209F]+)",
            with: "$1 $2"
        )
        text = text.precomposedStringWithCompatibilityMapping

        guard neural else {
            return text.replacing("\\s+", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        }

        // 3. Punctuation the voice stumbles over.
        text = text.replacing("[\\u201C\\u201D\\u201E\\u201F\\u00AB\\u00BB\"]", with: "")
        text = text.replacing("[\\u2018\\u2019\\u02BC`]", with: "'")
        text = text.replacing("(?<![A-Za-z])'|'(?![A-Za-z])", with: "")
        text = text.replacing("\\s*[\\u2014\\u2015\\u2013]\\s*", with: ", ")
        text = text.replacing("\\s+-\\s+", with: ", ")
        text = text.replacing("\\.{3,}\\s*$", with: ".")
        text = text.replacing("\\.{3,}", with: ", ")
        text = text.replacing("[\\(\\)\\[\\]\\{\\}]", with: ", ")
        text = text.replacing("[*_#~\\\\|^<>]", with: " ")

        // 4. Sounds like "hmmmm" and "uhhh".
        text = text.replacing("\\b([Hh])m{2,}\\b", with: "$1mm")
        text = text.replacing("\\b([Uu])h{2,}\\b", with: "$1h")
        text = text.replacing("\\b([Mm])m{3,}\\b", with: "$1mm")

        // 5. Unusual words built from a prefix and a real word, for example unreflexive.
        text = splitUnknownPrefixedWords(text)

        // 6. Tidy up.
        text = text.replacing("\\s+", with: " ")
        text = text.replacing(",\\s*,", with: ",")
        text = text.replacing("\\s+([,.!?;:])", with: "$1")
        text = text.replacing("^[,\\s]+", with: "")
        text = text.replacing("[,;:]+\\s*$", with: ".")
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let last = text.last, last.isLetter || last.isNumber {
            text += "."
        }
        return text
    }

    /// The text to speak, as one piece or several if the sentence is very long.
    static func pieces(from input: String, limit: Int = 260) -> [String] {
        let cleaned = clean(input, neural: true)
        guard cleaned.contains(where: { $0.isLetter || $0.isNumber }) else { return [] }
        guard cleaned.count > limit else { return [cleaned] }

        var result: [String] = []
        var remaining = Substring(cleaned)
        while remaining.count > limit {
            let window = remaining.prefix(limit)
            var cut = window.lastIndex(where: { $0 == "," || $0 == ";" || $0 == ":" })
            if let candidate = cut, window.distance(from: window.startIndex, to: candidate) < 60 {
                cut = nil
            }
            if cut == nil {
                cut = window.lastIndex(of: " ")
            }
            guard let cutIndex = cut else { break }
            let end = remaining.index(after: cutIndex)
            result.append(String(remaining[..<end]).trimmingCharacters(in: .whitespaces))
            remaining = remaining[end...]
        }
        let rest = String(remaining).trimmingCharacters(in: .whitespaces)
        if !rest.isEmpty {
            result.append(rest)
        }
        return result
    }

    private static func splitUnknownPrefixedWords(_ text: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: "\\b[a-z]{7,}\\b") else { return text }
        let checker = UITextChecker()
        let language = UITextChecker.availableLanguages.first { $0.hasPrefix("en") } ?? "en_US"

        func isKnown(_ word: String) -> Bool {
            let range = NSRange(location: 0, length: (word as NSString).length)
            return checker.rangeOfMisspelledWord(
                in: word,
                range: range,
                startingAt: 0,
                wrap: false,
                language: language
            ).location == NSNotFound
        }

        let nsText = text as NSString
        var result = ""
        var cursor = 0
        for match in regex.matches(in: text, range: NSRange(location: 0, length: nsText.length)) {
            result += nsText.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            let word = nsText.substring(with: match.range)
            var replacement = word
            if !isKnown(word) {
                for prefix in prefixes where word.hasPrefix(prefix) {
                    let rest = String(word.dropFirst(prefix.count))
                    if rest.count >= 4, isKnown(rest) {
                        replacement = prefix + "-" + rest
                        break
                    }
                }
            }
            result += replacement
            cursor = match.range.location + match.range.length
        }
        result += nsText.substring(from: cursor)
        return result
    }
}


// MARK: - Audio session (kept off the main thread)

/// Turning the audio session on or off can take a moment, so it is done on its own queue
/// instead of freezing the screen. Everything goes through one queue, so the order is kept.
enum AudioSessionControl {
    private static let queue = DispatchQueue(label: "folio.audio-session", qos: .userInitiated)

    static func activate() {
        queue.async {
            let session = AVAudioSession.sharedInstance()
            try? session.setCategory(.playback, mode: .spokenAudio, options: [])
            try? session.setActive(true)
        }
    }

    static func deactivate() {
        queue.async {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }
}

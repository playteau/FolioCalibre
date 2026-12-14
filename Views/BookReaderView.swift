import SwiftUI
import SwiftData

struct BookReaderView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var systemColorScheme
    @Environment(\.modelContext) private var modelContext
    @Environment(ReaderPreferences.self) private var preferences

    @Bindable var book: LocalBook

    @State private var epub: EPUBBook?
    @State private var loadFailed = false
    @State private var target = ReaderLocation(section: 0, progression: 0, token: 0)
    @State private var position = ReaderPosition(section: 0, page: 0, pageCount: 1, excerpt: "")
    @State private var scrubValue: Double?
    @State private var charsPerPage: Double = 700
    @State private var isChromeVisible: Bool = false
    @State private var isShowingTypographySheet: Bool = false
    @State private var isShowingChaptersSheet: Bool = false
    @State private var saveTask: Task<Void, Never>?
    @State private var measuredPagesBySection: [Int: Int] = [:]
    @State private var measuredStyleKey = ""
    @State private var readAloud = ReadAloudController()
    @State private var showCustomTimer = false
    @State private var customTimerText = ""

    private var colors: ReaderColors {
        preferences.resolvedColors(for: systemColorScheme)
    }

    private var headerTitle: String {
        guard let epub, epub.sections.indices.contains(position.section) else { return book.title }
        return epub.sections[position.section].title
    }

    var body: some View {
        ZStack {
            colors.background.ignoresSafeArea()

            if let epub {
                VStack(spacing: 0) {
                    Text(headerTitle)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(colors.text.opacity(0.48))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity)
                        .padding(.horizontal, 24)
                        .padding(.top, 12)
                        .padding(.bottom, 16)

                    ReaderWebView(
                        rootURL: epub.rootURL,
                        sections: epub.sections,
                        target: target,
                        style: preferences.webStyle(colors: colors),
                        readAloud: readAloud,
                        onLocationChange: { handlePositionChange($0) },
                        onToggleChrome: {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                isChromeVisible.toggle()
                            }
                        }
                    )

                    Text("\(book.currentPageNumber) of \(max(1, book.totalEstimatedPages))")
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(colors.text.opacity(0.48))
                        .frame(maxWidth: .infinity)
                        .padding(.horizontal, 24)
                        .padding(.top, 16)
                        .padding(.bottom, 10)
                }
            } else if loadFailed {
                ContentUnavailableView(
                    "Can't Open This Book",
                    systemImage: "exclamationmark.triangle",
                    description: Text("The EPUB file could not be read. Try downloading it again.")
                )
                .foregroundStyle(colors.text)
            } else {
                ProgressView()
                    .tint(colors.text)
            }

            if isChromeVisible || loadFailed {
                readerOverlayChrome
                    .transition(.opacity)
            }
        }
        .statusBarHidden(!isChromeVisible)
        .alert("Custom sleep timer", isPresented: $showCustomTimer) {
            TextField("Minutes", text: $customTimerText)
                .keyboardType(.numberPad)
            Button("Set") {
                if let minutes = Int(customTimerText), minutes > 0 {
                    readAloud.setSleepTimer(.minutes(min(minutes, 720)))
                }
                customTimerText = ""
            }
            Button("Cancel", role: .cancel) {
                customTimerText = ""
            }
        } message: {
            Text("Stop reading after this many minutes.")
        }
        .task {
            await loadBook()
        }
        .onDisappear {
            readAloud.stop()
            saveTask?.cancel()
            try? modelContext.save()
        }
        .sheet(isPresented: $isShowingTypographySheet) {
            ReaderTypographySheet(readAloud: readAloud)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
                // Keeps the page visible and un-dimmed while the sheet is half open.
                .presentationBackgroundInteraction(.enabled(upThrough: .medium))
        }
        .sheet(isPresented: $isShowingChaptersSheet) {
            ChapterListSheet(
                chapters: epub?.chapters ?? [],
                bookmarks: book.bookmarks,
                onSelectChapter: { sectionIndex in
                    navigate(toSection: sectionIndex, progression: 0)
                    isShowingChaptersSheet = false
                },
                onSelectBookmark: { mark in
                    // Bookmarks from the old text reader stored a character count, not a position.
                    let progression = mark.characterOffset <= 10_000 ? Double(mark.characterOffset) / 10_000 : 0
                    navigate(toSection: mark.chapterIndex, progression: min(progression, 0.9999))
                    isShowingChaptersSheet = false
                }
            )
            .presentationDetents([.medium, .large])
        }
    }

    private var readerOverlayChrome: some View {
        VStack {
            HStack(spacing: 16) {
                Button {
                    dismiss()
                } label: {
                    Label("Library", systemImage: "chevron.left")
                        .font(.body.weight(.medium))
                }

                Spacer()

                if epub != nil {
                    Button {
                        if readAloud.isActive {
                            readAloud.stop()
                        } else {
                            readAloud.start()
                        }
                    } label: {
                        Image(systemName: readAloud.isActive ? "speaker.wave.2.fill" : "speaker.wave.2")
                    }
                    .accessibilityLabel(readAloud.isActive ? "Stop reading aloud" : "Read aloud")

                    Button {
                        isShowingChaptersSheet = true
                    } label: {
                        Image(systemName: "list.bullet")
                    }

                    Button {
                        toggleBookmarkOnCurrentPage()
                    } label: {
                        Image(systemName: isCurrentPageBookmarked ? "bookmark.fill" : "bookmark")
                            .foregroundStyle(isCurrentPageBookmarked ? .red : .primary)
                    }

                    Button {
                        isShowingTypographySheet = true
                    } label: {
                        Image(systemName: "textformat.size")
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .background(.ultraThinMaterial)

            Spacer()

            if epub != nil {
                let total = max(1, book.totalEstimatedPages)
                let shownPage = scrubValue.map { min(total, Int($0 * Double(total)) + 1) } ?? book.currentPageNumber

                VStack(spacing: 8) {
                    if readAloud.isActive, !readAloud.naturalVoiceStatus.isEmpty {
                        Text(readAloud.naturalVoiceStatus)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    if readAloud.isActive {
                        HStack(spacing: 32) {
                            Button {
                                readAloud.skipBackward()
                            } label: {
                                Image(systemName: "backward.fill")
                            }
                            .accessibilityLabel("Previous sentence")

                            Button {
                                readAloud.toggle()
                            } label: {
                                Image(systemName: readAloud.mode == .speaking ? "pause.fill" : "play.fill")
                                    .font(.title2)
                            }
                            .accessibilityLabel(readAloud.mode == .speaking ? "Pause" : "Play")

                            Button {
                                readAloud.skipForward()
                            } label: {
                                Image(systemName: "forward.fill")
                            }
                            .accessibilityLabel("Next sentence")

                            Menu {
                                Button("Off") { readAloud.setSleepTimer(.off) }
                                Button("15 minutes") { readAloud.setSleepTimer(.minutes(15)) }
                                Button("30 minutes") { readAloud.setSleepTimer(.minutes(30)) }
                                Button("60 minutes") { readAloud.setSleepTimer(.minutes(60)) }
                                Button("Custom…") { showCustomTimer = true }
                                Button("End of chapter") { readAloud.setSleepTimer(.endOfChapter) }
                            } label: {
                                Image(systemName: readAloud.sleepTimer == .off ? "moon.zzz" : "moon.zzz.fill")
                            }
                            .accessibilityLabel("Sleep timer")

                            Button {
                                readAloud.stop()
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                            }
                            .accessibilityLabel("Stop reading")
                        }
                        .padding(.bottom, 4)
                    }
                    Slider(
                        value: Binding(
                            get: { scrubValue ?? book.readingProgress },
                            set: { scrubValue = $0 }
                        ),
                        in: 0...1
                    ) { editing in
                        if !editing, let value = scrubValue {
                            jumpToFraction(value)
                            scrubValue = nil
                        }
                    }
                    ProgressView(value: book.readingProgress)
                        .tint(.blue)
                    Text("Page \(shownPage) of \(total)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 14)
                .background(.ultraThinMaterial)
            }
        }
    }

    // MARK: Loading

    private func loadBook() async {
        guard epub == nil else { return }
        let fileURL = book.localEPUBFileURL
        let cacheKey = "\(book.libraryID)-\(book.calibreID)"

        let clock = ContinuousClock()
        let openStarted = clock.now
        let loaded = await Task.detached(priority: .userInitiated) {
            EPUBArchiveReader.openBook(from: fileURL, cacheKey: cacheKey)
        }.value
        let openTime = openStarted.duration(to: clock.now)
        let openMilliseconds = Int(openTime.components.seconds) * 1000 + Int(openTime.components.attoseconds / 1_000_000_000_000_000)
        print("FOLIO PERF openBook took \(openMilliseconds) ms")

        guard let loaded else {
            loadFailed = true
            return
        }
        epub = loaded
        readAloud.configureNowPlaying(
            title: book.title,
            author: book.formattedAuthors,
            coverURL: book.localCoverFileURL
        )
        if book.totalEstimatedPages > 1 {
            let seeded = Double(loaded.totalCharacters) / Double(book.totalEstimatedPages)
            if seeded >= 150, seeded <= 5_000 {
                charsPerPage = seeded
            }
        }
        target = startLocation(in: loaded)
    }

    private func startLocation(in epub: EPUBBook) -> ReaderLocation {
        if book.readingProgress > 0, epub.sections.indices.contains(book.currentChapterIndex) {
            // Older saves stored a character count here; anything above 10000 is treated as "start of section".
            let raw = book.currentCharacterOffset
            let progression = (raw >= 0 && raw <= 10_000) ? Double(raw) / 10_000 : 0
            return ReaderLocation(
                section: book.currentChapterIndex,
                progression: min(progression, 0.9999),
                token: 1
            )
        }
        return ReaderLocation(section: epub.firstBodySection, progression: 0, token: 1)
    }

    // MARK: Moving

    private func navigate(toSection section: Int, progression: Double) {
        guard let epub, epub.sections.indices.contains(section) else { return }
        var next = target
        next.section = section
        next.progression = progression
        next.token += 1
        target = next
    }

    private func jumpToFraction(_ fraction: Double) {
        guard let epub else { return }
        let location = epub.location(forFraction: fraction)
        navigate(toSection: location.section, progression: location.progression)
    }

    // MARK: Saving progress

    private func handlePositionChange(_ new: ReaderPosition) {
        guard let epub, epub.sections.indices.contains(new.section) else { return }
        position = new

        let sectionChars = epub.sections[new.section].characterCount

        // The estimate only changes when the page layout changes (font, spacing, margins).
        let styleKey = "\(preferences.fontSize)-\(preferences.lineSpacingMultiplier)-\(preferences.horizontalMargin)-\(preferences.typeface.rawValue)"
        if styleKey != measuredStyleKey {
            measuredStyleKey = styleKey
            measuredPagesBySection = [:]
        }

        // Average over every long prose section seen so far, so short or image pages can't skew it.
        if sectionChars >= 1_500, new.pageCount >= 2 {
            measuredPagesBySection[new.section] = new.pageCount
            let measuredChars = measuredPagesBySection.keys.reduce(0) { $0 + epub.sections[$1].characterCount }
            let measuredPages = measuredPagesBySection.values.reduce(0, +)
            if measuredPages > 0 {
                charsPerPage = Double(measuredChars) / Double(measuredPages)
                UserDefaults.standard.set(charsPerPage, forKey: ReaderStats.charsPerPageKey)
            }
        }

        let progression = Double(new.page) / Double(max(1, new.pageCount))
        let charsRead = Double(epub.charactersBefore(section: new.section)) + progression * Double(sectionChars)
        let total = max(1, epub.totalCharacters)
        let estimatedPages = max(1, Int((Double(total) / charsPerPage).rounded(.up)))

        book.currentChapterIndex = new.section
        book.currentCharacterOffset = Int((progression * 10_000).rounded())
        book.readingProgress = min(1, charsRead / Double(total))
        book.totalEstimatedPages = estimatedPages
        book.currentPageNumber = min(estimatedPages, Int(charsRead / charsPerPage) + 1)
        book.lastReadAt = .now

        // Save once you pause, so fast page turning stays smooth.
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(nanoseconds: 800_000_000)
            guard !Task.isCancelled else { return }
            try? modelContext.save()
        }
    }

    // MARK: Bookmarks

    private var currentPageRangeInBasisPoints: Range<Int> {
        let count = Double(max(1, position.pageCount))
        let start = Int((Double(position.page) / count * 10_000).rounded())
        let end = Int((Double(position.page + 1) / count * 10_000).rounded())
        return start..<max(end, start + 1)
    }

    private var isCurrentPageBookmarked: Bool {
        let range = currentPageRangeInBasisPoints
        return book.bookmarks.contains {
            $0.chapterIndex == position.section && range.contains($0.characterOffset)
        }
    }

    private func toggleBookmarkOnCurrentPage() {
        guard epub != nil else { return }
        let range = currentPageRangeInBasisPoints
        var updated = book.bookmarks
        if let index = updated.firstIndex(where: {
            $0.chapterIndex == position.section && range.contains($0.characterOffset)
        }) {
            updated.remove(at: index)
        } else {
            updated.append(
                ReaderBookmark(
                    chapterIndex: position.section,
                    characterOffset: range.lowerBound,
                    chapterTitle: headerTitle,
                    excerpt: position.excerpt.isEmpty ? headerTitle : position.excerpt,
                    progress: book.readingProgress
                )
            )
        }
        book.bookmarks = updated
        try? modelContext.save()
    }
}

struct ReaderTypographySheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var systemColorScheme
    @Environment(ReaderPreferences.self) private var preferences

    let readAloud: ReadAloudController
    @AppStorage(ReadAloudSettings.rateKey) private var speechRate = 0.5
    @AppStorage(ReadAloudSettings.highlightKey) private var highlightMode = "sentence"

    var body: some View {
        @Bindable var prefs = preferences
        NavigationStack {
            Form {
                Section("Theme") {
                    HStack(spacing: 8) {
                        ForEach(ReaderThemePalette.allCases) { palette in
                            presetButton(palette)
                        }
                        customButton
                    }
                }

                if prefs.useCustomColors {
                    customSection
                }

                Section("Typeface & Size") {
                    Stepper("Font Size: \(Int(prefs.fontSize)) pt", value: $prefs.fontSize, in: 14...26, step: 1)
                    Picker("Typeface", selection: $prefs.typeface) {
                        ForEach(ReaderTypeface.allCases) { font in
                            Text(font.rawValue).tag(font)
                        }
                    }
                }

                Section("Page Layout") {
                    Picker("Line Spacing", selection: $prefs.lineSpacingMultiplier) {
                        Text("Compact").tag(1.35)
                        Text("Balanced").tag(1.55)
                        Text("Relaxed").tag(1.80)
                    }

                    Picker("Margins", selection: $prefs.horizontalMargin) {
                        Text("Narrow").tag(16.0)
                        Text("Standard").tag(24.0)
                        Text("Wide").tag(36.0)
                    }

                    Toggle("Justify Body Text", isOn: $prefs.fullJustification)
                }

                Section {
                    HStack {
                        Image(systemName: "tortoise.fill")
                        Slider(value: $speechRate, in: 0.35...0.65, step: 0.01)
                            .accessibilityLabel("Speaking speed")
                        Image(systemName: "hare.fill")
                    }

                    Picker("Highlight", selection: $highlightMode) {
                        Text("Sentence").tag("sentence")
                        Text("Paragraph").tag("paragraph")
                        Text("Off").tag("off")
                    }
                } header: {
                    Text("Read Aloud")
                } footer: {
                    Text(NaturalVoice.isAvailable
                         ? "The natural voice downloads once, the first time you use read aloud, then works offline."
                         : "The natural voice isn't included in this build, so Apple voices are used.")
                }
            }
            .onChange(of: speechRate) { _, _ in readAloud.settingsChanged() }
            .navigationTitle("Themes & Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    // MARK: Theme buttons

    private func presetButton(_ palette: ReaderThemePalette) -> some View {
        let isSelected = !preferences.useCustomColors && preferences.theme == palette
        return Button {
            preferences.useCustomColors = false
            preferences.theme = palette
        } label: {
            VStack(spacing: 6) {
                Circle()
                    .fill(palette.backgroundColor)
                    .overlay(
                        Circle().strokeBorder(
                            isSelected ? Color.blue : Color.secondary.opacity(0.3),
                            lineWidth: isSelected ? 2.5 : 1
                        )
                    )
                    .frame(width: 40, height: 40)
                Text(palette.title)
                    .font(.caption2)
                    .foregroundStyle(.primary)
            }
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity)
        .accessibilityLabel(palette.title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var customButton: some View {
        let isSelected = preferences.useCustomColors
        return Button {
            enableCustomColors()
        } label: {
            VStack(spacing: 6) {
                Circle()
                    .fill(
                        AngularGradient(
                            colors: [.red, .orange, .yellow, .green, .blue, .purple, .red],
                            center: .center
                        )
                    )
                    .overlay(
                        Circle().strokeBorder(
                            isSelected ? Color.blue : Color.secondary.opacity(0.3),
                            lineWidth: isSelected ? 2.5 : 1
                        )
                    )
                    .frame(width: 40, height: 40)
                Text("Custom")
                    .font(.caption2)
                    .foregroundStyle(.primary)
            }
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity)
        .accessibilityLabel("Custom colours")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    // MARK: Custom colours

    private var customSection: some View {
        let colors = preferences.resolvedColors(for: systemColorScheme)
        let ratio = ReaderColorMath.contrast(UIColor(colors.background), UIColor(colors.text))
        let isReadable = ratio >= 4.5

        return Section("Custom Colours") {
            ColorPicker("Background", selection: colorBinding(background: true), supportsOpacity: false)
            ColorPicker("Text", selection: colorBinding(background: false), supportsOpacity: false)

            Text("The quick brown fox jumps over the lazy dog.")
                .font(.system(.body, design: .serif))
                .foregroundStyle(colors.text)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(colors.background, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            HStack {
                Label(
                    contrastVerdict(ratio),
                    systemImage: isReadable ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
                )
                .foregroundStyle(isReadable ? Color.green : Color.orange)
                Spacer()
                Text(String(format: "%.1f : 1", ratio))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            if !isReadable {
                Button("Fix Text Colour") {
                    fixTextColour()
                }
            }
        }
    }

    private func contrastVerdict(_ ratio: Double) -> String {
        if ratio >= 7 { return "Great contrast" }
        if ratio >= 4.5 { return "Easy to read" }
        if ratio >= 3 { return "Low contrast" }
        return "Hard to read"
    }

    private func colorBinding(background: Bool) -> Binding<Color> {
        let prefs = preferences
        return Binding(
            get: {
                Color(readerHex: background ? prefs.customBackgroundHex : prefs.customTextHex) ?? .gray
            },
            set: { newColor in
                let hex = ReaderColorMath.hex(from: UIColor(newColor))
                if background {
                    prefs.customBackgroundHex = hex
                } else {
                    prefs.customTextHex = hex
                }
            }
        )
    }

    /// Starts Custom from whatever the page looks like right now.
    private func enableCustomColors() {
        guard !preferences.useCustomColors else { return }
        let colors = preferences.resolvedColors(for: systemColorScheme)
        preferences.customBackgroundHex = ReaderColorMath.hex(from: UIColor(colors.background))
        preferences.customTextHex = ReaderColorMath.hex(from: UIColor(colors.text))
        preferences.useCustomColors = true
    }

    private func fixTextColour() {
        let colors = preferences.resolvedColors(for: systemColorScheme)
        let fixed = ReaderColorMath.fixedTextColor(
            text: UIColor(colors.text),
            background: UIColor(colors.background)
        )
        preferences.customTextHex = ReaderColorMath.hex(from: fixed)
    }
}

struct ChapterListSheet: View {
    let chapters: [ReaderChapterItem]
    let bookmarks: [ReaderBookmark]
    let onSelectChapter: (Int) -> Void
    let onSelectBookmark: (ReaderBookmark) -> Void

    var body: some View {
        NavigationStack {
            List {
                Section("Chapters") {
                    ForEach(chapters) { chapter in
                        Button(chapter.title) {
                            onSelectChapter(chapter.id)
                        }
                    }
                }
                if !bookmarks.isEmpty {
                    Section("Bookmarks") {
                        ForEach(bookmarks) { mark in
                            Button {
                                onSelectBookmark(mark)
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(mark.chapterTitle)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                    Text(mark.excerpt)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(2)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Contents")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}


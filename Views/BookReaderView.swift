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

            // Software brightness warmth/dimming veil
            Color.black
                .opacity(max(0, 1.0 - preferences.softwareBrightness) * 0.65)
                .ignoresSafeArea()
                .allowsHitTesting(false)

            if isChromeVisible || loadFailed {
                readerOverlayChrome
                    .transition(.opacity)
            }
        }
        .statusBarHidden(!isChromeVisible)
        .task {
            await loadBook()
        }
        .sheet(isPresented: $isShowingTypographySheet) {
            ReaderTypographySheet()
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

        let loaded = await Task.detached(priority: .userInitiated) {
            EPUBArchiveReader.openBook(from: fileURL, cacheKey: cacheKey)
        }.value

        guard let loaded else {
            loadFailed = true
            return
        }
        epub = loaded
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
        if sectionChars >= 600, new.pageCount >= 2 {
            charsPerPage = Double(sectionChars) / Double(new.pageCount)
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
        try? modelContext.save()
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
                    Toggle("Match iOS Light & Dark Mode", isOn: $prefs.matchSystemDarkMode)
                        .disabled(prefs.useCustomColors)
                }

                if prefs.useCustomColors {
                    customSection
                }

                Section("Brightness") {
                    HStack {
                        Image(systemName: "sun.min")
                        Slider(value: $prefs.softwareBrightness, in: 0.35...1.0)
                        Image(systemName: "sun.max.fill")
                    }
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
                    .pickerStyle(.segmented)

                    Picker("Margins", selection: $prefs.horizontalMargin) {
                        Text("Narrow").tag(16.0)
                        Text("Standard").tag(24.0)
                        Text("Wide").tag(36.0)
                    }
                    .pickerStyle(.segmented)

                    Toggle("Justify Body Text", isOn: $prefs.fullJustification)
                }
            }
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
            preferences.matchSystemDarkMode = false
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

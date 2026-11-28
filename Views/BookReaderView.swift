import SwiftUI
import SwiftData

struct BookReaderView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var systemColorScheme
    @Environment(\.modelContext) private var modelContext
    @Environment(ReaderPreferences.self) private var preferences

    @Bindable var book: LocalBook

    @State private var chapters: [EPUBChapter] = []
    @State private var pages: [RenderedBookPage] = []
    @State private var currentPageIndex: Int = 0
    @State private var isChromeVisible: Bool = false
    @State private var isShowingTypographySheet: Bool = false
    @State private var isShowingChaptersSheet: Bool = false

    private var effectiveTheme: ReaderThemePalette {
        preferences.effectiveTheme(for: systemColorScheme)
    }

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                effectiveTheme.backgroundColor.ignoresSafeArea()

                if !pages.isEmpty {
                    PageTurnController(
                        pages: pages,
                        currentIndex: $currentPageIndex,
                        horizontalMargin: CGFloat(preferences.horizontalMargin),
                        backgroundColor: UIColor(effectiveTheme.backgroundColor),
                        secondaryTextColor: UIColor(effectiveTheme.textColor.opacity(0.48)),
                        onToggleChrome: {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                isChromeVisible.toggle()
                            }
                        },
                        onPageChanged: { page in
                            persistReadingProgress(for: page)
                        }
                    )
                    .ignoresSafeArea(edges: .bottom)
                }

                // Software brightness warmth/dimming veil
                Color.black
                    .opacity(max(0, 1.0 - preferences.softwareBrightness) * 0.65)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)

                if isChromeVisible {
                    readerOverlayChrome
                        .transition(.opacity)
                }
            }
            .statusBarHidden(!isChromeVisible)
            .onAppear {
                loadChaptersAndPaginate(size: proxy.size)
            }
            .onChange(of: preferences.typeface) { _, _ in repaginatePreservingOffset(size: proxy.size) }
            .onChange(of: preferences.fontSize) { _, _ in repaginatePreservingOffset(size: proxy.size) }
            .onChange(of: preferences.lineSpacingMultiplier) { _, _ in repaginatePreservingOffset(size: proxy.size) }
            .onChange(of: preferences.horizontalMargin) { _, _ in repaginatePreservingOffset(size: proxy.size) }
            .onChange(of: effectiveTheme) { _, _ in repaginatePreservingOffset(size: proxy.size) }
        }
        .sheet(isPresented: $isShowingTypographySheet) {
            ReaderTypographySheet()
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $isShowingChaptersSheet) {
            ChapterListSheet(
                chapters: chapters,
                bookmarks: book.bookmarks,
                onSelectChapter: { chapterIdx in
                    if let target = pages.firstIndex(where: { $0.chapterIndex == chapterIdx }) {
                        currentPageIndex = target
                        persistReadingProgress(for: pages[target])
                    }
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
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .background(.ultraThinMaterial)

            Spacer()

            if !pages.isEmpty {
                VStack(spacing: 8) {
                    Slider(
                        value: Binding(
                            get: { Double(currentPageIndex) },
                            set: { newVal in
                                let idx = min(max(0, Int(newVal.rounded())), pages.count - 1)
                                currentPageIndex = idx
                                persistReadingProgress(for: pages[idx])
                            }
                        ),
                        in: 0...Double(max(1, pages.count - 1)),
                        step: 1
                    )
                    ProgressView(value: book.readingProgress)
                        .tint(.blue)
                    Text("Page \(currentPageIndex + 1) of \(pages.count)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 14)
                .background(.ultraThinMaterial)
            }
        }
    }

    private var isCurrentPageBookmarked: Bool {
        guard pages.indices.contains(currentPageIndex) else { return false }
        let page = pages[currentPageIndex]
        return book.bookmarks.contains {
            $0.chapterIndex == page.chapterIndex &&
            NSLocationInRange($0.characterOffset, page.characterRange)
        }
    }

    private func toggleBookmarkOnCurrentPage() {
        guard pages.indices.contains(currentPageIndex) else { return }
        let page = pages[currentPageIndex]
        var updated = book.bookmarks
        if let idx = updated.firstIndex(where: {
            $0.chapterIndex == page.chapterIndex &&
            NSLocationInRange($0.characterOffset, page.characterRange)
        }) {
            updated.remove(at: idx)
        } else {
            let snippet = String(page.attributedSlice.string.prefix(90))
            updated.append(
                ReaderBookmark(
                    chapterIndex: page.chapterIndex,
                    characterOffset: page.characterRange.location,
                    chapterTitle: page.chapterTitle,
                    excerpt: snippet,
                    progress: book.readingProgress
                )
            )
        }
        book.bookmarks = updated
        try? modelContext.save()
    }

    private func loadChaptersAndPaginate(size: CGSize) {
        chapters = EPUBArchiveReader.loadChapters(
            from: book.localEPUBFileURL,
            fallbackTitle: book.title,
            fallbackSummary: book.summary
        )
        pages = EPUBPaginator.paginate(
            chapters: chapters,
            viewportSize: size,
            preferences: preferences,
            effectiveTheme: effectiveTheme
        )
        if book.readingProgress == 0,
           let start = chapters.first(where: { !$0.isFrontMatter }),
           let target = pages.firstIndex(where: { $0.chapterIndex == start.id }) {
            currentPageIndex = target
        } else {
            currentPageIndex = EPUBPaginator.pageIndex(
                matchingChapter: book.currentChapterIndex,
                characterOffset: book.currentCharacterOffset,
                in: pages
            )
        }
    }

    private func repaginatePreservingOffset(size: CGSize) {
        let savedChapter = book.currentChapterIndex
        let savedOffset = book.currentCharacterOffset
        pages = EPUBPaginator.paginate(
            chapters: chapters,
            viewportSize: size,
            preferences: preferences,
            effectiveTheme: effectiveTheme
        )
        currentPageIndex = EPUBPaginator.pageIndex(
            matchingChapter: savedChapter,
            characterOffset: savedOffset,
            in: pages
        )
    }

    private func persistReadingProgress(for page: RenderedBookPage) {
        book.currentChapterIndex = page.chapterIndex
        book.currentCharacterOffset = page.characterRange.location
        book.currentPageNumber = page.pageNumber
        book.totalEstimatedPages = pages.count
        book.readingProgress = Double(page.pageNumber) / Double(max(1, pages.count))
        book.lastReadAt = .now
        try? modelContext.save()
    }
}

struct ReaderTypographySheet: View {
    @Environment(ReaderPreferences.self) private var preferences

    var body: some View {
        @Bindable var prefs = preferences
        NavigationStack {
            Form {
                Section("Brightness") {
                    HStack {
                        Image(systemName: "sun.min")
                        Slider(value: $prefs.softwareBrightness, in: 0.35...1.0)
                        Image(systemName: "sun.max.fill")
                    }
                }

                Section("Theme") {
                    HStack(spacing: 12) {
                        ForEach(ReaderThemePalette.allCases) { palette in
                            Button {
                                prefs.matchSystemDarkMode = false
                                prefs.theme = palette
                            } label: {
                                VStack(spacing: 6) {
                                    Circle()
                                        .fill(palette.backgroundColor)
                                        .overlay(
                                            Circle().strokeBorder(
                                                prefs.theme == palette ? Color.blue : Color.secondary.opacity(0.3),
                                                lineWidth: prefs.theme == palette ? 2.5 : 1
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
                        }
                    }
                    Toggle("Match iOS Light & Dark Mode", isOn: $prefs.matchSystemDarkMode)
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
        }
    }
}

struct ChapterListSheet: View {
    let chapters: [EPUBChapter]
    let bookmarks: [ReaderBookmark]
    let onSelectChapter: (Int) -> Void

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
                            VStack(alignment: .leading, spacing: 4) {
                                Text(mark.chapterTitle)
                                    .font(.subheadline.weight(.semibold))
                                Text(mark.excerpt)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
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

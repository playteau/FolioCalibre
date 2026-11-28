import Foundation
import UIKit
import CoreText

struct EPUBChapter: Identifiable, Equatable {
    let id: Int
    let title: String
    let plainText: String
    var isFrontMatter: Bool = false
}

struct RenderedBookPage: Identifiable, Equatable {
    let id: Int
    let pageNumber: Int
    let chapterIndex: Int
    let chapterTitle: String
    let characterRange: NSRange
    let attributedSlice: NSAttributedString

    static func == (lhs: RenderedBookPage, rhs: RenderedBookPage) -> Bool {
        lhs.id == rhs.id &&
        lhs.chapterIndex == rhs.chapterIndex &&
        lhs.characterRange == rhs.characterRange
    }
}

enum EPUBPaginator {
    /// Slices chapters into exact viewport-fitting pages via CoreText CTFramesetter
    /// so swipe-left and swipe-right never vertically clip or scroll.
    static func paginate(
        chapters: [EPUBChapter],
        viewportSize: CGSize,
        preferences: ReaderPreferences,
        effectiveTheme: ReaderThemePalette
    ) -> [RenderedBookPage] {
        let usableWidth = max(180, viewportSize.width - CGFloat(preferences.horizontalMargin * 2))
        let usableHeight = max(240, viewportSize.height - 96)
        let frameRect = CGRect(x: 0, y: 0, width: usableWidth, height: usableHeight)

        let bodyFont = preferences.typeface.uiFont(size: CGFloat(preferences.fontSize))
        let headingFont = preferences.typeface.uiFont(size: CGFloat(preferences.fontSize * 1.28))
        let inkColor = UIColor(effectiveTheme.textColor)

        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.lineHeightMultiple = CGFloat(preferences.lineSpacingMultiplier * 0.85)
        paragraphStyle.paragraphSpacing = CGFloat(preferences.fontSize * 0.65)
        paragraphStyle.alignment = preferences.fullJustification ? .justified : .natural
        paragraphStyle.hyphenationFactor = 0.8

        let headingStyle = NSMutableParagraphStyle()
        headingStyle.paragraphSpacing = CGFloat(preferences.fontSize * 1.0)
        headingStyle.paragraphSpacingBefore = CGFloat(preferences.fontSize * 0.4)
        headingStyle.alignment = .left

        var allPages: [RenderedBookPage] = []
        var runningPageNumber = 1

        for chapter in chapters {
            let fullAttributed = NSMutableAttributedString(
                string: "\(chapter.title)\n",
                attributes: [
                    .font: headingFont,
                    .foregroundColor: inkColor,
                    .paragraphStyle: headingStyle
                ]
            )
            fullAttributed.append(
                NSAttributedString(
                    string: chapter.plainText,
                    attributes: [
                        .font: bodyFont,
                        .foregroundColor: inkColor,
                        .paragraphStyle: paragraphStyle
                    ]
                )
            )

            let framesetter = CTFramesetterCreateWithAttributedString(fullAttributed as CFAttributedString)
            let totalLength = fullAttributed.length
            var cursor = 0

            while cursor < totalLength {
                let path = CGPath(rect: frameRect, transform: nil)
                let frame = CTFramesetterCreateFrame(
                    framesetter,
                    CFRangeMake(cursor, 0),
                    path,
                    nil
                )
                let visibleRange = CTFrameGetVisibleStringRange(frame)
                let length = max(1, visibleRange.length)
                let nsRange = NSRange(location: cursor, length: min(length, totalLength - cursor))
                let slice = fullAttributed.attributedSubstring(from: nsRange)

                allPages.append(
                    RenderedBookPage(
                        id: runningPageNumber - 1,
                        pageNumber: runningPageNumber,
                        chapterIndex: chapter.id,
                        chapterTitle: chapter.title,
                        characterRange: nsRange,
                        attributedSlice: slice
                    )
                )
                cursor += nsRange.length
                runningPageNumber += 1
            }
        }
        return allPages
    }

    /// Restores the exact page matching the saved chapter and character offset after reflow.
    static func pageIndex(
        matchingChapter chapterIndex: Int,
        characterOffset: Int,
        in pages: [RenderedBookPage]
    ) -> Int {
        if let exact = pages.firstIndex(where: {
            $0.chapterIndex == chapterIndex && NSLocationInRange(characterOffset, $0.characterRange)
        }) {
            return exact
        }
        if let chapterStart = pages.firstIndex(where: { $0.chapterIndex == chapterIndex }) {
            return chapterStart
        }
        return 0
    }
}

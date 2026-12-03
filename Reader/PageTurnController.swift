import SwiftUI
import UIKit

/// Wraps UIPageViewController for native 120Hz swipe-left / swipe-right page turns
/// plus left/right margin tap zones and center-tap chrome toggling.
struct PageTurnController: UIViewControllerRepresentable {
    let pages: [RenderedBookPage]
    @Binding var currentIndex: Int
    /// Goes up every time the book is re-paginated, so cached neighbour pages get rebuilt.
    let layoutVersion: Int
    let horizontalMargin: CGFloat
    let backgroundColor: UIColor
    let textColor: UIColor
    let secondaryTextColor: UIColor
    let onToggleChrome: () -> Void
    let onPageChanged: (RenderedBookPage) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIViewController(context: Context) -> UIPageViewController {
        let pvc = UIPageViewController(
            transitionStyle: .scroll,
            navigationOrientation: .horizontal,
            options: [UIPageViewController.OptionsKey.interPageSpacing: 16]
        )
        pvc.dataSource = context.coordinator
        pvc.delegate = context.coordinator
        pvc.view.backgroundColor = backgroundColor

        let tapGesture = UITapGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleTap(_:))
        )
        pvc.view.addGestureRecognizer(tapGesture)

        if let initialVC = context.coordinator.makeLeafController(at: currentIndex) {
            pvc.setViewControllers([initialVC], direction: .forward, animated: false)
        }

        context.coordinator.appliedBackground = backgroundColor
        context.coordinator.appliedText = textColor
        context.coordinator.appliedLayoutVersion = layoutVersion
        return pvc
    }

    func updateUIViewController(_ pvc: UIPageViewController, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        pvc.view.backgroundColor = backgroundColor

        guard !pages.isEmpty else { return }
        let clampedIndex = min(max(0, currentIndex), pages.count - 1)

        // Pages next to the visible one are created ahead of time. If the colours or the
        // layout changed, those cached pages are out of date and must be rebuilt.
        let needsRebuild =
            coordinator.appliedBackground != backgroundColor ||
            coordinator.appliedText != textColor ||
            coordinator.appliedLayoutVersion != layoutVersion
        coordinator.appliedBackground = backgroundColor
        coordinator.appliedText = textColor
        coordinator.appliedLayoutVersion = layoutVersion

        if let visible = pvc.viewControllers?.first as? SinglePageLeafController {
            if visible.pageIndex != clampedIndex {
                let direction: UIPageViewController.NavigationDirection =
                    clampedIndex > visible.pageIndex ? .forward : .reverse
                if let targetVC = coordinator.makeLeafController(at: clampedIndex) {
                    pvc.setViewControllers([targetVC], direction: direction, animated: !needsRebuild)
                }
            } else if needsRebuild {
                if let freshVC = coordinator.makeLeafController(at: clampedIndex) {
                    pvc.setViewControllers([freshVC], direction: .forward, animated: false)
                }
            } else {
                visible.configure(
                    page: pages[clampedIndex],
                    totalPages: pages.count,
                    margin: horizontalMargin,
                    background: backgroundColor,
                    textColor: textColor,
                    secondaryColor: secondaryTextColor
                )
            }
        }
    }

    final class Coordinator: NSObject, UIPageViewControllerDataSource, UIPageViewControllerDelegate {
        var parent: PageTurnController
        var appliedBackground: UIColor?
        var appliedText: UIColor?
        var appliedLayoutVersion: Int = -1

        init(parent: PageTurnController) {
            self.parent = parent
        }

        func makeLeafController(at index: Int) -> SinglePageLeafController? {
            guard parent.pages.indices.contains(index) else { return nil }
            let vc = SinglePageLeafController()
            vc.pageIndex = index
            vc.configure(
                page: parent.pages[index],
                totalPages: parent.pages.count,
                margin: parent.horizontalMargin,
                background: parent.backgroundColor,
                textColor: parent.textColor,
                secondaryColor: parent.secondaryTextColor
            )
            return vc
        }

        func pageViewController(
            _ pageViewController: UIPageViewController,
            viewControllerBefore viewController: UIViewController
        ) -> UIViewController? {
            guard let current = viewController as? SinglePageLeafController else { return nil }
            return makeLeafController(at: current.pageIndex - 1)
        }

        func pageViewController(
            _ pageViewController: UIPageViewController,
            viewControllerAfter viewController: UIViewController
        ) -> UIViewController? {
            guard let current = viewController as? SinglePageLeafController else { return nil }
            return makeLeafController(at: current.pageIndex + 1)
        }

        func pageViewController(
            _ pageViewController: UIPageViewController,
            didFinishAnimating finished: Bool,
            previousViewControllers: [UIViewController],
            transitionCompleted completed: Bool
        ) {
            guard
                completed,
                let visible = pageViewController.viewControllers?.first as? SinglePageLeafController,
                parent.pages.indices.contains(visible.pageIndex)
            else { return }

            parent.currentIndex = visible.pageIndex
            parent.onPageChanged(parent.pages[visible.pageIndex])
        }

        @objc func handleTap(_ recognizer: UITapGestureRecognizer) {
            guard let view = recognizer.view else { return }
            let xRatio = recognizer.location(in: view).x / max(1, view.bounds.width)
            if xRatio < 0.22, parent.currentIndex > 0 {
                let prev = parent.currentIndex - 1
                parent.currentIndex = prev
                parent.onPageChanged(parent.pages[prev])
            } else if xRatio > 0.78, parent.currentIndex < parent.pages.count - 1 {
                let next = parent.currentIndex + 1
                parent.currentIndex = next
                parent.onPageChanged(parent.pages[next])
            } else {
                parent.onToggleChrome()
            }
        }
    }
}

final class SinglePageLeafController: UIViewController {
    var pageIndex: Int = 0
    private let headerLabel = UILabel()
    private let textView = UITextView()
    private let footerLabel = UILabel()

    override func viewDidLoad() {
        super.viewDidLoad()
        headerLabel.font = .systemFont(ofSize: 11, weight: .medium)
        headerLabel.textAlignment = .center
        headerLabel.translatesAutoresizingMaskIntoConstraints = false

        textView.isEditable = false
        textView.isSelectable = false
        textView.isScrollEnabled = false
        textView.backgroundColor = .clear
        textView.textContainerInset = .zero
        textView.textContainer.lineFragmentPadding = 0
        textView.translatesAutoresizingMaskIntoConstraints = false

        footerLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        footerLabel.textAlignment = .center
        footerLabel.translatesAutoresizingMaskIntoConstraints = false

        view.addSubview(headerLabel)
        view.addSubview(textView)
        view.addSubview(footerLabel)

        NSLayoutConstraint.activate([
            headerLabel.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
            headerLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            headerLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),

            textView.topAnchor.constraint(equalTo: headerLabel.bottomAnchor, constant: 16),
            textView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            textView.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),
            textView.bottomAnchor.constraint(equalTo: footerLabel.topAnchor, constant: -16),

            footerLabel.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -10),
            footerLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            footerLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24)
        ])
    }

    func configure(
        page: RenderedBookPage,
        totalPages: Int,
        margin: CGFloat,
        background: UIColor,
        textColor: UIColor,
        secondaryColor: UIColor
    ) {
        view.backgroundColor = background
        headerLabel.text = page.chapterTitle
        headerLabel.textColor = secondaryColor

        // The text colour is applied here, not when the book is paginated,
        // so changing colours never needs a re-flow.
        let styled = NSMutableAttributedString(attributedString: page.attributedSlice)
        styled.addAttribute(
            .foregroundColor,
            value: textColor,
            range: NSRange(location: 0, length: styled.length)
        )
        textView.attributedText = styled
        textView.textContainerInset = UIEdgeInsets(top: 0, left: margin - 24, bottom: 0, right: margin - 24)

        footerLabel.text = "\(page.pageNumber) of \(totalPages)"
        footerLabel.textColor = secondaryColor
    }
}

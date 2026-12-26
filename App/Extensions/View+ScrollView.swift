//
//  View+ScrollView.swift
//  Inlet
//
//  Created by SlippinDylan on 2026/01/07.
//  SwiftUI scroll view with AppKit overlay-scroller configuration
//

import SwiftUI
import AppKit

/// A SwiftUI scroll view that always uses AppKit overlay scrollers.
///
/// Keeping SwiftUI's `ScrollView` as the layout container lets it participate
/// in window safe-area layout. The background configurator only adjusts the
/// enclosing `NSScrollView`, preventing legacy scrollers from shifting content.
///
/// Usage:
/// ```swift
/// InletScrollView {
///     VStack(alignment: .leading, spacing: 24) {
///         // Content
///     }
///     .padding()
/// }
/// ```
struct InletScrollView<Content: View>: View {
    private let showsVerticalScroller: Bool
    private let showsHorizontalScroller: Bool
    private let content: Content

    init(
        showsVerticalScroller: Bool = true,
        showsHorizontalScroller: Bool = false,
        @ViewBuilder content: () -> Content
    ) {
        self.showsVerticalScroller = showsVerticalScroller
        self.showsHorizontalScroller = showsHorizontalScroller
        self.content = content()
    }

    private var axes: Axis.Set {
        var axes: Axis.Set = []
        if showsVerticalScroller {
            axes.insert(.vertical)
        }
        if showsHorizontalScroller {
            axes.insert(.horizontal)
        }
        return axes
    }

    var body: some View {
        ScrollView(axes, showsIndicators: showsVerticalScroller || showsHorizontalScroller) {
            content
                .frame(
                    maxWidth: showsVerticalScroller ? .infinity : nil,
                    maxHeight: showsHorizontalScroller ? .infinity : nil
                )
                .background {
                    // The reader must live in the document subtree to find its enclosing NSScrollView.
                    OverlayScrollerConfigurator(
                        showsVerticalScroller: showsVerticalScroller,
                        showsHorizontalScroller: showsHorizontalScroller
                    )
                }
        }
    }
}

private struct OverlayScrollerConfigurator: NSViewRepresentable {
    let showsVerticalScroller: Bool
    let showsHorizontalScroller: Bool

    func makeNSView(context: Context) -> OverlayScrollerConfigurationView {
        OverlayScrollerConfigurationView(
            showsVerticalScroller: showsVerticalScroller,
            showsHorizontalScroller: showsHorizontalScroller
        )
    }

    func updateNSView(_ view: OverlayScrollerConfigurationView, context: Context) {
        view.showsVerticalScroller = showsVerticalScroller
        view.showsHorizontalScroller = showsHorizontalScroller
        view.configureScrollView()
    }
}

private final class OverlayScrollerConfigurationView: NSView {
    var showsVerticalScroller: Bool
    var showsHorizontalScroller: Bool

    init(showsVerticalScroller: Bool, showsHorizontalScroller: Bool) {
        self.showsVerticalScroller = showsVerticalScroller
        self.showsHorizontalScroller = showsHorizontalScroller
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // Attachment, not creation, establishes the native scroll-view ancestry.
        configureScrollView()
    }

    func configureScrollView() {
        guard let scrollView = enclosingScrollView else { return }
        scrollView.scrollerStyle = .overlay
        scrollView.autohidesScrollers = true
        scrollView.hasVerticalScroller = showsVerticalScroller
        scrollView.hasHorizontalScroller = showsHorizontalScroller
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.verticalScrollElasticity = .automatic
        scrollView.horizontalScrollElasticity = .automatic
        scrollView.usesPredominantAxisScrolling = false
    }
}

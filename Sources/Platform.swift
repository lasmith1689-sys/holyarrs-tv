import SwiftUI

/// One code base for Apple TV and iPhone. Every size in the screens is written for a 1920-point-wide TV
/// seen from the couch; on iPhone the same layouts are drawn smaller:
///   S(x)  lengths (heights, spacing, padding, corner radii): about 42%
///   W(x)  widths: the same, but never wider than a phone screen's content area
///   F(x)  font sizes: about 55% (text shrinks less than pictures, so it stays readable)
enum Device {
    #if os(tvOS)
    static let isTV = true
    #else
    static let isTV = false
    #endif
}

func S(_ x: CGFloat) -> CGFloat { Device.isTV ? x : (x * 0.42).rounded() }
func W(_ x: CGFloat) -> CGFloat { Device.isTV ? x : min((x * 0.42).rounded(), 320) }
func F(_ x: CGFloat) -> CGFloat { Device.isTV ? x : max(12, (x * 0.55 * TextSize.factor).rounded()) }

/// iPhone text follows the Text Size setting (Release 4): 1 at the default size (today's sizes), smaller and larger
/// with the setting, capped at the first accessibility size so rows and buttons keep their shape. The app redraws
/// when the setting changes (RootView keys on it).
enum TextSize {
    static let cap: CGFloat = 1.65  // Accessibility 1 (28 / 17 pt body)
    static var factor: CGFloat {
        #if os(iOS)
        let body: CGFloat = 17
        return min(cap, max(0.82, UIFontMetrics(forTextStyle: .body).scaledValue(for: body) / body))
        #else
        return 1
        #endif
    }
}

extension View {
    /// A focus section on Apple TV (so Up/Down from anywhere in a row lands in it); nothing on iPhone.
    @ViewBuilder func tvFocusSection() -> some View {
        #if os(tvOS)
        focusSection()
        #else
        self
        #endif
    }

    /// Makes a non-button area focusable on Apple TV (to scroll to it with the remote); nothing on iPhone.
    @ViewBuilder func tvFocusable() -> some View {
        #if os(tvOS)
        focusable()
        #else
        self
        #endif
    }

    /// The tvOS card button look (a lifting, lit tile); a plain button on iPhone.
    @ViewBuilder func cardButtonStyle() -> some View {
        #if os(tvOS)
        buttonStyle(.card)
        #else
        buttonStyle(.plain)
        #endif
    }
}

/// Left to right, starting a new line when the next item doesn't fit (iPhone: a title's year, runtime and badges).
/// An HStack of fixed-size badges wider than the phone squeezed the year and runtime to nothing and made the whole
/// film page wider than the screen, cutting off the left edge of its buttons (Screen check trees, builds 381-391:
/// page 439 pt wide on a 402 pt iPhone). Items keep their own size; one wider than the line is offered the line.
struct WrapRow: Layout {
    var spacing: CGFloat = 8
    var lineSpacing: CGFloat = 6

    private func lines(_ maxWidth: CGFloat, _ subviews: Subviews) -> [[(index: Int, size: CGSize)]] {
        var out: [[(index: Int, size: CGSize)]] = [[]]
        var x: CGFloat = 0
        for (i, s) in subviews.enumerated() {
            var size = s.sizeThatFits(.unspecified)
            if size.width > maxWidth { size = s.sizeThatFits(ProposedViewSize(width: maxWidth, height: nil)) }
            size.width = min(size.width, maxWidth)
            if !out[out.count - 1].isEmpty && x + spacing + size.width > maxWidth {
                out.append([])
                x = 0
            }
            x += (out[out.count - 1].isEmpty ? 0 : spacing) + size.width
            out[out.count - 1].append((i, size))
        }
        return out.filter { !$0.isEmpty }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let ls = lines(proposal.width ?? .infinity, subviews)
        let width = ls.map { l in l.map(\.size.width).reduce(0, +) + spacing * CGFloat(max(0, l.count - 1)) }.max() ?? 0
        let height = ls.map { l in l.map(\.size.height).max() ?? 0 }.reduce(0, +) + lineSpacing * CGFloat(max(0, ls.count - 1))
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for l in lines(bounds.width, subviews) {
            let h = l.map(\.size.height).max() ?? 0
            var x = bounds.minX
            for item in l {  // each line's items centred on the line, like an HStack
                subviews[item.index].place(at: CGPoint(x: x, y: y + (h - item.size.height) / 2), anchor: .topLeading,
                                           proposal: ProposedViewSize(item.size))
                x += item.size.width + spacing
            }
            y += h + lineSpacing
        }
    }
}

/// Side by side on Apple TV, stacked on iPhone (poster beside the details, a row and its buttons).
struct AdaptiveStack<Content: View>: View {
    var tvAlignment: VerticalAlignment = .center
    var phoneAlignment: HorizontalAlignment = .leading
    var spacing: CGFloat
    @ViewBuilder let content: Content

    var body: some View {
        if Device.isTV {
            HStack(alignment: tvAlignment, spacing: spacing) { content }
        } else {
            VStack(alignment: phoneAlignment, spacing: spacing) { content }
        }
    }
}

import SwiftUI

/// The icon's palette (Luke, 29 Nov 2026): the darkest ray (petrol) is the ground, the play button's cream is the text,
/// gold is for actions, progress and selection, orange for anything live or in use, aqua for ready and on the PC.
enum Theme {
    static let petrol = Color(red: 0.016, green: 0.086, blue: 0.110)       // #04161C
    static let surface = Color(red: 0.055, green: 0.200, blue: 0.251)      // #0E3340 cards, rows, guide cells
    static let surfaceDeep = Color(red: 0.043, green: 0.165, blue: 0.200)  // #0B2A33
    static let cream = Color(red: 0.969, green: 0.906, blue: 0.784)        // #F7E7C8
    static let accent = Color(red: 0.961, green: 0.639, blue: 0.059)       // #F5A30F gold
    static let live = Color(red: 0.855, green: 0.298, blue: 0.004)         // #DA4C01 orange: live, in use, focus glow
    static let liveBadge = Color(red: 0.761, green: 0.263, blue: 0.004)    // #C24301 LIVE and REC badges (white text passes 4.5:1)
    static let ready = Color(red: 0.239, green: 0.702, blue: 0.647)        // #3DB3A5 aqua: ready, on the PC, away
    static let kraft = Color(red: 0.969, green: 0.776, blue: 0.498)        // #F7C67F the icon's paper
    static let background = LinearGradient(colors: [Color(red: 0.027, green: 0.125, blue: 0.161),   // #072029
                                                    Color(red: 0.012, green: 0.067, blue: 0.090)],  // #031117
                                           startPoint: .top, endPoint: .bottom)
    static let dim = cream.opacity(0.62)
    static let sidePadding: CGFloat = S(80)
}

// Liquid Glass on tvOS and iOS 26, with the frosted material the app used before as the fallback (tvOS/iOS 18, and the
// Apple TV HD, which tvOS 26 shows without glass). Glass is for controls only: buttons, pills and panels over the
// picture. Posters, cards and rows stay solid (Apple HIG, Materials: "Don't use Liquid Glass in the content layer").
extension View {
    /// A page's main action: gold-tinted glass (the app's tint) with petrol text.
    @ViewBuilder func prominentButton() -> some View {
        if #available(iOS 26.0, tvOS 26.0, *) {
            self.buttonStyle(.glassProminent).tint(Theme.accent).foregroundStyle(Theme.petrol)
        } else {
            self.buttonStyle(.borderedProminent).tint(Theme.accent).foregroundStyle(Theme.petrol)
        }
    }

    /// A secondary action: clear glass with cream text (the app's gold tint made it muddy amber glass). On a container it
    /// styles the buttons inside that set no style of their own (tvOS draws those in the gold tint otherwise).
    @ViewBuilder func glassButton() -> some View {
        #if os(tvOS)
        self.buttonStyle(InkButtonStyle(look: .glass)).tint(Theme.cream)
        #else
        if #available(iOS 26.0, *) {
            self.buttonStyle(.glass).tint(Theme.cream)
        } else {
            self.buttonStyle(.bordered).tint(Theme.cream)
        }
        #endif
    }

    /// The system's bordered button, readable when focused on Apple TV (InkButtonStyle).
    @ViewBuilder func softButton() -> some View {
        #if os(tvOS)
        self.buttonStyle(InkButtonStyle(look: .bordered))
        #else
        self.buttonStyle(.bordered)
        #endif
    }

    /// On the whole app: buttons that set no style of their own stay readable when focused on Apple TV.
    @ViewBuilder func readableButtons() -> some View {
        #if os(tvOS)
        self.buttonStyle(InkButtonStyle())
        #else
        self
        #endif
    }

    /// A text field whose text stays readable on the white focus platter of Apple TV; as it is on iPhone.
    @ViewBuilder func fieldInk() -> some View {
        #if os(tvOS)
        modifier(FieldInk())
        #else
        self
        #endif
    }

    /// glassButton() on Apple TV only: on iPhone the taller glass buttons pushed a show's Seasons row under the tab bar.
    @ViewBuilder func glassButtonOnTV() -> some View {
        if Device.isTV {
            self.glassButton()
        } else {
            self
        }
    }

    /// A pill or panel floating over content or the picture.
    @ViewBuilder func glassPanel<Outline: Shape>(_ shape: Outline) -> some View {
        if #available(iOS 26.0, tvOS 26.0, *) {
            self.glassEffect(.regular, in: shape)
        } else {
            self.background(.ultraThinMaterial, in: shape)
        }
    }
}

#if os(tvOS)
/// tvOS lights the focused button white, but the app's cream text (set once for every screen in App.swift) stayed cream
/// on it: "Play in 4K", "Cancel", a season and Settings' rows couldn't be read while selected (screen check of build 521,
/// 2026-12-25). The system's own look, with petrol text while focused.
struct InkButtonStyle: PrimitiveButtonStyle {
    enum Look { case automatic, bordered, glass }
    var look: Look = .automatic

    @ViewBuilder func makeBody(configuration: Configuration) -> some View {
        switch look {
        case .automatic: button(configuration).buttonStyle(.automatic)
        case .bordered: button(configuration).buttonStyle(.bordered)
        case .glass:
            if #available(tvOS 26.0, *) {
                button(configuration).buttonStyle(.glass)
            } else {
                button(configuration).buttonStyle(.bordered)
            }
        }
    }

    private func button(_ c: Configuration) -> some View {
        Button(role: c.role) { c.trigger() } label: { FocusInk { c.label } }
    }
}

private struct FocusInk<Content: View>: View {
    @Environment(\.isFocused) private var focused
    @ViewBuilder let content: Content

    var body: some View {
        content.foregroundStyle(focused ? AnyShapeStyle(Theme.petrol) : AnyShapeStyle(.foreground))
    }
}

private struct FieldInk: ViewModifier {
    @FocusState private var focused: Bool

    func body(content: Content) -> some View {
        content.focused($focused).foregroundStyle(focused ? Theme.petrol : Theme.cream)
    }
}
#endif

/// A switch in Settings. On Apple TV the system's row drew "On" in cream on the white focus platter, out of reach of
/// the label's own colour, so there it is a row button that says On or Off.
struct SettingToggle: View {
    let title: String
    @Binding var isOn: Bool

    init(_ title: String, isOn: Binding<Bool>) {
        self.title = title
        _isOn = isOn
    }

    var body: some View {
        #if os(tvOS)
        Button { isOn.toggle() } label: {
            HStack {
                Text(title)
                Spacer()
                Text(isOn ? "On" : "Off")
            }
        }
        .accessibilityLabel(title)
        .accessibilityValue(isOn ? "On" : "Off")
        #else
        Toggle(title, isOn: $isOn)
        #endif
    }
}

/// Buttons draw their own focus look (PosterCell, WideCell, ListRow), so the system highlight is turned off.
struct QuietButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.8 : 1)
    }
}

/// A list row or chip that shows plainly which one is selected on Apple TV (QuietButtonStyle has no focus look at
/// all, so in the episode list nobody could tell which episode the remote was on, Nov 27 2026): the focused one
/// lifts, brightens and gets a gold outline. On iPhone it is QuietButtonStyle.
struct FocusRowStyle: ButtonStyle {
    var radius: CGFloat = 14
    func makeBody(configuration: Configuration) -> some View {
        Body(label: configuration.label, pressed: configuration.isPressed, radius: radius)
    }

    private struct Body<L: View>: View {
        let label: L
        let pressed: Bool
        let radius: CGFloat
        @Environment(\.isFocused) private var focused

        var body: some View {
            #if os(tvOS)
            label
                .background(Color.white.opacity(focused ? 0.16 : 0), in: RoundedRectangle(cornerRadius: S(radius)))
                .overlay(RoundedRectangle(cornerRadius: S(radius)).stroke(Theme.accent, lineWidth: focused ? 5 : 0))
                .scaleEffect(focused ? 1.03 : 1)
                .shadow(color: .black.opacity(focused ? 0.5 : 0), radius: 18, y: 8)
                .opacity(pressed ? 0.8 : 1)
                .animation(.easeOut(duration: 0.15), value: focused)
            #else
            label.opacity(pressed ? 0.8 : 1)
            #endif
        }
    }
}

/// A picture from HolyArrs (its TMDB cache or its own artwork), with a typographic stand-in underneath.
struct Artwork: View {
    @EnvironmentObject private var api: HolyArrs
    let raw: String?
    var width = 342
    var title: String = ""
    var subtitle: String? = nil
    /// No stand-in (logos sit on top of other art).
    var plain = false
    var fit = false

    var body: some View {
        ZStack {
            if !plain {
                LinearGradient(colors: [Theme.surface, Theme.surfaceDeep], startPoint: .topLeading, endPoint: .bottomTrailing)
            }
            if !title.isEmpty {
                VStack(spacing: S(10)) {
                    Text(title).font(.system(size: F(26), weight: .bold)).multilineTextAlignment(.center)
                    if let subtitle { Text(subtitle).font(.system(size: F(20))).foregroundStyle(Theme.dim) }
                }
                .padding(S(20))
            }
            if let url = api.image(raw, width: width) {
                AsyncImage(url: url, transaction: Transaction(animation: .easeIn(duration: 0.25))) { phase in
                    if let image = phase.image { image.resizable().aspectRatio(contentMode: fit ? .fit : .fill) }
                }
            }
        }
    }
}

/// Posters HolyArrs leaves out of some answers (Library titles, Library hits in search suggestions): read once
/// from the title's TMDB page through HolyArrs (GET /metadata/{kind}/{tmdb}) and kept for the session.
@MainActor
final class PosterCache {
    static let shared = PosterCache()
    private var known: [String: String] = [:]
    private var asking: [String: Task<String?, Never>] = [:]

    func poster(_ api: HolyArrs, kind: Card.Kind, tmdb: String) async -> String? {
        let key = "\(kind.rawValue):\(tmdb)"
        if let p = known[key] { return p }
        if let t = asking[key] { return await t.value }
        let t = Task { () -> String? in
            (try? await api.get("metadata/\(kind.rawValue)/\(tmdb)"))?["poster"].string
        }
        asking[key] = t
        let p = await t.value
        asking[key] = nil
        if let p { known[key] = p }
        return p
    }
}

/// A poster that lifts and glows when focused, with its title underneath (as in RTX 4K's gallery).
struct PosterCell: View {
    let card: Card
    var width: CGFloat = S(250)
    @Environment(\.isFocused) private var focused
    @EnvironmentObject private var api: HolyArrs
    @State private var fetched: String?

    var body: some View {
        VStack(alignment: .leading, spacing: S(14)) {
            Artwork(raw: card.poster ?? fetched, width: 342, title: card.name, subtitle: card.year.map(String.init))
                .task(id: card.id) {
                    guard card.poster == nil, card.kind != .artist, let tmdb = card.tmdb else { return }
                    fetched = await PosterCache.shared.poster(api, kind: card.kind, tmdb: tmdb)
                }
                .frame(width: width, height: width * 1.5)
                .overlay(alignment: .topTrailing) {
                    if let status = card.status { StatusDot(status: status).padding(S(12)) }
                }
                .clipShape(RoundedRectangle(cornerRadius: S(14), style: .continuous))
                .overlay { FocusSheen(focused: focused, radius: S(14)) }
                .overlay(RoundedRectangle(cornerRadius: S(14), style: .continuous)
                    .stroke(Color.white.opacity(focused ? 0.9 : 0.08), lineWidth: focused ? 3 : 1))
                .shadow(color: focused ? Theme.live.opacity(0.5) : .black.opacity(0.35), radius: focused ? 34 : 10, y: focused ? 20 : 6)
                .scaleEffect(focused ? 1.08 : 1.0)
            VStack(alignment: .leading, spacing: S(4)) {
                Text(card.name).font(.system(size: F(24), weight: .semibold)).lineLimit(1)
                Text(card.line ?? card.stableYear).font(.system(size: F(21))).foregroundStyle(Theme.dim).lineLimit(1)
            }
            .frame(width: width, alignment: .leading)
            .foregroundStyle(focused ? Color.white : Color.white.opacity(0.75))
            .offset(y: focused ? S(14) : 0)
        }
        .animation(.easeOut(duration: 0.18), value: focused)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(card.year.map { "\(card.name), \($0)" } ?? card.name)
    }
}

/// A wide backdrop card with the title's logo or name on it (Explore's movie and show rows).
struct WideCell: View {
    let card: Card
    @Environment(\.isFocused) private var focused

    var body: some View {
        VStack(alignment: .leading, spacing: S(12)) {
            ZStack(alignment: .bottomLeading) {
                Artwork(raw: card.backdrop ?? card.poster, width: 780, title: card.backdrop == nil && card.poster == nil ? card.name : "")
                LinearGradient(colors: [.clear, .black.opacity(0.75)], startPoint: .center, endPoint: .bottom)
                Group {
                    if let logo = card.logo {
                        Artwork(raw: logo, width: 500, plain: true, fit: true).frame(width: W(260), height: S(90), alignment: .bottomLeading)
                    } else {
                        Text(card.name).font(.system(size: F(30), weight: .heavy)).lineLimit(2).shadow(radius: S(6))
                    }
                }
                .padding(S(20))
            }
            .frame(width: W(480), height: S(270))
            .overlay(alignment: .topTrailing) {
                if let status = card.status { StatusDot(status: status).padding(S(14)) }
            }
            .clipShape(RoundedRectangle(cornerRadius: S(14), style: .continuous))
            .overlay { FocusSheen(focused: focused, radius: S(14)) }
            .overlay(RoundedRectangle(cornerRadius: S(14), style: .continuous)
                .stroke(Color.white.opacity(focused ? 0.9 : 0.08), lineWidth: focused ? 3 : 1))
            .shadow(color: focused ? Theme.live.opacity(0.5) : .black.opacity(0.35), radius: focused ? 34 : 10, y: focused ? 20 : 6)
            .scaleEffect(focused ? 1.06 : 1.0)
            Text(card.line ?? card.stableYear)
                .font(.system(size: F(21))).foregroundStyle(Theme.dim).lineLimit(1)
                .frame(width: W(480), alignment: .leading)
                .offset(y: focused ? S(12) : 0)
        }
        .animation(.easeOut(duration: 0.18), value: focused)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(card.year.map { "\(card.name), \($0)" } ?? card.name)
    }
}

/// A small amber marker on a card: in the Library, asked for, downloading.
struct StatusDot: View {
    let status: String

    var body: some View {
        Text(status.uppercased())
            .font(.system(size: F(15), weight: .heavy))
            .tracking(1)
            .padding(.horizontal, S(10))
            .padding(.vertical, S(5))
            .background(Capsule().fill(status == "In library" ? Theme.ready : Theme.petrol.opacity(0.75)))
            .foregroundStyle(status == "In library" ? Theme.petrol : Theme.accent)
    }
}

struct Badge: View {
    let text: String
    var focused = false

    var body: some View {
        Text(text)
            .font(.system(size: F(18), weight: .bold))
            .tracking(1.2)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, S(12))
            .padding(.vertical, S(5))
            .overlay(RoundedRectangle(cornerRadius: S(6)).stroke(focused ? Color.black.opacity(0.5) : Color.white.opacity(0.4), lineWidth: S(2)))
            .foregroundStyle(focused ? Color.black.opacity(0.7) : Color.white.opacity(0.8))
    }
}

/// One titled, horizontally scrolling row of cards that open their title page.
struct CardRow: View {
    let title: String
    var subtitle: String? = nil
    let cards: [Card]
    var wide = false

    var body: some View {
        if !cards.isEmpty {
            VStack(alignment: .leading, spacing: S(18)) {
                VStack(alignment: .leading, spacing: S(4)) {
                    Text(title).font(.system(size: F(34), weight: .bold))
                    if let subtitle { Text(subtitle).font(.system(size: F(22))).foregroundStyle(Theme.dim) }
                }
                .padding(.horizontal, Theme.sidePadding)
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: wide ? S(40) : S(46)) {
                        ForEach(cards) { card in
                            NavigationLink(value: card.route) {
                                if wide { WideCell(card: card) } else { PosterCell(card: card) }
                            }
                            .buttonStyle(QuietButtonStyle())
                        }
                    }
                    .padding(.vertical, S(30))  // room for the focused card to lift
                    .padding(.horizontal, Theme.sidePadding)
                }
                .tvFocusSection()
            }
        }
    }
}

/// A grid of posters (search results, a person's films, a genre).
struct PosterGrid: View {
    let cards: [Card]
    private let columns = Device.isTV
        ? Array(repeating: GridItem(.fixed(250), spacing: 46, alignment: .top), count: 6)
        : [GridItem(.adaptive(minimum: S(250)), spacing: S(46), alignment: .top)]

    var body: some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: S(60)) {
            ForEach(cards) { card in
                NavigationLink(value: card.route) { PosterCell(card: card) }
                    .buttonStyle(QuietButtonStyle())
            }
        }
        .tvFocusSection()
    }
}

/// Loading, error and empty states in one place.
struct LoadState: View {
    let loading: Bool
    let error: String?
    var empty: String? = nil
    var retry: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: S(26)) {
            if loading {
                ProgressView()
            } else if let error {
                Image(systemName: "wifi.exclamationmark").font(.system(size: F(80))).foregroundStyle(Theme.dim)
                Text(error).foregroundStyle(Theme.dim).multilineTextAlignment(.center).frame(maxWidth: W(1200))
                if let retry { Button("Try again", action: retry) }
            } else if let empty {
                Text(empty).foregroundStyle(Theme.dim)
            }
        }
        .frame(maxWidth: .infinity, minHeight: S(300))
    }
}

/// The page background used under every screen.
struct Backdrop: View {
    var body: some View {
        ZStack(alignment: .topTrailing) {
            Theme.background
            // The icon's ray fan, faint and already blurred (art/make_rays.py): a picture, because a live blur slowed
            // every page on the screen check's simulators and would cost the Apple TV HD the same.
            Image("Rays").resizable().frame(width: W(940), height: S(640)).offset(y: S(-170))
                .allowsHitTesting(false).accessibilityHidden(true)
        }
        .ignoresSafeArea()
    }
}

/// The glassy highlight across a focused poster or card (tvOS 26 gives focused artwork the same sheen).
struct FocusSheen: View {
    let focused: Bool
    let radius: CGFloat

    var body: some View {
        LinearGradient(stops: [.init(color: .white.opacity(0.32), location: 0), .init(color: .white.opacity(0.08), location: 0.24),
                               .init(color: .clear, location: 0.42)],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .opacity(focused ? 1 : 0)
            .allowsHitTesting(false)
    }
}

/// Blurred art behind a title or person page (kept in an overlay so its aspect-fill size never stretches the layout).
struct BlurredArt: View {
    let raw: String?

    var body: some View {
        Color.black
            .overlay { Artwork(raw: raw, width: 780).blur(radius: S(60)).opacity(0.45) }
            .clipped()
            .ignoresSafeArea()
        LinearGradient(colors: [.black.opacity(0.2), .black.opacity(0.88)], startPoint: .top, endPoint: .bottom)
            .ignoresSafeArea()
    }
}

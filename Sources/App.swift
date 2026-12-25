import AVFoundation
import SwiftUI

#if os(iOS)
/// Hands iOS's "your background downloads finished" wake-up to the offline store (offline copies keep downloading
/// with the phone locked or the app closed).
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        HealthAlerts.register()  // the PC watchdog's alerts as notifications (background app refresh)
        if !CommandLine.arguments.contains("-rtxAddress") { HealthAlerts.askPermission() }  // not in the screen check
        HealthAlerts.schedule()
        return true
    }

    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        MainActor.assumeIsolated { OfflineStore.shared.backgroundDone = completionHandler }
    }
}
#endif

@main
struct HolyArrsTVApp: App {
    #if os(iOS)
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    #endif

    init() {
        #if os(iOS)
        // Playback, not ambient: sound with the ring switch off, AirPlay to an Apple TV, and a cast that keeps going
        // when the phone locks (UIBackgroundModes audio).
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        #endif
    }

    @StateObject private var api = HolyArrs()
    @StateObject private var rtx = RTXServer()
    @StateObject private var sportarr = Sportarr()

    var body: some Scene {
        WindowGroup {
            TextSizeRoot()
                .environmentObject(api)
                .environmentObject(rtx)
                .environmentObject(sportarr)
                .preferredColorScheme(.dark)
                .tint(Theme.accent)
                .foregroundStyle(Theme.cream)
                .readableButtons()
        }
    }
}

/// Redraws everything when the iPhone's Text Size changes, so F() sizes follow it (Release 4).
struct TextSizeRoot: View {
    @Environment(\.dynamicTypeSize) private var size
    var body: some View {
        #if os(iOS)
        RootView().id(size)
        #else
        RootView()
        #endif
    }
}

/// iPhone keeps five destinations. PC requests stay under Home and local copies get their own tab.
struct RootView: View {
    @EnvironmentObject private var api: HolyArrs
    @EnvironmentObject private var rtx: RTXServer
    @EnvironmentObject private var sportarr: Sportarr
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("tab") private var tab = "home"
    @AppStorage("phoneLibrary") private var librarySection = "movies"
    @AppStorage("downloadsPage") private var downloadsPage = "downloads"
    /// iPhone: Settings open on Home's stack (it was a tab).
    @AppStorage("homeSettings") private var homeSettings = false
    /// A Top Shelf card (afterglow://play or afterglow://od): straight into the player (Release 4).
    @State private var linkedFilm: PlayRequest?
    @State private var linkedOD: LiveRequest?

    /// afterglow://play?id=<film or episode>&t=&d=&title=[&label=], afterglow://od?kind=&id=&ext=&t=&d=&title=
    static func request(_ url: URL) -> (film: PlayRequest?, od: LiveRequest?) {
        guard url.scheme == "afterglow", let c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return (nil, nil) }
        var q: [String: String] = [:]
        for i in c.queryItems ?? [] { q[i.name] = i.value }
        let t = Double(q["t"] ?? "") ?? 0, d = Double(q["d"] ?? "") ?? 0
        let title = q["title"] ?? ""
        switch url.host {
        case "play":
            guard let id = q["id"], !id.isEmpty else { return (nil, nil) }
            let film = RTXFilm(JSON.object(["id": .string(id), "title": .string(title), "duration_s": .number(d)]))
            return (PlayRequest(label: q["label"] ?? title, film: film, seconds: t), nil)
        case "od":
            guard let kind = q["kind"], let id = q["id"], ["movie", "episode"].contains(kind) else { return (nil, nil) }
            return (nil, LiveRequest(stream: id, title: title, vod: VODRef(kind: kind, id: id, ext: q["ext"] ?? "mp4", start: t,
                                                                         duration: d > 0 ? d : nil)))
        default:
            return (nil, nil)
        }
    }

    /// iPhone away from home (HolyArrs and the PC both silent) with films downloaded: their list, not the tabs.
    private var awayWithDownloads: Bool {
        !Device.isTV && api.unreachable && rtx.reachable != true && !OfflineStore.shared.items.isEmpty
    }

    /// Where a saved tab from an older layout lives now. Read through this (not only rewritten once at launch) so a
    /// value that can't be rewritten, such as one passed at launch, still opens the right tab.
    static func current(_ saved: String) -> String {
        switch saved {
        case "explore": return "home"
        case "requests", "calendar", "downloads": return "home"  // opened from Home (Release 6)
        case "settings" where !Device.isTV: return "home"
        case "search" where !Device.isTV: return "home"
        default: return saved
        }
    }

    /// The saved tab if this launch shows it, else Home: Live and Sports are only there when the PC has live TV (or
    /// Sportarr is on), and a saved Live with no Live tab selected nothing at all, an empty screen (audit 2026-11-25).
    private func shown(_ t: String) -> String {
        switch t {
        case "tv": return rtx.liveTV ? t : "home"
        case "sports": return sportarr.enabled || rtx.liveTV ? t : "home"
        case "search", "settings": return Device.isTV ? t : "home"
        case "shows", "movies": return Device.isTV ? t : "library"
        case "library", "phoneDownloads": return Device.isTV ? "home" : t
        case "home": return t
        default: return "home"
        }
    }

    var body: some View {
        ZStack {
            Backdrop()
            if api.checking && api.me == nil {
                ProgressView()
            } else if api.me != nil, !awayWithDownloads {
                TabView(selection: Binding(get: { shown(RootView.current(tab)) }, set: { tab = $0 })) {
                    Tab("Home", systemImage: "house", value: "home") { Stack { HomeView() } }
                    if rtx.liveTV {
                        Tab("Live", systemImage: "dot.radiowaves.left.and.right", value: "tv") { Stack { TVView() } }
                    }
                    #if os(iOS)
                    Tab("Library", systemImage: "books.vertical", value: "library") { Stack { PhoneLibrary() } }
                    #else
                    Tab("TV Shows", systemImage: "tv", value: "shows") { Stack { LibraryKindView(kind: .show) } }
                    Tab("Movies", systemImage: "film", value: "movies") { Stack { LibraryKindView(kind: .movie) } }
                    #endif
                    if sportarr.enabled || rtx.liveTV {
                        Tab("Sports", systemImage: "sportscourt", value: "sports") { Stack { SportsView() } }
                    }
                    #if os(iOS)
                    Tab("Downloads", systemImage: "arrow.down.circle", value: "phoneDownloads") { Stack { PhoneDownloads() } }
                    #endif
                    if Device.isTV {
                        Tab(value: "search", role: .search) { Stack { SearchView() } } label: {
                            Image(systemName: "magnifyingglass").accessibilityLabel("Search")
                        }
                        Tab(value: "settings") { Stack { SettingsView() } } label: {
                            Image(systemName: "gearshape").accessibilityLabel("Settings")
                        }
                    }
                }
            } else if api.unreachable, !Device.isTV, !OfflineStore.shared.items.isEmpty {
                #if os(iOS)
                NavigationStack { OfflineView(offlineBanner: true) { Task { await api.restore() } } }
                #endif
            } else {
                SignInView()
            }
        }
        .onOpenURL { url in
            let r = RootView.request(url)
            tab = "home"
            if let f = r.film { linkedFilm = f } else if let o = r.od { linkedOD = o }
        }
        .fullScreenCover(item: $linkedFilm) { req in
            PlayerScreen(request: req).onDisappear { Task { await rtx.syncPositions() } }
        }
        .fullScreenCover(item: $linkedOD) { req in
            LivePlayerScreen(request: req).onDisappear { Task { await rtx.syncPositions() } }
        }
        .onChange(of: tab, initial: true) { _, value in
            if !Device.isTV && ["movies", "shows"].contains(value) {
                librarySection = value
                tab = "library"
            }
        }
        .onAppear {
            // Saved places from older layouts. Explore is on Home now. Requests was a tab (showing the page kept in
            // "requestsPage"), and before that Calendar and Downloads were tabs: each opens its page inside Downloads.
            // A saved "downloads" needs nothing: it is the Downloads tab, which opens on the downloads list.
            // On iPhone Settings was a tab: it opens on Home's stack.
            switch tab {
            case "requests":
                downloadsPage = UserDefaults.standard.string(forKey: "requestsPage") ?? "requests"
            case "calendar":
                downloadsPage = "calendar"
            case "settings" where !Device.isTV:
                homeSettings = true
            default:
                break
            }
            // iPhone (Release 6): Search and Downloads (with Requests and Calendar) are buttons on Home.
            if ["downloads", "requests", "calendar"].contains(tab) || (tab == "search" && !Device.isTV) {
                UserDefaults.standard.set(tab == "search" ? "search" : "downloads", forKey: "homeOpen")
            }
            tab = RootView.current(tab)
        }
        .task(id: api.address) {
            // The PC at a new home address (the router moved it): find it before anything else.
            if await PCFinder.relocate(rtx: rtx, api: api, sportarr: sportarr) { return }  // this task restarts
            await Away.shared.check(home: rtx.homeBase)  // home or away first, so sign-in goes to the right address
            await api.restore()
            // HolyArrs not answering (the PC restarting, or at a new address): ask again every minute until it does.
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 60_000_000_000)
                if api.unreachable {
                    if await PCFinder.relocate(rtx: rtx, api: api, sportarr: sportarr) { return }
                    await api.restore()
                }
            }
        }
        .task(id: rtx.address) {
            // The PC's film list changes as downloads land: read it again every few minutes while the app is open.
            await rtx.refresh()
            #if os(iOS)
            await OfflineStore.shared.resumeWanted(rtx: rtx.error == nil ? rtx.base : nil)  // downloads asked for earlier carry on
            OfflineStore.shared.sweep()  // episodes finished a day ago leave this iPhone
            #endif
            while !Task.isCancelled {
                #if os(iOS)
                await MovieRequests.shared.resolve(api: api, rtx: rtx)
                #endif
                try? await Task.sleep(nanoseconds: 180_000_000_000)
                await rtx.refreshIfStale()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                Task {
                    let wasAway = Away.shared.active
                    if await PCFinder.relocate(rtx: rtx, api: api, sportarr: sportarr) { return }  // tasks restart
                    await Away.shared.check(home: rtx.homeBase)  // left home or came back while the app slept
                    if api.unreachable || wasAway != Away.shared.active { await api.restore() }
                    await rtx.refreshIfStale(maxAge: 30)
                    await PCHealth.shared.refresh(base: rtx.base)
                    await UpgradeAsks.shared.refresh(base: rtx.base)  // upgrades waiting for Luke's OK, and the free space
                    await ClashAsks.shared.refresh(base: rtx.base)  // games that overlap and need his pick
                    await AutoDelete.run(rtx: rtx, api: api)
                    #if os(iOS)
                    await OfflineStore.shared.resumeWanted(rtx: rtx.error == nil ? rtx.base : nil)
                    OfflineStore.shared.sweep()
                    await MovieRequests.shared.resolve(api: api, rtx: rtx)
                    #endif
                }
            }
            #if os(iOS)
            if phase == .background { HealthAlerts.schedule() }
            #endif
        }
        .task(id: rtx.address) {
            // The PC watchdog's report for Home and Settings, every 5 minutes while the app is open.
            await Away.shared.check(home: rtx.homeBase)  // which address answers, before anything is asked of it
            while !Task.isCancelled {
                await PCHealth.shared.refresh(base: rtx.base)
                await UpgradeAsks.shared.refresh(base: rtx.base)  // upgrades waiting for Luke's OK, and the free space
                await ClashAsks.shared.refresh(base: rtx.base)  // games that overlap and need his pick
                try? await Task.sleep(nanoseconds: 300_000_000_000)
            }
        }
        .task(id: "\(sportarr.address)|\(sportarr.enabled)") { await sportarr.connect() }
        .task(id: "\(rtx.address)|\(api.me?.name ?? "")") {
            // Watched episodes due for the day-after delete (AutoDelete): once signed in, then every 30 minutes.
            guard api.me != nil else { return }
            while !Task.isCancelled {
                await AutoDelete.run(rtx: rtx, api: api)
                try? await Task.sleep(nanoseconds: 1_800_000_000_000)
            }
        }
    }
}

/// Pages Home opens itself: Search (iPhone top bar, Hero) and Downloads (shortcut, top bar, a saved tab). Pushed by
/// value like every page they open. With navigationDestination(isPresented:), opening a result by value rebuilt the
/// page empty and the result never opened (Search -> a person, Screen check run 46271331970; Requests -> a poster had
/// the same mix). Settings stays on isPresented: it opens no pages by value, and stays open across text-size redraws.
enum HomePage: Hashable { case search, downloads }

struct OpenHomePage {
    var open: (HomePage) -> Void = { _ in }
    func callAsFunction(_ page: HomePage) { open(page) }
}

private struct OpenHomePageKey: EnvironmentKey { static let defaultValue = OpenHomePage() }

extension EnvironmentValues {
    var openHomePage: OpenHomePage {
        get { self[OpenHomePageKey.self] }
        set { self[OpenHomePageKey.self] = newValue }
    }
}

private struct HomePageView: View {
    let page: HomePage
    @EnvironmentObject private var api: HolyArrs

    var body: some View {
        switch page {
        case .search: SearchView()
        case .downloads: RequestsHub(canManage: api.me?.canManage ?? false)
        }
    }
}

/// Each tab keeps its own navigation, with every kind of page it can open.
struct Stack<Content: View>: View {
    @ViewBuilder let content: Content
    @State private var path = NavigationPath()

    var body: some View {
        NavigationStack(path: $path) {
            ZStack {
                Backdrop()
                content
            }
            .navigationDestination(for: Route.self) { route in
                switch route {
                case let .title(ref):
                    if ref.kind == .artist { ArtistView(ref: ref) } else { TitlePage(ref: ref) }
                case let .person(id, name):
                    PersonView(id: id, name: name)
                case let .genre(type, id, name):
                    GenreView(type: type, genre: id, name: name)
                case let .pcFilm(id):
                    PCFilmPage(id: id)
                }
            }
            .navigationDestination(for: ODRoute.self) { route in route.page }  // On Demand pages, from TV or Search
            .navigationDestination(for: HomePage.self) { HomePageView(page: $0) }
        }
        // Only from Home's root (an empty path): a double tap, or Hero's Find plus the top bar, opened two Search
        // pages one on the other (audit 2026-11-29). Home is the only page that opens these.
        .environment(\.openHomePage, OpenHomePage { if path.isEmpty { path.append($0) } })
    }
}

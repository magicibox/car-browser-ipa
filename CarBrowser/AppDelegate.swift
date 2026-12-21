import UIKit
import CarPlay
import SwiftUI
import WebKit
import AVKit
import AVFoundation
import MapKit
import CoreLocation

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
    ) -> Bool { true }

    func application(
        _ application: UIApplication,
        configurationForConnecting connectingSceneSession: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        if connectingSceneSession.role == .carTemplateApplication {
            let config = UISceneConfiguration(name: "CarPlay", sessionRole: connectingSceneSession.role)
            config.sceneClass = CPTemplateApplicationScene.self
            config.delegateClass = CarPlaySceneDelegate.self
            return config
        }
        let config = UISceneConfiguration(name: "Phone", sessionRole: connectingSceneSession.role)
        config.delegateClass = PhoneSceneDelegate.self
        return config
    }
}

enum PageStore {
    static let defaultURL = "https://magicibox.netlify.app"
    static var urlString: String {
        get { UserDefaults.standard.string(forKey: "pageURL") ?? defaultURL }
        set { UserDefaults.standard.set(newValue, forKey: "pageURL") }
    }
}

struct FavoriteSite: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var urlString: String
}

enum FavoritesStore {
    static let defaults: [FavoriteSite] = [
        FavoriteSite(name: "Magicibox", urlString: "https://magicibox.netlify.app"),
        FavoriteSite(name: "YouTube", urlString: "https://www.youtube.com")
    ]
    static var sites: [FavoriteSite] {
        get {
            guard let data = UserDefaults.standard.data(forKey: "favoriteSites"),
                  let decoded = try? JSONDecoder().decode([FavoriteSite].self, from: data),
                  !decoded.isEmpty else { return defaults }
            var sites = decoded
            if !sites.contains(where: { $0.urlString.contains("youtube.com") }) {
                sites.append(FavoriteSite(name: "YouTube", urlString: "https://www.youtube.com"))
            }
            return sites
            return decoded
        }
        set {
            if let data = try? JSONEncoder().encode(newValue) {
                UserDefaults.standard.set(data, forKey: "favoriteSites")
            }
        }
    }
}

/// WKWebView configured for inline autoplay, with injected script that
/// starts <video> elements and taps common play buttons automatically.
func makeAutoplayWebView() -> WKWebView {
    let config = WKWebViewConfiguration()
    config.allowsInlineMediaPlayback = true
    config.mediaTypesRequiringUserActionForPlayback = []
    let script = """
    (function() {
      function tryPlay() {
        document.querySelectorAll('video').forEach(function(v) {
          v.setAttribute('playsinline', '');
          if (v.paused) { var p = v.play(); if (p) p.catch(function(){}); }
        });
        document.querySelectorAll(
          '.vjs-big-play-button, .jw-icon-display, .plyr__control--overlaid, ' +
          '[class*="play-button"], [class*="PlayButton"], button[aria-label*="Play"], ' +
          'button[aria-label*="تشغيل"]'
        ).forEach(function(b) { try { b.click(); } catch(e) {} });
      }
      tryPlay();
      new MutationObserver(tryPlay).observe(document.documentElement,
        { childList: true, subtree: true });
      setInterval(tryPlay, 2000);
    })();
    """
    config.userContentController.addUserScript(
        WKUserScript(source: script, injectionTime: .atDocumentEnd, forMainFrameOnly: false)
    )
    config.websiteDataStore = .default() // persistent cookies: YouTube sign-in stays
    let webView = WKWebView(frame: .zero, configuration: config)
    webView.customUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"
    webView.scrollView.contentInsetAdjustmentBehavior = .never
    return webView
}

final class BrowserViewController: UIViewController {
    static weak var shared: BrowserViewController?
    private let webView = makeAutoplayWebView()
    private var player: AVPlayer?
    private var playerLayer: AVPlayerLayer?

    private let cursorView: UIView = {
        let cursor = UIView()
        cursor.backgroundColor = .systemYellow
        cursor.layer.cornerRadius = 14
        cursor.layer.borderWidth = 2
        cursor.layer.borderColor = UIColor.black.cgColor
        cursor.isUserInteractionEnabled = false
        return cursor
    }()
    private var cursorPoint = CGPoint(x: 400, y: 250)
    var splitMode = false
    private var splitWithMap = false
    private lazy var mapView: MKMapView = {
        let map = MKMapView()
        map.showsUserLocation = true
        map.isHidden = true
        return map
    }()
    private let locationManager = CLLocationManager()
    var onLibrary: (() -> Void)?
    var onBack: (() -> Void)?
    var onSplit: (() -> Void)?
    var onWebsites: (() -> Void)?

    override func viewDidLoad() {
        super.viewDidLoad()
        BrowserViewController.shared = self
        view.backgroundColor = .black
        view.addSubview(webView)
        webView.isUserInteractionEnabled = true
        webView.scrollView.isScrollEnabled = true
        webView.scrollView.delaysContentTouches = false
        webView.scrollView.canCancelContentTouches = false
        locationManager.requestWhenInUseAuthorization()
        addSideButtons()
        loadPage()
    }

    private func addSideButtons() {
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 18
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -14),
            stack.centerYAnchor.constraint(equalTo: view.centerYAnchor)
        ])
        func button(_ symbol: String, _ action: Selector) {
            let button = UIButton(type: .system)
            button.setImage(UIImage(systemName: symbol,
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 26)), for: .normal)
            button.tintColor = .systemCyan
            button.backgroundColor = UIColor.black.withAlphaComponent(0.45)
            button.layer.cornerRadius = 24
            button.widthAnchor.constraint(equalToConstant: 48).isActive = true
            button.heightAnchor.constraint(equalToConstant: 48).isActive = true
            button.addTarget(self, action: action, for: .touchUpInside)
            stack.addArrangedSubview(button)
        }
        button("tv", #selector(libraryTapped))
        button("chevron.backward", #selector(backTapped))
        button("rectangle.split.2x1", #selector(splitTapped))
        button("globe", #selector(websitesTapped))
    }

    @objc private func libraryTapped() { onLibrary?() }
    @objc private func backTapped() { onBack?() }
    @objc private func splitTapped() { onSplit?() }
    @objc private func websitesTapped() { onWebsites?() }

    /// Split screen cycles: off -> website -> native map -> off.
    /// IPTV stays on the left 60%.
    func toggleSplit() {
        if !splitMode {
            splitMode = true
            splitWithMap = false
        } else if !splitWithMap {
            splitWithMap = true
        } else {
            splitMode = false
            splitWithMap = false
        }
        webView.isHidden = splitMode && splitWithMap
        mapView.isHidden = !(splitMode && splitWithMap)
        player?.play()
        if splitMode && splitWithMap {
            if mapView.superview == nil { view.addSubview(mapView) }
            view.bringSubviewToFront(mapView)
        }
        if splitMode && splitWithMap, let location = locationManager.location {
            mapView.setRegion(MKCoordinateRegion(
                center: location.coordinate,
                latitudinalMeters: 2000, longitudinalMeters: 2000), animated: false)
        }
        view.setNeedsLayout()
    }

    func moveCursor(dx: CGFloat, dy: CGFloat) {
        if cursorView.superview == nil { view.addSubview(cursorView) }
        cursorPoint.x = min(max(cursorPoint.x + dx, 10), view.bounds.width - 10)
        cursorPoint.y = min(max(cursorPoint.y + dy, 10), view.bounds.height - 10)
        cursorView.frame = CGRect(x: cursorPoint.x - 14, y: cursorPoint.y - 14,
                                  width: 28, height: 28)
        view.bringSubviewToFront(cursorView)
    }

    /// Click whatever web element is under the cursor.
    func clickCursor() {
        let local = webView.convert(cursorPoint, from: view)
        let js = """
        (function(){var sx=window.innerWidth/\(max(webView.bounds.width,1));
        var sy=window.innerHeight/\(max(webView.bounds.height,1));
        var el=document.elementFromPoint(\(local.x)*sx,\(local.y)*sy);
        if(!el) return 'none';
        var target=el.closest('a,button,video,[role=button]')||el;
        if(target.tagName==='VIDEO'){target.paused?target.play():target.pause();return 'video';}
        target.click(); return target.tagName;})()
        """
        webView.evaluateJavaScript(js, completionHandler: nil)
    }

    private var fillMode = false

    /// Toggles between centered video and fill-screen (scaled up).
    func toggleFill() {
        fillMode.toggle()
        UIView.animate(withDuration: 0.3) {
            self.webView.transform = self.fillMode
                ? CGAffineTransform(scaleX: 1.18, y: 1.18)
                    .translatedBy(x: 0, y: 18)
                : CGAffineTransform(translationX: 0, y: 26)
        }
        if let layer = playerLayer {
            layer.videoGravity = fillMode ? .resizeAspectFill : .resizeAspect
        }
    }

    func reloadPage() {
        stopStream()
        webView.isHidden = false
        loadPage()
    }

    func openSite(_ site: FavoriteSite) {
        stopStream()
        webView.isHidden = false
        PageStore.urlString = site.urlString
        loadPage()
    }

    func loadPage() {
        if let url = URL(string: PageStore.urlString) {
            webView.load(URLRequest(url: url))
        }
    }

    func playStream(_ channel: IPTVChannel) {
        guard let url = URL(string: channel.urlString) else { return }
        stopStream()
        if !splitMode {
            // Silence the website completely so its audio does not continue
            // under the IPTV channel.
            webView.evaluateJavaScript(
                "document.querySelectorAll('video,audio').forEach(function(m){m.pause();m.muted=true;m.removeAttribute('src');m.load();});",
                completionHandler: nil)
            webView.stopLoading()
            webView.loadHTMLString("", baseURL: nil)
            webView.isHidden = true
        }
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
        let player = AVPlayer(url: url)
        let layer = AVPlayerLayer(player: player)
        layer.videoGravity = fillMode ? .resizeAspectFill : .resizeAspect
        view.layer.addSublayer(layer)
        view.setNeedsLayout()
        self.player = player
        self.playerLayer = layer
        player.play()
    }

    func togglePlayPause() {
        guard let player else { return }
        if player.rate > 0 { player.pause() } else { player.play() }
    }

    private func stopStream() {
        player?.pause()
        player = nil
        playerLayer?.removeFromSuperlayer()
        playerLayer = nil
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if splitMode {
            let splitX = view.bounds.width * 0.6
            playerLayer?.frame = CGRect(x: 0, y: 0, width: splitX,
                                        height: view.bounds.height)
            webView.frame = CGRect(x: splitX, y: 0,
                                   width: view.bounds.width - splitX,
                                   height: view.bounds.height)
            mapView.frame = webView.frame
        } else {
            playerLayer?.frame = view.bounds
            webView.frame = view.bounds
        }
        cursorView.frame = CGRect(x: cursorPoint.x - 14, y: cursorPoint.y - 14,
                                  width: 28, height: 28)
    }
}

@objc(PhoneSceneDelegate)
final class PhoneSceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(
        _ scene: UIScene,
        willConnectTo session: UISceneSession,
        options connectionOptions: UIScene.ConnectionOptions
    ) {
        guard let windowScene = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene: windowScene)
        window.rootViewController = UIHostingController(rootView: TabView {
            SettingsView()
                .tabItem { Label("Websites", systemImage: "globe") }
            NavigationView { IPTVSettingsView() }
                .tabItem { Label("IPTV", systemImage: "tv") }
            YouTubeSignInView()
                .tabItem { Label("YouTube", systemImage: "play.rectangle.fill") }
            TrackpadView()
                .tabItem { Label("Trackpad", systemImage: "hand.point.up.left.fill") }
        })
        window.makeKeyAndVisible()
        self.window = window
    }
}

struct SettingsView: View {
    @State private var sites = FavoritesStore.sites
    @State private var newName = ""
    @State private var newURL = ""

    var body: some View {
        NavigationView {
            Form {
                Section("Websites") {
                    ForEach(sites) { site in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(site.name)
                                Text(site.urlString)
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                            Spacer()
                            if PageStore.urlString == site.urlString {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundColor(.green)
                            }
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { PageStore.urlString = site.urlString }
                    }
                    .onDelete { offsets in
                        sites.remove(atOffsets: offsets)
                        FavoritesStore.sites = sites
                    }
                }
                Section("Add Website") {
                    TextField("Name", text: $newName)
                    TextField("https://…", text: $newURL)
                        .keyboardType(.URL)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                    Button("Add") {
                        let url = newURL.trimmingCharacters(in: .whitespaces)
                        guard !url.isEmpty else { return }
                        sites.append(FavoriteSite(
                            name: newName.isEmpty ? url : newName,
                            urlString: url.hasPrefix("http") ? url : "https://" + url
                        ))
                        FavoritesStore.sites = sites
                        newName = ""
                        newURL = ""
                    }
                }
                Section {
                    Text("Websites appear as buttons on the car screen. Swipe a website left to delete it.")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
            }
            .navigationTitle("CarBrowser")
        }
    }
}

@objc(CarPlaySceneDelegate)
final class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate,
                                  CPMapTemplateDelegate {
    private var interfaceController: CPInterfaceController?
    private var carWindow: CPWindow?
    private var browserViewController: BrowserViewController?
    private var cachedLibrary: IPTVLibrary?
    private var currentItems: [IPTVChannel] = []
    private var currentIndex = 0
    private var lastGroupTitle = ""
    private var lastGroupItems: [IPTVChannel] = []
    private var mapTemplate: CPMapTemplate?
    private var cursorMode = false
    private var lastSectionTitle = ""
    private var lastSectionItems: [IPTVChannel] = []

    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didConnect interfaceController: CPInterfaceController,
        to window: CPWindow
    ) {
        self.interfaceController = interfaceController
        self.carWindow = window
        let browser = BrowserViewController()
        browserViewController = browser
        window.rootViewController = browser
        window.isHidden = false

        // No map template: it intercepts touches. The window itself
        // receives direct touches like other CarPlay browser apps, and
        // lists are pushed only when Library/Websites is tapped.
        browser.onLibrary = { [weak self] in self?.showChannels() }
        browser.onBack = { [weak self] in self?.backToLastGroup() }
        browser.onSplit = { [weak browser] in browser?.toggleSplit() }
        browser.onWebsites = { [weak self] in self?.showWebsites() }
    }

    private func makeMapButton(systemName: String,
                               action: @escaping () -> Void) -> CPMapButton {
        let button = CPMapButton { _ in
            Task { @MainActor in action() }
        }
        button.image = UIImage(systemName: systemName)
        return button
    }

    /// Back from a playing channel to the group list it came from.
    private func backToLastGroup() {
        guard !lastGroupItems.isEmpty, let cachedLibrary else {
            showChannels()
            return
        }
        // Rebuild the full stack so native Back walks:
        // group items -> section groups -> Library -> video.
        let library = cachedLibrary
        func libraryItem(_ title: String, _ detail: String,
                         _ items: [IPTVChannel]) -> CPListItem {
            let item = CPListItem(text: title, detailText: detail)
            item.handler = { [weak self] _, completion in
                self?.lastSectionTitle = title
                self?.lastSectionItems = items
                self?.showGroups(title: title, items: items)
                completion()
            }
            return item
        }
        let libraryList = CPListTemplate(title: "Library", sections: [CPListSection(items: [
            libraryItem("Live TV", "\(library.live.count) channels", library.live),
            libraryItem("Movies", "\(library.movies.count) movies", library.movies),
            libraryItem("Series", "\(library.series.count) series", library.series)
        ])])
        let groupsList = CPListTemplate(
            title: lastSectionTitle,
            sections: groupSections(title: lastSectionTitle, items: lastSectionItems, page: 0))
        let itemsList = CPListTemplate(
            title: lastGroupTitle,
            sections: itemSections(title: lastGroupTitle, items: lastGroupItems, page: 0))
        interfaceController?.pushTemplate(libraryList, animated: false) { [weak self] _, _ in
            self?.interfaceController?.pushTemplate(groupsList, animated: false) { _, _ in
                self?.interfaceController?.pushTemplate(itemsList, animated: true) { _, _ in }
            }
        }
    }

    // Dragging on the car screen moves the web cursor (trackpad style).
    func mapTemplate(_ mapTemplate: CPMapTemplate,
                     panWith direction: CPMapTemplate.PanDirection) {
        let step: CGFloat = 60
        var dx: CGFloat = 0, dy: CGFloat = 0
        if direction.contains(.left) { dx -= step }
        if direction.contains(.right) { dx += step }
        if direction.contains(.up) { dy -= step }
        if direction.contains(.down) { dy += step }
        browserViewController?.moveCursor(dx: dx, dy: dy)
    }

    func mapTemplateDidBeginPanGesture(_ mapTemplate: CPMapTemplate) {}
    func mapTemplateDidEndPanGesture(_ mapTemplate: CPMapTemplate,
                                     withVelocity velocity: CGPoint) {}

    /// Cursor mode: side buttons become arrows so the page stays visible.
    private func enterCursorMode() {
        cursorMode = true
        let step: CGFloat = 80
        mapTemplate?.mapButtons = [
            makeMapButton(systemName: "arrow.up") {
                [weak self] in self?.browserViewController?.moveCursor(dx: 0, dy: -step)
            },
            makeMapButton(systemName: "arrow.down") {
                [weak self] in self?.browserViewController?.moveCursor(dx: 0, dy: step)
            },
            makeMapButton(systemName: "arrow.left") {
                [weak self] in self?.browserViewController?.moveCursor(dx: -step, dy: 0)
            },
            makeMapButton(systemName: "arrow.right") {
                [weak self] in self?.browserViewController?.moveCursor(dx: step, dy: 0)
            }
        ]
        func barButton(_ systemName: String,
                       action: @escaping () -> Void) -> CPBarButton {
            let button = CPBarButton(type: .image) { _ in
                Task { @MainActor in action() }
            }
            button.image = UIImage(systemName: systemName)
            return button
        }
        mapTemplate?.leadingNavigationBarButtons = [
            barButton("hand.tap.fill") {
                [weak self] in self?.browserViewController?.clickCursor()
            }
        ]
        mapTemplate?.trailingNavigationBarButtons = [
            barButton("xmark.circle.fill") { [weak self] in self?.exitCursorMode() }
        ]
    }

    private func exitCursorMode() {
        cursorMode = false
        mapTemplate?.leadingNavigationBarButtons = []
        mapTemplate?.trailingNavigationBarButtons = []
        mapTemplate?.mapButtons = [
            makeMapButton(systemName: "tv") { [weak self] in self?.showChannels() },
            makeMapButton(systemName: "chevron.backward") {
                [weak self] in self?.backToLastGroup()
            },
            makeMapButton(systemName: "rectangle.split.2x1") {
                [weak self] in self?.browserViewController?.toggleSplit()
            },
            makeMapButton(systemName: "cursorarrow.click") {
                [weak self] in self?.enterCursorMode()
            }
        ]
    }

    private func showCursorControls() {
        func control(_ title: String, _ action: @escaping () -> Void) -> CPListItem {
            let item = CPListItem(text: title, detailText: nil)
            item.handler = { _, completion in
                Task { @MainActor in action() }
                completion()
            }
            return item
        }
        let step: CGFloat = 80
        let list = CPListTemplate(title: "Cursor", sections: [CPListSection(items: [
            control("⬆ Up") { [weak self] in self?.browserViewController?.moveCursor(dx: 0, dy: -step) },
            control("⬇ Down") { [weak self] in self?.browserViewController?.moveCursor(dx: 0, dy: step) },
            control("⬅ Left") { [weak self] in self?.browserViewController?.moveCursor(dx: -step, dy: 0) },
            control("➡ Right") { [weak self] in self?.browserViewController?.moveCursor(dx: step, dy: 0) },
            control("👆 Click") { [weak self] in
                self?.browserViewController?.clickCursor()
                self?.interfaceController?.popTemplate(animated: true) { _, _ in }
            },
            control("⏮ Previous channel") { [weak self] in self?.playAdjacent(-1) },
            control("⏭ Next channel") { [weak self] in self?.playAdjacent(1) },
            control("⏸ Pause / Play") { [weak self] in self?.browserViewController?.togglePlayPause() },
            control("🌐 Websites") { [weak self] in self?.showWebsites() },
            control("⛶ Fill screen") { [weak self] in self?.browserViewController?.toggleFill() }
        ])])
        interfaceController?.pushTemplate(list, animated: true) { _, _ in }
    }

    private func playAdjacent(_ offset: Int) {
        guard !currentItems.isEmpty else { return }
        currentIndex = (currentIndex + offset + currentItems.count) % currentItems.count
        browserViewController?.playStream(currentItems[currentIndex])
    }

    private func showChannels() {
        Task { @MainActor in
            let library: IPTVLibrary
            if let cachedLibrary {
                library = cachedLibrary
            } else {
                library = await IPTVLoader.loadLibrary()
                cachedLibrary = library
            }
            func libraryItem(_ title: String, _ detail: String,
                             _ items: [IPTVChannel]) -> CPListItem {
                let item = CPListItem(text: title, detailText: detail)
                item.handler = { [weak self] _, completion in
                    self?.lastSectionTitle = title
                    self?.lastSectionItems = items
                    self?.showGroups(title: title, items: items)
                    completion()
                }
                return item
            }
            var items = [
                libraryItem("Live TV", "\(library.live.count) channels", library.live),
                libraryItem("Movies", "\(library.movies.count) movies", library.movies),
                libraryItem("Series", "\(library.series.count) series", library.series)
            ]
            if library.live.isEmpty && library.movies.isEmpty && library.series.isEmpty
                && !IPTVLoader.lastError.isEmpty {
                items = [CPListItem(text: "No channels yet",
                                    detailText: IPTVLoader.lastError)]
            }
            let list = CPListTemplate(
                title: "Library",
                sections: [CPListSection(items: items)])
            interfaceController?.pushTemplate(list, animated: true) { _, _ in }
        }
    }

    /// Category groups inside Live TV / Movies / Series.
    private func showGroups(title: String, items: [IPTVChannel], page: Int = 0) {
        let list = CPListTemplate(
            title: title,
            sections: groupSections(title: title, items: items, page: page))
        interfaceController?.pushTemplate(list, animated: true) { _, _ in }
    }

    private func groupSections(title: String, items: [IPTVChannel],
                               page: Int) -> [CPListSection] {
        var order: [String] = []
        var grouped: [String: [IPTVChannel]] = [:]
        for item in items {
            let key = item.group.isEmpty ? title : item.group
            if grouped[key] == nil { order.append(key) }
            grouped[key, default: []].append(item)
        }
        let pageSize = 20
        let pageKeys = Array(order.dropFirst(page * pageSize).prefix(pageSize))
        var listItems = pageKeys.map { key -> CPListItem in
            let groupItems = grouped[key] ?? []
            let item = CPListItem(text: key, detailText: "\(groupItems.count) items")
            item.handler = { [weak self] _, completion in
                self?.showItems(title: key, items: groupItems)
                completion()
            }
            return item
        }
        if (page + 1) * pageSize < order.count {
            let next = CPListItem(
                text: "Next page",
                detailText: "\(page * pageSize + 1)–\(min((page + 1) * pageSize, order.count)) / \(order.count)")
            next.handler = { [weak self] _, completion in
                self?.pageGroupsInPlace(title: title, items: items, page: page + 1)
                completion()
            }
            listItems.append(next)
        }
        if page > 0 {
            let previous = CPListItem(text: "Previous page", detailText: nil)
            previous.handler = { [weak self] _, completion in
                self?.pageGroupsInPlace(title: title, items: items, page: page - 1)
                completion()
            }
            listItems.insert(previous, at: 0)
        }
        return [CPListSection(items: listItems)]
    }

    private func showItems(title: String, items: [IPTVChannel], page: Int = 0) {
        let list = CPListTemplate(
            title: title,
            sections: itemSections(title: title, items: items, page: page))
        interfaceController?.pushTemplate(list, animated: true) { _, _ in }
    }

    private func itemSections(title: String, items: [IPTVChannel],
                              page: Int) -> [CPListSection] {
        let pageSize = 20
        var listItems = items.dropFirst(page * pageSize).prefix(pageSize).map { channel -> CPListItem in
            let item = CPListItem(text: channel.name, detailText: nil)
            item.handler = { [weak self] _, completion in
                if channel.kind == "series" {
                    Task { @MainActor in
                        let episodes = await IPTVLoader.loadEpisodes(
                            seriesID: channel.seriesID)
                        self?.showGroups(title: channel.name, items: episodes)
                    }
                } else {
                    self?.lastGroupTitle = title
                    self?.lastGroupItems = items
                    self?.currentItems = items.filter { $0.kind != "series" }
                    self?.currentIndex = self?.currentItems.firstIndex(of: channel) ?? 0
                    self?.browserViewController?.playStream(channel)
                    // Go straight to the video: pop all lists back to the
                    // map screen where prev/next/pause buttons live.
                    self?.interfaceController?.popToRootTemplate(animated: true) { _, _ in }
                }
                completion()
            }
            return item
        }
        if (page + 1) * pageSize < items.count {
            let next = CPListItem(
                text: "Next page",
                detailText: "\(page * pageSize + 1)–\(min((page + 1) * pageSize, items.count)) / \(items.count)")
            next.handler = { [weak self] _, completion in
                self?.pageItemsInPlace(title: title, items: items, page: page + 1)
                completion()
            }
            listItems.append(next)
        }
        if page > 0 {
            let previous = CPListItem(text: "Previous page", detailText: nil)
            previous.handler = { [weak self] _, completion in
                self?.pageItemsInPlace(title: title, items: items, page: page - 1)
                completion()
            }
            listItems.insert(previous, at: 0)
        }
        return [CPListSection(items: listItems)]
    }

    private func pageGroupsInPlace(title: String, items: [IPTVChannel], page: Int) {
        guard let top = interfaceController?.topTemplate as? CPListTemplate else { return }
        top.updateSections(groupSections(title: title, items: items, page: page))
    }

    private func pageItemsInPlace(title: String, items: [IPTVChannel], page: Int) {
        guard let top = interfaceController?.topTemplate as? CPListTemplate else { return }
        top.updateSections(itemSections(title: title, items: items, page: page))
    }

    private func showWebsites() {
        let items = FavoritesStore.sites.map { site in
            let item = CPListItem(text: site.name, detailText: site.urlString)
            item.handler = { [weak self] _, completion in
                self?.browserViewController?.openSite(site)
                self?.interfaceController?.popTemplate(animated: true) { _, _ in }
                completion()
            }
            return item
        }
        let list = CPListTemplate(
            title: "Websites",
            sections: [CPListSection(items: items)])
        interfaceController?.pushTemplate(list, animated: true) { _, _ in }
    }

    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didDisconnectInterfaceController interfaceController: CPInterfaceController,
        from window: CPWindow
    ) {
        self.interfaceController = nil
        self.carWindow = nil
        self.browserViewController = nil
    }
}


// MARK: - IPTV (m3u / m3u8 / Xtream Codes)

struct IPTVChannel: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var urlString: String
    var group: String = ""
    var kind: String = "live" // live | movie | series
    var seriesID: String = ""
}

struct IPTVLibrary {
    var live: [IPTVChannel] = []
    var movies: [IPTVChannel] = []
    var series: [IPTVChannel] = []
}

struct XtreamAccount: Codable, Equatable {
    var server: String = ""
    var username: String = ""
    var password: String = ""
    var isConfigured: Bool { !server.isEmpty && !username.isEmpty && !password.isEmpty }
}

enum IPTVStore {
    static var manualChannels: [IPTVChannel] {
        get {
            guard let data = UserDefaults.standard.data(forKey: "iptvChannels"),
                  let decoded = try? JSONDecoder().decode([IPTVChannel].self, from: data)
            else { return [] }
            return decoded
        }
        set {
            if let data = try? JSONEncoder().encode(newValue) {
                UserDefaults.standard.set(data, forKey: "iptvChannels")
            }
        }
    }
    static var playlistURL: String {
        get { UserDefaults.standard.string(forKey: "iptvPlaylistURL") ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "iptvPlaylistURL") }
    }
    static var xtream: XtreamAccount {
        get {
            guard let data = UserDefaults.standard.data(forKey: "xtreamAccount"),
                  let decoded = try? JSONDecoder().decode(XtreamAccount.self, from: data)
            else { return XtreamAccount() }
            return decoded
        }
        set {
            if let data = try? JSONEncoder().encode(newValue) {
                UserDefaults.standard.set(data, forKey: "xtreamAccount")
            }
        }
    }
}

enum IPTVLoader {
    static var lastError = ""
    /// Loads channels from manual entries, an m3u playlist URL, and
    /// Xtream Codes live streams (whichever are configured).
    static func loadChannels() async -> [IPTVChannel] {
        var channels = IPTVStore.manualChannels
        let playlist = IPTVStore.playlistURL.trimmingCharacters(in: .whitespaces)
        if !playlist.isEmpty, let url = URL(string: playlist),
           let (data, _) = try? await URLSession.shared.data(from: url),
           let text = String(data: data, encoding: .utf8) {
            channels += parseM3U(text)
        }
        let account = IPTVStore.xtream
        if account.isConfigured {
            channels += await loadXtream(account)
        }
        return channels
    }

    static func loadLibrary() async -> IPTVLibrary {
        var library = IPTVLibrary()
        library.live = IPTVStore.manualChannels
        let playlist = IPTVStore.playlistURL.trimmingCharacters(in: .whitespaces)
        if !playlist.isEmpty, let url = URL(string: playlist),
           let (data, _) = try? await URLSession.shared.data(from: url),
           let text = String(data: data, encoding: .utf8) {
            library.live += parseM3U(text)
        }
        let account = IPTVStore.xtream
        if account.isConfigured {
            let xtream = await loadXtreamLibrary(account)
            library.live += xtream.live
            library.movies += xtream.movies
            library.series += xtream.series
        }
        return library
    }

    private static func xtreamBase(_ account: XtreamAccount) -> (server: String, user: String, pass: String) {
        var server = account.server.trimmingCharacters(in: .whitespaces)
        if server.hasSuffix("/") { server.removeLast() }
        if !server.hasPrefix("http") { server = "http://" + server }
        let user = account.username.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? account.username
        let pass = account.password.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? account.password
        return (server, user, pass)
    }

    private static func xtreamJSON(_ account: XtreamAccount, action: String,
                                   extra: String = "") async -> [[String: Any]] {
        let base = xtreamBase(account)
        let api = "\(base.server)/player_api.php?username=\(base.user)&password=\(base.pass)&action=\(action)\(extra)"
        guard let url = URL(string: api),
              let (data, _) = try? await URLSession.shared.data(from: url),
              let array = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
        else { return [] }
        return array
    }

    private static func categoryNames(_ account: XtreamAccount, action: String) async -> [String: String] {
        var names: [String: String] = [:]
        for category in await xtreamJSON(account, action: action) {
            let id = (category["category_id"] as? String)
                ?? (category["category_id"] as? Int).map(String.init) ?? ""
            if let name = category["category_name"] as? String, !id.isEmpty {
                names[id] = name
            }
        }
        return names
    }

    private static func loadXtreamLibrary(_ account: XtreamAccount) async -> IPTVLibrary {
        let base = xtreamBase(account)
        var library = IPTVLibrary()
        async let liveCatsTask = categoryNames(account, action: "get_live_categories")
        async let liveStreamsTask = xtreamJSON(account, action: "get_live_streams")
        async let vodCatsTask = categoryNames(account, action: "get_vod_categories")
        async let vodStreamsTask = xtreamJSON(account, action: "get_vod_streams")
        async let seriesCatsTask = categoryNames(account, action: "get_series_categories")
        async let seriesTask = xtreamJSON(account, action: "get_series")
        let liveCategories = await liveCatsTask
        for stream in await liveStreamsTask {
            guard let name = stream["name"] as? String else { continue }
            let streamID = (stream["stream_id"] as? Int).map(String.init)
                ?? (stream["stream_id"] as? String) ?? ""
            guard !streamID.isEmpty else { continue }
            let categoryID = (stream["category_id"] as? String)
                ?? (stream["category_id"] as? Int).map(String.init) ?? ""
            library.live.append(IPTVChannel(
                name: name,
                urlString: "\(base.server)/live/\(base.user)/\(base.pass)/\(streamID).m3u8",
                group: liveCategories[categoryID] ?? "Live TV"))
        }
        if library.live.isEmpty { lastError = "Xtream login failed or no live channels — check server, username, password" }
        let vodCategories = await vodCatsTask
        for stream in await vodStreamsTask {
            guard let name = stream["name"] as? String else { continue }
            let streamID = (stream["stream_id"] as? Int).map(String.init)
                ?? (stream["stream_id"] as? String) ?? ""
            guard !streamID.isEmpty else { continue }
            let ext = (stream["container_extension"] as? String) ?? "mp4"
            let categoryID = (stream["category_id"] as? String)
                ?? (stream["category_id"] as? Int).map(String.init) ?? ""
            library.movies.append(IPTVChannel(
                name: name,
                urlString: "\(base.server)/movie/\(base.user)/\(base.pass)/\(streamID).\(ext)",
                group: vodCategories[categoryID] ?? "Movies", kind: "movie"))
        }
        let seriesCategories = await seriesCatsTask
        for stream in await seriesTask {
            guard let name = stream["name"] as? String else { continue }
            let seriesID = (stream["series_id"] as? Int).map(String.init)
                ?? (stream["series_id"] as? String) ?? ""
            guard !seriesID.isEmpty else { continue }
            let categoryID = (stream["category_id"] as? String)
                ?? (stream["category_id"] as? Int).map(String.init) ?? ""
            library.series.append(IPTVChannel(
                name: name, urlString: "",
                group: seriesCategories[categoryID] ?? "Series",
                kind: "series", seriesID: seriesID))
        }
        return library
    }

    static func loadEpisodes(seriesID: String) async -> [IPTVChannel] {
        let account = IPTVStore.xtream
        guard account.isConfigured else { return [] }
        let base = xtreamBase(account)
        let api = "\(base.server)/player_api.php?username=\(base.user)&password=\(base.pass)&action=get_series_info&series_id=\(seriesID)"
        guard let url = URL(string: api),
              let (data, _) = try? await URLSession.shared.data(from: url),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let seasons = root["episodes"] as? [String: Any]
        else { return [] }
        var episodes: [IPTVChannel] = []
        for season in seasons.keys.sorted(by: { (Int($0) ?? 0) < (Int($1) ?? 0) }) {
            for episode in (seasons[season] as? [[String: Any]] ?? []) {
                let episodeID = (episode["id"] as? Int).map(String.init)
                    ?? (episode["id"] as? String) ?? ""
                guard !episodeID.isEmpty else { continue }
                let ext = (episode["container_extension"] as? String) ?? "mp4"
                let title = (episode["title"] as? String) ?? "Episode"
                episodes.append(IPTVChannel(
                    name: title,
                    urlString: "\(base.server)/series/\(base.user)/\(base.pass)/\(episodeID).\(ext)",
                    group: "Season \(season)", kind: "movie"))
            }
        }
        return episodes
    }

    static func parseM3U(_ text: String) -> [IPTVChannel] {
        var channels: [IPTVChannel] = []
        var pendingName = ""
        var pendingGroup = ""
        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("#EXTINF") {
                if let comma = line.lastIndex(of: ",") {
                    pendingName = String(line[line.index(after: comma)...])
                        .trimmingCharacters(in: .whitespaces)
                }
                if let range = line.range(of: "group-title=\"") {
                    let rest = line[range.upperBound...]
                    if let end = rest.firstIndex(of: "\"") {
                        pendingGroup = String(rest[..<end])
                    }
                }
            } else if line.hasPrefix("http") {
                channels.append(IPTVChannel(
                    name: pendingName.isEmpty ? line : pendingName,
                    urlString: line,
                    group: pendingGroup
                ))
                pendingName = ""
                pendingGroup = ""
            }
        }
        return channels
    }

    private static func loadXtream(_ account: XtreamAccount) async -> [IPTVChannel] {
        var server = account.server.trimmingCharacters(in: .whitespaces)
        if server.hasSuffix("/") { server.removeLast() }
        if !server.hasPrefix("http") { server = "http://" + server }
        let user = account.username.addingPercentEncoding(
            withAllowedCharacters: .urlQueryAllowed) ?? account.username
        let pass = account.password.addingPercentEncoding(
            withAllowedCharacters: .urlQueryAllowed) ?? account.password
        let api = "\(server)/player_api.php?username=\(user)"
            + "&password=\(pass)&action=get_live_streams"
        guard let url = URL(string: api) else {
            lastError = "Invalid Xtream server URL"
            return []
        }
        do {
            let (data, response) = try await URLSession.shared.data(from: url)
            if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                lastError = "Xtream server replied HTTP \(http.statusCode)"
                return []
            }
            guard let streams = try JSONSerialization.jsonObject(with: data)
                    as? [[String: Any]] else {
                lastError = "Xtream login failed or unexpected reply — check server, username, password"
                return []
            }
            return streams.compactMap { stream in
                guard let name = stream["name"] as? String else { return nil }
                let streamID: String
                if let id = stream["stream_id"] as? Int { streamID = String(id) }
                else if let id = stream["stream_id"] as? String { streamID = id }
                else { return nil }
                return IPTVChannel(
                    name: name,
                    urlString: "\(server)/live/\(user)/\(pass)/\(streamID).m3u8",
                    group: "Xtream"
                )
            }
        } catch {
            lastError = "Xtream connection failed: \(error.localizedDescription)"
            return []
        }
    }
}

struct IPTVSettingsView: View {
    @State private var channels = IPTVStore.manualChannels
    @State private var playlistURL = IPTVStore.playlistURL
    @State private var xtream = IPTVStore.xtream
    @State private var newName = ""
    @State private var newURL = ""
    @State private var status = ""

    var body: some View {
        Form {
            Section("Direct m3u8 Channel") {
                TextField("Channel name", text: $newName)
                TextField("https://…/stream.m3u8", text: $newURL)
                    .keyboardType(.URL)
                    .autocapitalization(.none)
                    .disableAutocorrection(true)
                Button("Add Channel") {
                    let url = newURL.trimmingCharacters(in: .whitespaces)
                    guard !url.isEmpty else { return }
                    channels.append(IPTVChannel(
                        name: newName.isEmpty ? url : newName, urlString: url))
                    IPTVStore.manualChannels = channels
                    newName = ""; newURL = ""
                }
                ForEach(channels) { channel in
                    VStack(alignment: .leading) {
                        Text(channel.name)
                        Text(channel.urlString)
                            .font(.caption).foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                }
                .onDelete { offsets in
                    channels.remove(atOffsets: offsets)
                    IPTVStore.manualChannels = channels
                }
            }
            Section("M3U Playlist URL") {
                TextField("https://…/playlist.m3u", text: $playlistURL)
                    .keyboardType(.URL)
                    .autocapitalization(.none)
                    .disableAutocorrection(true)
                Button("Save Playlist URL") { IPTVStore.playlistURL = playlistURL }
            }
            Section("Xtream Codes") {
                TextField("Server (http://host:port)", text: $xtream.server)
                    .keyboardType(.URL)
                    .autocapitalization(.none)
                    .disableAutocorrection(true)
                TextField("Username", text: $xtream.username)
                    .autocapitalization(.none)
                    .disableAutocorrection(true)
                SecureField("Password", text: $xtream.password)
                Button("Save Xtream Account") { IPTVStore.xtream = xtream }
            }
            Section {
                Button("Test Loading Channels") {
                    status = "Loading…"
                    Task {
                        let loaded = await IPTVLoader.loadChannels()
                        status = loaded.isEmpty && !IPTVLoader.lastError.isEmpty ? IPTVLoader.lastError : "Found \(loaded.count) channels"
                    }
                }
                if !status.isEmpty {
                    Text(status).font(.footnote).foregroundColor(.secondary)
                }
                Text("Channels appear in the Channels list on the car screen; tapping one plays it there.")
                    .font(.footnote).foregroundColor(.secondary)
            }
        }
        .navigationTitle("IPTV")
    }
}


/// YouTube sign-in on the iPhone. Uses the default website data store,
/// so the session is shared with the car screen.
struct YouTubeSignInView: UIViewRepresentable {
    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.allowsInlineMediaPlayback = true
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.customUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"
        webView.load(URLRequest(url: URL(string: "https://www.youtube.com")!))
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}


/// Phone trackpad: drag to move the car-screen cursor, tap to click.
/// This is how Carvia-style apps control web content on CarPlay.
struct TrackpadView: View {
    @State private var lastTranslation: CGSize = .zero

    var body: some View {
        VStack(spacing: 16) {
            Text("Drag to move the cursor on the car screen. Tap to click.")
                .multilineTextAlignment(.center)
                .padding(.horizontal)
            RoundedRectangle(cornerRadius: 24)
                .fill(Color.gray.opacity(0.25))
                .overlay(
                    Image(systemName: "cursorarrow.motionlines")
                        .font(.system(size: 44))
                        .foregroundColor(.secondary))
                .padding()
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            let dx = value.translation.width - lastTranslation.width
                            let dy = value.translation.height - lastTranslation.height
                            lastTranslation = value.translation
                            BrowserViewController.shared?.moveCursor(
                                dx: dx * 1.6, dy: dy * 1.6)
                        }
                        .onEnded { value in
                            let moved = hypot(value.translation.width,
                                              value.translation.height)
                            lastTranslation = .zero
                            if moved < 8 {
                                BrowserViewController.shared?.clickCursor()
                            }
                        })
            Button("Click") {
                BrowserViewController.shared?.clickCursor()
            }
            .buttonStyle(.borderedProminent)
            .padding(.bottom)
        }
    }
}

import UIKit
import CarPlay
import SwiftUI
import WebKit
import AVKit
import AVFoundation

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
        FavoriteSite(name: "Magicibox", urlString: "https://magicibox.netlify.app")
    ]
    static var sites: [FavoriteSite] {
        get {
            guard let data = UserDefaults.standard.data(forKey: "favoriteSites"),
                  let decoded = try? JSONDecoder().decode([FavoriteSite].self, from: data),
                  !decoded.isEmpty else { return defaults }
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
    let webView = WKWebView(frame: .zero, configuration: config)
    webView.scrollView.contentInsetAdjustmentBehavior = .never
    return webView
}

final class BrowserViewController: UIViewController,
    UITableViewDataSource, UITableViewDelegate {
    private let webView = makeAutoplayWebView()
    private let barStack = UIStackView()
    private var channels: [IPTVChannel] = []
    private var channelTable: UITableView?
    private var player: AVPlayer?
    private var playerLayer: AVPlayerLayer?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        webView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(webView)
        NSLayoutConstraint.activate([
            webView.topAnchor.constraint(equalTo: view.topAnchor),
            webView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            webView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])
        setupBar()
        loadPage()
    }

    /// Compact top bar on the car screen: one button per favorite site
    /// plus reload. Taps on the car display reach these directly.
    private func setupBar() {
        barStack.axis = .horizontal
        barStack.spacing = 8
        barStack.translatesAutoresizingMaskIntoConstraints = false
        let barBackground = UIView()
        barBackground.backgroundColor = UIColor.black.withAlphaComponent(0.55)
        barBackground.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(barBackground)
        barBackground.addSubview(barStack)
        NSLayoutConstraint.activate([
            barBackground.topAnchor.constraint(equalTo: view.topAnchor),
            barBackground.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            barBackground.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            barStack.topAnchor.constraint(equalTo: barBackground.topAnchor, constant: 6),
            barStack.bottomAnchor.constraint(equalTo: barBackground.bottomAnchor, constant: -6),
            barStack.leadingAnchor.constraint(equalTo: barBackground.leadingAnchor, constant: 10),
            barStack.trailingAnchor.constraint(lessThanOrEqualTo: barBackground.trailingAnchor, constant: -10)
        ])
        for site in FavoritesStore.sites {
            barStack.addArrangedSubview(makeBarButton(title: site.name) { [weak self] in
                PageStore.urlString = site.urlString
                self?.loadPage()
            })
        }
        barStack.addArrangedSubview(makeBarButton(title: "القنوات") { [weak self] in
            self?.toggleChannelList()
        })
        barStack.addArrangedSubview(makeBarButton(title: "⟳") { [weak self] in
            self?.stopStream()
            self?.webView.reload()
        })
    }

    private func makeBarButton(title: String, action: @escaping () -> Void) -> UIButton {
        var config = UIButton.Configuration.filled()
        config.title = title
        config.baseBackgroundColor = UIColor.white.withAlphaComponent(0.18)
        config.baseForegroundColor = .white
        config.cornerStyle = .capsule
        config.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 14, bottom: 6, trailing: 14)
        let button = UIButton(configuration: config)
        button.addAction(UIAction { _ in action() }, for: .touchUpInside)
        return button
    }

    // MARK: IPTV on car screen

    private func toggleChannelList() {
        if let table = channelTable {
            table.removeFromSuperview()
            channelTable = nil
            return
        }
        let table = UITableView(frame: .zero, style: .plain)
        table.backgroundColor = UIColor.black.withAlphaComponent(0.92)
        table.dataSource = self
        table.delegate = self
        table.register(UITableViewCell.self, forCellReuseIdentifier: "channel")
        table.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(table)
        NSLayoutConstraint.activate([
            table.topAnchor.constraint(equalTo: view.topAnchor, constant: 52),
            table.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            table.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            table.widthAnchor.constraint(equalTo: view.widthAnchor, multiplier: 0.45)
        ])
        channelTable = table
        Task { @MainActor in
            channels = await IPTVLoader.loadChannels()
            table.reloadData()
        }
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        max(channels.count, 1)
    }

    func tableView(_ tableView: UITableView,
                   cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "channel", for: indexPath)
        var content = cell.defaultContentConfiguration()
        if channels.isEmpty {
            content.text = "لا قنوات بعد — أضفها من تطبيق الآيفون (IPTV)"
        } else {
            let channel = channels[indexPath.row]
            content.text = channel.name
            content.secondaryText = channel.group.isEmpty ? nil : channel.group
        }
        content.textProperties.color = .white
        content.secondaryTextProperties.color = .lightGray
        cell.contentConfiguration = content
        cell.backgroundColor = .clear
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        guard indexPath.row < channels.count else { return }
        playStream(channels[indexPath.row])
        toggleChannelList()
    }

    private func playStream(_ channel: IPTVChannel) {
        guard let url = URL(string: channel.urlString) else { return }
        stopStream()
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
        let player = AVPlayer(url: url)
        let layer = AVPlayerLayer(player: player)
        layer.videoGravity = .resizeAspect
        layer.frame = view.bounds
        view.layer.insertSublayer(layer, at: 1)
        self.player = player
        self.playerLayer = layer
        player.play()
    }

    private func stopStream() {
        player?.pause()
        player = nil
        playerLayer?.removeFromSuperlayer()
        playerLayer = nil
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        playerLayer?.frame = view.bounds
    }

    func loadPage() {
        if let url = URL(string: PageStore.urlString) {
            webView.load(URLRequest(url: url))
        }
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
                .tabItem { Label("المواقع", systemImage: "globe") }
            NavigationView { IPTVSettingsView() }
                .tabItem { Label("IPTV", systemImage: "tv") }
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
                Section("المواقع") {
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
                Section("إضافة موقع") {
                    TextField("الاسم", text: $newName)
                    TextField("https://…", text: $newURL)
                        .keyboardType(.URL)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                    Button("إضافة") {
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
                    Text("المواقع تظهر كأزرار أعلى شاشة السيارة للتبديل بينها بلمسة واحدة، مع تشغيل الفيديو تلقائيًا. اسحب موقعًا لليسار لحذفه.")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
            }
            .navigationTitle("CarBrowser")
        }
    }
}

@objc(CarPlaySceneDelegate)
final class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate {
    private var interfaceController: CPInterfaceController?
    private var carWindow: CPWindow?
    private var browserViewController: BrowserViewController?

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
        let api = "\(server)/player_api.php?username=\(account.username)"
            + "&password=\(account.password)&action=get_live_streams"
        guard let url = URL(string: api),
              let (data, _) = try? await URLSession.shared.data(from: url),
              let streams = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
        else { return [] }
        return streams.compactMap { stream in
            guard let name = stream["name"] as? String else { return nil }
            let streamID: String
            if let id = stream["stream_id"] as? Int { streamID = String(id) }
            else if let id = stream["stream_id"] as? String { streamID = id }
            else { return nil }
            return IPTVChannel(
                name: name,
                urlString: "\(server)/live/\(account.username)/\(account.password)/\(streamID).m3u8",
                group: "Xtream"
            )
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
            Section("قناة m3u8 مباشرة") {
                TextField("اسم القناة", text: $newName)
                TextField("https://…/stream.m3u8", text: $newURL)
                    .keyboardType(.URL)
                    .autocapitalization(.none)
                    .disableAutocorrection(true)
                Button("إضافة قناة") {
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
            Section("ملف/رابط M3U") {
                TextField("https://…/playlist.m3u", text: $playlistURL)
                    .keyboardType(.URL)
                    .autocapitalization(.none)
                    .disableAutocorrection(true)
                Button("حفظ رابط القائمة") { IPTVStore.playlistURL = playlistURL }
            }
            Section("Xtream Codes") {
                TextField("الخادم (http://host:port)", text: $xtream.server)
                    .keyboardType(.URL)
                    .autocapitalization(.none)
                    .disableAutocorrection(true)
                TextField("اسم المستخدم", text: $xtream.username)
                    .autocapitalization(.none)
                    .disableAutocorrection(true)
                SecureField("كلمة المرور", text: $xtream.password)
                Button("حفظ حساب Xtream") { IPTVStore.xtream = xtream }
            }
            Section {
                Button("اختبار تحميل القنوات") {
                    status = "جارٍ التحميل…"
                    Task {
                        let loaded = await IPTVLoader.loadChannels()
                        status = "تم العثور على \(loaded.count) قناة"
                    }
                }
                if !status.isEmpty {
                    Text(status).font(.footnote).foregroundColor(.secondary)
                }
                Text("القنوات تظهر في واجهة «القنوات» على شاشة السيارة، والضغط على قناة يشغّلها مباشرة هناك.")
                    .font(.footnote).foregroundColor(.secondary)
            }
        }
        .navigationTitle("IPTV")
    }
}

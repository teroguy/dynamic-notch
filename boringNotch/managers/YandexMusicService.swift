//
//  YandexMusicService.swift
//  boringNotch
//
//  Hybrid integration for Yandex Music (ru.yandex.desktop.music):
//  1. Automatic OAuth token & UID extraction from LevelDB (Snappy decompressor) + Local Bridge
//  2. Official Yandex Music REST API for Likes & User Playlists
//  3. Auto-healing Local Electron Bridge (127.0.0.1:26539) for real-time Queue & Shuffle control
//

import AppKit
import Combine
import Foundation
import Security
import SwiftUI

struct YandexQueueItem: Identifiable, Equatable {
    var id: String { "\(orderIndex)-\(trackId)" }
    let trackId: String
    let albumId: String
    let orderIndex: Int
    let entityIndex: Int
    let title: String
    let artist: String
    let coverUrl: String
    let duration: Double
    let isCurrent: Bool
}

struct YandexPlaylistItem: Identifiable, Equatable {
    var id: Int { kind }
    let kind: Int
    let title: String
    var trackCount: Int
    var revision: Int
}

/// File-scope constants: static members of the @MainActor class are isolated, but the bridge
/// installer runs off the main actor.
private let yandexBridgeConsentKey = "com.theboringteam.boringnotch.yandexBridgeConsent"
private let yandexBridgeTokenFile = "yandex-bridge.token"
private let yandexMusicBundleID = "ru.yandex.desktop.music"

@MainActor
final class YandexMusicService: ObservableObject {
    static let shared = YandexMusicService()
    static let yandexBundleID = yandexMusicBundleID
    private static let bridgeURL = URL(string: "http://127.0.0.1:26539")!

    @Published var isYandexActive: Bool = false
    @Published var isBridgeConnected: Bool = false
    @Published var isCurrentTrackLiked: Bool = false
    @Published var isShuffled: Bool = false
    @Published var isVibeMode: Bool = false
    @Published var currentTrackId: String = ""
    @Published var currentAlbumId: String = ""
    @Published var queue: [YandexQueueItem] = []
    @Published var playlists: [YandexPlaylistItem] = []
    @Published var statusBanner: String? = nil

    private var oauthToken: String = ""
    private var userId: String = ""
    private var likedTrackIds: Set<String> = []
    private var lastResolvedQuery: String = ""
    private var cancellables = Set<AnyCancellable>()
    private var pollTask: Task<Void, Never>?
    private var bannerDismissTask: Task<Void, Never>?
    /// Per-launch bearer token required by the injected Electron bridge.
    private var bridgeToken: String = ""

    private init() {
        prepareBridgeToken()
        Task {
            await initializeService()
        }
        setupObservers()
    }

    private static var bridgeTokenPath: String {
        (NSHomeDirectory() as NSString).appendingPathComponent(".boring-notch/run/\(yandexBridgeTokenFile)")
    }

    /// Generates this run's bearer token and publishes it to the injected bridge through a
    /// user-only file. The bridge rejects any request that does not present it, so other local
    /// processes (including web pages) can no longer read the session or trigger actions.
    private func prepareBridgeToken() {
        let directory = (Self.bridgeTokenPath as NSString).deletingLastPathComponent
        try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)

        var bytes = [UInt8](repeating: 0, count: 32)
        let token: String
        if SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess {
            token = bytes.map { String(format: "%02x", $0) }.joined()
        } else {
            token = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        }

        bridgeToken = token
        try? token.write(toFile: Self.bridgeTokenPath, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes(
            [.posixPermissions: 0o600], ofItemAtPath: Self.bridgeTokenPath)
    }

    private func makeBridgeRequest(_ path: String, method: String = "GET", timeout: TimeInterval = 1.2) -> URLRequest {
        var req = URLRequest(url: Self.bridgeURL.appendingPathComponent(path))
        req.httpMethod = method
        req.timeoutInterval = timeout
        req.setValue("Bearer \(bridgeToken)", forHTTPHeaderField: "Authorization")
        return req
    }

    private var isYandexAppRunning: Bool {
        NSWorkspace.shared.runningApplications.contains { $0.bundleIdentifier == Self.yandexBundleID }
    }

    private func initializeService() async {
        ensureBridgeInstalledInBackground()
        await loadCredentialsFromLevelDB()
        if !oauthToken.isEmpty {
            await fetchAccountAndLikes()
            await fetchPlaylists()
        }
    }

    private func setupObservers() {
        MusicManager.shared.$bundleIdentifier
            .receive(on: DispatchQueue.main)
            .sink { [weak self] bundleID in
                guard let self = self else { return }
                let active = (bundleID == Self.yandexBundleID) ||
                    NSWorkspace.shared.runningApplications.contains(where: { $0.bundleIdentifier == Self.yandexBundleID })
                self.isYandexActive = (bundleID == Self.yandexBundleID)
                if active {
                    self.startPollingIfNeeded()
                    Task {
                        if self.oauthToken.isEmpty {
                            await self.loadCredentialsFromLevelDB()
                            await self.fetchAccountAndLikes()
                        }
                        if self.playlists.isEmpty {
                            await self.fetchPlaylists()
                        }
                        await self.syncState()
                    }
                } else {
                    self.stopPolling()
                }
            }
            .store(in: &cancellables)

        Publishers.CombineLatest(MusicManager.shared.$songTitle, MusicManager.shared.$artistName)
            .debounce(for: .milliseconds(250), scheduler: DispatchQueue.main)
            .sink { [weak self] title, artist in
                guard let self = self, self.isYandexActive, !title.isEmpty else { return }
                Task {
                    await self.syncState(forceTrackLookup: true, title: title, artist: artist)
                }
            }
            .store(in: &cancellables)

        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didLaunchApplicationNotification)
            .sink { [weak self] note in
                guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                      app.bundleIdentifier == Self.yandexBundleID else { return }
                self?.ensureBridgeInstalledInBackground()
                Task { @MainActor in
                    self?.startPollingIfNeeded()
                    try? await Task.sleep(for: .seconds(2))
                    await self?.syncState()
                }
            }
            .store(in: &cancellables)
    }

    private func startPollingIfNeeded() {
        guard pollTask == nil else { return }
        pollTask = Task { @MainActor [weak self] in
            var interval: TimeInterval = 2.0
            var failures = 0
            while !Task.isCancelled {
                guard let self = self else { return }

                if !self.isYandexAppRunning {
                    // Do not hit the bridge while the client is closed: that only logged
                    // "Connection refused"/ATS violations every two seconds.
                    failures = 0
                    interval = 2.0
                } else {
                    await self.syncState()
                    if self.isBridgeConnected {
                        failures = 0
                        interval = 2.0
                    } else {
                        failures += 1
                        // 2s -> 4s -> 8s -> 16s -> 30s max
                        interval = min(30.0, 2.0 * pow(2.0, Double(max(0, failures - 1))))
                    }
                }

                do {
                    try await Task.sleep(for: .seconds(interval))
                } catch {
                    return
                }
            }
        }
    }

    private func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
    }

    func showStatus(_ message: String) {
        bannerDismissTask?.cancel()
        withAnimation(.easeInOut(duration: 0.2)) {
            self.statusBanner = message
        }
        bannerDismissTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(2.2))
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.2)) {
                self.statusBanner = nil
            }
        }
    }

    // MARK: - Sync State (Bridge + REST API Fallback)

    func syncState(forceTrackLookup: Bool = false, title: String? = nil, artist: String? = nil) async {
        let bridgeSuccess = await pollLocalBridge()

        let currentTitle = title ?? MusicManager.shared.songTitle
        let currentArtist = artist ?? MusicManager.shared.artistName

        if !bridgeSuccess || currentTrackId.isEmpty || forceTrackLookup {
            if !currentTitle.isEmpty && currentTitle != "I'm Handsome" {
                let queryKey = "\(currentTitle)|\(currentArtist)"
                if queryKey != lastResolvedQuery || currentTrackId.isEmpty {
                    await resolveTrackViaAPI(title: currentTitle, artist: currentArtist)
                }
            }
        }

        if !currentTrackId.isEmpty && !likedTrackIds.isEmpty {
            let liked = likedTrackIds.contains(currentTrackId)
            if isCurrentTrackLiked != liked && !bridgeSuccess {
                isCurrentTrackLiked = liked
            }
        }

        if isYandexActive {
            MusicManager.shared.canFavoriteTrack = true
            if MusicManager.shared.isFavoriteTrack != isCurrentTrackLiked {
                MusicManager.shared.isFavoriteTrack = isCurrentTrackLiked
            }
            if MusicManager.shared.isShuffled != isShuffled {
                MusicManager.shared.isShuffled = isShuffled
            }
        }
    }

    private func pollLocalBridge() async -> Bool {
        let req = makeBridgeRequest("state")

        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse, http.statusCode == 200,
                  let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  (json["ok"] as? Bool) == true else {
                isBridgeConnected = false
                return false
            }

            isBridgeConnected = true

            if let token = json["oauth"] as? String, !token.isEmpty, token != oauthToken {
                oauthToken = token
                Task {
                    await fetchAccountAndLikes()
                    await fetchPlaylists()
                }
            }
            if let uid = json["uid"] as? String, !uid.isEmpty {
                userId = uid
            }

            if let shuffled = json["isShuffled"] as? Bool {
                self.isShuffled = shuffled
                if isYandexActive && MusicManager.shared.isShuffled != shuffled {
                    MusicManager.shared.isShuffled = shuffled
                }
            }

            let vibe = (json["isVibe"] as? Bool) ?? false
            if self.isVibeMode != vibe {
                self.isVibeMode = vibe
            }

            if let track = json["currentTrack"] as? [String: Any] {
                let tid = (track["id"] as? String) ?? ""
                let aid = (track["albumId"] as? String) ?? ""
                if !tid.isEmpty {
                    self.currentTrackId = tid
                }
                if !aid.isEmpty {
                    self.currentAlbumId = aid
                }
                if let liked = track["isLiked"] as? Bool {
                    self.isCurrentTrackLiked = liked || likedTrackIds.contains(tid)
                } else if !tid.isEmpty {
                    self.isCurrentTrackLiked = likedTrackIds.contains(tid)
                }
            }

            if let rawQueue = json["queue"] as? [[String: Any]] {
                var parsedQueue: [YandexQueueItem] = []
                for item in rawQueue {
                    let tid = (item["id"] as? String) ?? ""
                    let aid = (item["albumId"] as? String) ?? ""
                    let orderIdx = (item["orderIndex"] as? Int) ?? 0
                    let entityIdx = (item["entityIndex"] as? Int) ?? orderIdx
                    let title = (item["title"] as? String) ?? ""
                    let artist = (item["artist"] as? String) ?? ""
                    let cover = (item["coverUrl"] as? String) ?? ""
                    let duration = (item["duration"] as? Double) ?? 0
                    let isCurrent = (item["isCurrent"] as? Bool) ?? false
                    if !title.isEmpty {
                        parsedQueue.append(
                            YandexQueueItem(
                                trackId: tid,
                                albumId: aid,
                                orderIndex: orderIdx,
                                entityIndex: entityIdx,
                                title: title,
                                artist: artist,
                                coverUrl: cover,
                                duration: duration,
                                isCurrent: isCurrent
                            )
                        )
                    }
                }
                if self.queue != parsedQueue {
                    self.queue = parsedQueue
                }
            }
            return true
        } catch {
            isBridgeConnected = false
            return false
        }
    }

    // MARK: - Actions: Like, Shuffle, Queue, Playlists

    func toggleLike() {
        Task {
            if oauthToken.isEmpty {
                await loadCredentialsFromLevelDB()
                await fetchAccountAndLikes()
            }
            if currentTrackId.isEmpty {
                await resolveTrackViaAPI(
                    title: MusicManager.shared.songTitle,
                    artist: MusicManager.shared.artistName
                )
            }
            guard !currentTrackId.isEmpty else {
                showStatus("Трек не найден")
                return
            }

            let targetLike = !isCurrentTrackLiked
            isCurrentTrackLiked = targetLike
            MusicManager.shared.isFavoriteTrack = targetLike

            if targetLike {
                likedTrackIds.insert(currentTrackId)
            } else {
                likedTrackIds.remove(currentTrackId)
            }

            // 1. Sync with open Yandex Music window via bridge if connected
            let bridgeHandled = await sendBridgeAction([
                "action": "setLike",
                "liked": targetLike
            ])

            // 2. Always guarantee persistence via Yandex Music REST API
            if !oauthToken.isEmpty && !userId.isEmpty {
                let path: String
                if targetLike {
                    path = "https://api.music.yandex.net/users/\(userId)/likes/tracks/add-multiple?track-ids=\(currentTrackId)"
                } else {
                    path = "https://api.music.yandex.net/users/\(userId)/likes/tracks/remove?track-ids=\(currentTrackId)"
                }
                if let url = URL(string: path) {
                    var req = URLRequest(url: url)
                    req.httpMethod = "POST"
                    req.setValue("OAuth \(oauthToken)", forHTTPHeaderField: "Authorization")
                    req.setValue("YandexMusicDesktopAppMacOS/5.125.3", forHTTPHeaderField: "X-Yandex-Music-Client")
                    _ = try? await URLSession.shared.data(for: req)
                }
            }

            showStatus(targetLike ? "❤️ Добавлено в Мне нравится" : "Удалено из Мне нравится")
            if bridgeHandled {
                try? await Task.sleep(for: .milliseconds(250))
                _ = await pollLocalBridge()
            }
        }
    }

    func toggleShuffle() {
        Task {
            let nextShuffle = !isShuffled
            isShuffled = nextShuffle
            MusicManager.shared.isShuffled = nextShuffle

            let ok = await sendBridgeAction(["action": "toggleShuffle"])
            if ok {
                showStatus(nextShuffle ? "🔀 Шаффл включен" : "Шаффл выключен")
                try? await Task.sleep(for: .milliseconds(250))
                _ = await pollLocalBridge()
            } else {
                showStatus("Перезапустите Яндекс Музыку для синхронизации очереди")
            }
        }
    }

    func playQueueItem(_ item: YandexQueueItem) {
        Task {
            let ok = await sendBridgeAction([
                "action": "playQueueIndex",
                "orderIndex": item.orderIndex,
                "entityIndex": item.entityIndex
            ])
            if ok {
                try? await Task.sleep(for: .milliseconds(300))
                _ = await pollLocalBridge()
            }
        }
    }

    func addCurrentTrackToPlaylist(_ playlist: YandexPlaylistItem) {
        Task {
            if oauthToken.isEmpty || userId.isEmpty {
                await loadCredentialsFromLevelDB()
                await fetchAccountAndLikes()
            }
            if currentTrackId.isEmpty || currentAlbumId.isEmpty {
                await resolveTrackViaAPI(
                    title: MusicManager.shared.songTitle,
                    artist: MusicManager.shared.artistName
                )
            }
            guard !currentTrackId.isEmpty, !userId.isEmpty, !oauthToken.isEmpty else {
                showStatus("Не удалось определить трек")
                return
            }

            let success = await performAddToPlaylist(
                playlistKind: playlist.kind,
                revision: playlist.revision,
                trackId: currentTrackId,
                albumId: currentAlbumId
            )

            if success {
                showStatus("✓ Добавлено в «\(playlist.title)»")
                await fetchPlaylists()
            } else {
                // Refresh revision and retry once
                await fetchPlaylists()
                if let refreshed = playlists.first(where: { $0.kind == playlist.kind }) {
                    let retryOk = await performAddToPlaylist(
                        playlistKind: refreshed.kind,
                        revision: refreshed.revision,
                        trackId: currentTrackId,
                        albumId: currentAlbumId
                    )
                    if retryOk {
                        showStatus("✓ Добавлено в «\(playlist.title)»")
                        await fetchPlaylists()
                        return
                    }
                }
                showStatus("Ошибка добавления в плейлист")
            }
        }
    }

    private func performAddToPlaylist(playlistKind: Int, revision: Int, trackId: String, albumId: String) async -> Bool {
        guard let url = URL(string: "https://api.music.yandex.net/users/\(userId)/playlists/\(playlistKind)/change-relative") else {
            return false
        }
        var trackObj: [String: Any] = ["id": trackId]
        if !albumId.isEmpty, let aidInt = Int(albumId) {
            trackObj["albumId"] = aidInt
        } else if !albumId.isEmpty {
            trackObj["albumId"] = albumId
        }
        let diffArray: [[String: Any]] = [
            [
                "op": "insert",
                "at": 0,
                "tracks": [trackObj]
            ]
        ]
        guard let diffData = try? JSONSerialization.data(withJSONObject: diffArray),
              let diffStr = String(data: diffData, encoding: .utf8) else {
            return false
        }

        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let encodedDiff = diffStr.addingPercentEncoding(withAllowedCharacters: allowed) ?? diffStr
        let bodyString = "diff=\(encodedDiff)&revision=\(revision)"

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("OAuth \(oauthToken)", forHTTPHeaderField: "Authorization")
        req.setValue("YandexMusicDesktopAppMacOS/5.125.3", forHTTPHeaderField: "X-Yandex-Music-Client")
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = bodyString.data(using: .utf8)

        do {
            let (_, resp) = try await URLSession.shared.data(for: req)
            if let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) {
                return true
            }
        } catch {}
        return false
    }

    private func sendBridgeAction(_ payload: [String: Any]) async -> Bool {
        var req = makeBridgeRequest("action", method: "POST", timeout: 1.5)
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: payload)

        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            if let http = resp as? HTTPURLResponse, http.statusCode == 200,
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               (json["ok"] as? Bool) == true {
                return true
            }
        } catch {}
        return false
    }

    // MARK: - Yandex Music REST API Helpers

    func fetchAccountAndLikes() async {
        guard !oauthToken.isEmpty else { return }

        if userId.isEmpty {
            if let url = URL(string: "https://api.music.yandex.net/account/status") {
                var req = URLRequest(url: url)
                req.setValue("OAuth \(oauthToken)", forHTTPHeaderField: "Authorization")
                req.setValue("YandexMusicDesktopAppMacOS/5.125.3", forHTTPHeaderField: "X-Yandex-Music-Client")
                if let (data, _) = try? await URLSession.shared.data(for: req),
                   let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let res = json["result"] as? [String: Any],
                   let acc = res["account"] as? [String: Any],
                   let uidVal = acc["uid"] {
                    self.userId = String(describing: uidVal)
                }
            }
        }

        guard !userId.isEmpty else { return }
        if let url = URL(string: "https://api.music.yandex.net/users/\(userId)/likes/tracks") {
            var req = URLRequest(url: url)
            req.setValue("OAuth \(oauthToken)", forHTTPHeaderField: "Authorization")
            req.setValue("YandexMusicDesktopAppMacOS/5.125.3", forHTTPHeaderField: "X-Yandex-Music-Client")
            if let (data, _) = try? await URLSession.shared.data(for: req),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let res = json["result"] as? [String: Any],
               let lib = res["library"] as? [String: Any],
               let tracks = lib["tracks"] as? [[String: Any]] {
                var ids = Set<String>()
                for t in tracks {
                    if let idVal = t["id"] {
                        ids.insert(String(describing: idVal))
                    }
                }
                self.likedTrackIds = ids
                if !currentTrackId.isEmpty {
                    self.isCurrentTrackLiked = ids.contains(currentTrackId)
                }
            }
        }
    }

    func fetchPlaylists() async {
        if oauthToken.isEmpty {
            await loadCredentialsFromLevelDB()
        }
        if userId.isEmpty {
            await fetchAccountAndLikes()
        }
        guard !oauthToken.isEmpty, !userId.isEmpty,
              let url = URL(string: "https://api.music.yandex.net/users/\(userId)/playlists/list") else {
            return
        }

        var req = URLRequest(url: url)
        req.setValue("OAuth \(oauthToken)", forHTTPHeaderField: "Authorization")
        req.setValue("YandexMusicDesktopAppMacOS/5.125.3", forHTTPHeaderField: "X-Yandex-Music-Client")

        do {
            let (data, _) = try await URLSession.shared.data(for: req)
            if let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
               let list = json["result"] as? [[String: Any]] {
                var items: [YandexPlaylistItem] = []
                for p in list {
                    if let kind = p["kind"] as? Int,
                       let title = p["title"] as? String {
                        let count = (p["trackCount"] as? Int) ?? 0
                        let rev = (p["revision"] as? Int) ?? 1
                        items.append(YandexPlaylistItem(kind: kind, title: title, trackCount: count, revision: rev))
                    }
                }
                self.playlists = items
            }
        } catch {}
    }

    private func resolveTrackViaAPI(title: String, artist: String) async {
        guard !title.isEmpty else { return }
        if oauthToken.isEmpty {
            await loadCredentialsFromLevelDB()
        }
        let query = "\(title) \(artist)".trimmingCharacters(in: .whitespacesAndNewlines)
        guard let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://api.music.yandex.net/search?text=\(encoded)&type=track&page=0&nococrrect=false") else {
            return
        }

        var req = URLRequest(url: url)
        if !oauthToken.isEmpty {
            req.setValue("OAuth \(oauthToken)", forHTTPHeaderField: "Authorization")
        }
        req.setValue("YandexMusicDesktopAppMacOS/5.125.3", forHTTPHeaderField: "X-Yandex-Music-Client")

        do {
            let (data, _) = try await URLSession.shared.data(for: req)
            if let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
               let res = json["result"] as? [String: Any],
               let tracksObj = res["tracks"] as? [String: Any],
               let results = tracksObj["results"] as? [[String: Any]],
               let first = results.first {
                if let idVal = first["id"] {
                    self.currentTrackId = String(describing: idVal)
                    self.lastResolvedQuery = "\(title)|\(artist)"
                    self.isCurrentTrackLiked = self.likedTrackIds.contains(self.currentTrackId)
                }
                if let albums = first["albums"] as? [[String: Any]],
                   let firstAlbum = albums.first,
                   let aidVal = firstAlbum["id"] {
                    self.currentAlbumId = String(describing: aidVal)
                }
            }
        } catch {}
    }

    // MARK: - LevelDB Snappy Token Extraction

    /// Loads the OAuth token and UID off the main actor: the scan performs thousands of
    /// Snappy decompression attempts over Chromium's LevelDB files and used to freeze the UI.
    private func loadCredentialsFromLevelDB() async {
        let credentials = await Task.detached(priority: .utility) {
            Self.scanLevelDBForCredentials()
        }.value

        if !credentials.token.isEmpty { oauthToken = credentials.token }
        if !credentials.uid.isEmpty { userId = credentials.uid }
    }

    nonisolated private static func scanLevelDBForCredentials() -> (token: String, uid: String) {
        let ldbPath = (NSHomeDirectory() as NSString).appendingPathComponent("Library/Application Support/YandexMusic/Local Storage/leveldb")
        guard let files = try? FileManager.default.contentsOfDirectory(atPath: ldbPath) else { return ("", "") }

        var foundTokens: [String] = []
        var foundUid: String = ""

        let oauthMarker = Data("oauth".utf8)
        let regex = try? NSRegularExpression(pattern: #""value"\s*:\s*"(y0_[A-Za-z0-9_\-]+)""#)
        let uidRegex = try? NSRegularExpression(pattern: #"uid=(\d{5,15})|"uid"\s*:\s*"?(\d{5,15})"#)

        for file in files.sorted() where file.hasSuffix(".ldb") || file.hasSuffix(".log") {
            let fullPath = (ldbPath as NSString).appendingPathComponent(file)
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: fullPath)) else { continue }

            if let rawStr = String(data: data, encoding: .isoLatin1), let uidRegex = uidRegex {
                let nsStr = rawStr as NSString
                let matches = uidRegex.matches(in: rawStr, range: NSRange(location: 0, length: nsStr.length))
                for m in matches {
                    if m.range(at: 1).location != NSNotFound {
                        foundUid = nsStr.substring(with: m.range(at: 1))
                    } else if m.range(at: 2).location != NSNotFound {
                        foundUid = nsStr.substring(with: m.range(at: 2))
                    }
                }
            }

            var searchRange = data.startIndex..<data.endIndex
            while let matchRange = data.range(of: oauthMarker, options: [], in: searchRange) {
                searchRange = matchRange.upperBound..<data.endIndex
                let matchPos = matchRange.lowerBound
                let maxBack = min(matchPos, 4096)
                for back in 10..<maxBack {
                    let start = matchPos - back
                    let end = min(data.count, matchPos + 500)
                    if let decompressed = Self.snappyDecompress(data.subdata(in: start..<end)),
                       let str = String(data: decompressed, encoding: .utf8),
                       str.contains("y0_"), str.contains("value"),
                       let regex = regex {
                        let nsStr = str as NSString
                        for m in regex.matches(in: str, range: NSRange(location: 0, length: nsStr.length)) {
                            let tok = nsStr.substring(with: m.range(at: 1))
                            if !foundTokens.contains(tok) {
                                foundTokens.append(tok)
                            }
                        }
                    }
                }
            }
        }

        return (foundTokens.last ?? "", foundUid)
    }

    nonisolated private static func snappyDecompress(_ data: Data) -> Data? {
        let bytes = [UInt8](data)
        let n = bytes.count
        var pos = 0
        var uncompLen = 0
        var shift = 0

        while pos < n {
            let b = Int(bytes[pos])
            pos += 1
            uncompLen |= (b & 0x7f) << shift
            if (b & 0x80) == 0 { break }
            shift += 7
            if shift > 28 { return nil }
        }
        if uncompLen <= 0 || uncompLen > 262_144 { return nil }

        var out = [UInt8]()
        out.reserveCapacity(min(uncompLen, 16384))

        while pos < n && out.count < uncompLen {
            let tag = Int(bytes[pos])
            pos += 1
            let tagType = tag & 0x03
            if tagType == 0 {
                var length = (tag >> 2) + 1
                if length > 60 {
                    let extra = length - 60
                    if pos + extra > n { return nil }
                    length = 0
                    for i in 0..<extra {
                        length |= Int(bytes[pos + i]) << (8 * i)
                    }
                    length += 1
                    pos += extra
                }
                if pos + length > n { return nil }
                out.append(contentsOf: bytes[pos..<(pos + length)])
                pos += length
            } else {
                var length = 0
                var offset = 0
                if tagType == 1 {
                    if pos >= n { return nil }
                    length = ((tag >> 2) & 0x07) + 4
                    offset = ((tag & 0xe0) << 3) | Int(bytes[pos])
                    pos += 1
                } else if tagType == 2 {
                    if pos + 2 > n { return nil }
                    length = (tag >> 2) + 1
                    offset = Int(bytes[pos]) | (Int(bytes[pos + 1]) << 8)
                    pos += 2
                } else {
                    if pos + 4 > n { return nil }
                    length = (tag >> 2) + 1
                    offset = Int(bytes[pos]) | (Int(bytes[pos + 1]) << 8) | (Int(bytes[pos + 2]) << 16) | (Int(bytes[pos + 3]) << 24)
                    pos += 4
                }
                if offset <= 0 || offset > out.count { return nil }
                for _ in 0..<length {
                    out.append(out[out.count - offset])
                }
            }
        }
        return Data(out)
    }

    // MARK: - Auto-Healing Local Electron Bridge Installer

    func ensureBridgeInstalledInBackground() {
        Task.detached(priority: .utility) {
            await Self.installOrRepairBridgeIfNeeded()
        }
    }

    /// Patching rewrites and re-signs a third-party application, so it requires explicit
    /// consent. The answer is remembered; declining stops every future repair attempt.
    nonisolated private static func ensureBridgeConsent() async -> Bool {
        let defaults = UserDefaults.standard
        switch defaults.string(forKey: yandexBridgeConsentKey) {
        case "granted":
            return true
        case "denied":
            return false
        default:
            break
        }

        let approved = await presentBridgeConsentAlert()
        defaults.set(approved ? "granted" : "denied", forKey: yandexBridgeConsentKey)
        return approved
    }

    @MainActor
    private static func presentBridgeConsentAlert() -> Bool {
        let alert = NSAlert()
        alert.messageText = "Yandex Music integration"
        alert.informativeText = "Boring Notch needs to modify Yandex Music app to enable integration. This will invalidate its code signature. Proceed?"
        alert.addButton(withTitle: "Proceed")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    nonisolated private static func installOrRepairBridgeIfNeeded() async {
        let asarPath = "/Applications/Яндекс Музыка.app/Contents/Resources/app.asar"
        guard FileManager.default.fileExists(atPath: asarPath) else { return }
        // Only integrate while the client is actually running: this keeps the consent prompt
        // from appearing on cold start for a feature the user is not using yet.
        guard NSWorkspace.shared.runningApplications.contains(where: {
            $0.bundleIdentifier == yandexMusicBundleID
        }) else { return }
        guard await ensureBridgeConsent() else { return }

        let binDir = (NSHomeDirectory() as NSString).appendingPathComponent(".boring-notch/bin")
        try? FileManager.default.createDirectory(atPath: binDir, withIntermediateDirectories: true)
        let scriptPath = (binDir as NSString).appendingPathComponent("patch-yandex-music.py")

        let pythonScript = #"""
#!/usr/bin/env python3
import hashlib
import json
import os
import plistlib
import struct
import subprocess
import sys

APP_PATH = "/Applications/Яндекс Музыка.app"
ASAR_PATH = os.path.join(APP_PATH, "Contents/Resources/app.asar")
PLIST_PATH = os.path.join(APP_PATH, "Contents/Info.plist")
OLD_MARKER = "/* BORING_NOTCH_YM_BRIDGE_V2 */"
MARKER = "/* BORING_NOTCH_YM_BRIDGE_V3 */"

BRIDGE_CODE = """
/* BORING_NOTCH_YM_BRIDGE_V3 */
;(function() {
  try {
    const http = require('node:http');
    const fs = require('node:fs');
    const os = require('node:os');
    const nodePath = require('node:path');
    const electron = require('electron');

    const TOKEN_PATH = nodePath.join(os.homedir(), '.boring-notch', 'run', 'yandex-bridge.token');
    const readBridgeToken = () => {
      try { return fs.readFileSync(TOKEN_PATH, 'utf8').trim(); } catch (e) { return ''; }
    };

    const INJECT_HELPER = `
      (function() {
        window.__bnYmHelper = {
          findContexts() {
            const roots = [
              document.querySelector('[data-test-id="PLAYERBAR_DESKTOP"]'),
              document.querySelector('[data-test-id="VIBE_PLAYERBAR"]'),
              document.querySelector('#__next'),
              document.body
            ].filter(Boolean);
            let appStore = null;
            let playerController = null;
            function inspectVal(v) {
              if (!v || typeof v !== 'object') return;
              if (v.sonataState && v.user && !appStore) appStore = v;
              if (typeof v.toggleShuffle === 'function' && (v.state?.queueState || typeof v.getState === 'function' || v.playbackState?.queueState) && !playerController) {
                playerController = v;
              }
            }
            for (const el of roots) {
              const fk = Object.keys(el).find(k => k.startsWith('__reactFiber$') || k.startsWith('__reactContainer$'));
              if (!fk) continue;
              let curr = el[fk];
              let steps = 0;
              while (curr && steps < 80) {
                steps++;
                inspectVal(curr.memoizedProps?.value);
                let dep = curr.dependencies?.firstContext;
                while (dep) {
                  inspectVal(dep.memoizedValue);
                  dep = dep.next;
                }
                curr = curr.return;
              }
              if (appStore && playerController) break;
            }
            return { appStore, playerController };
          },
          getState() {
            const { appStore, playerController } = this.findContexts();
            let oauth = '';
            let uid = '';
            try {
              oauth = JSON.parse(window.localStorage.getItem('oauth') || '{}').value || '';
            } catch {}
            try {
              uid = String(appStore?.user?.account?.uid || JSON.parse(window.localStorage.getItem('puid') || '{}').value || '');
            } catch {}

            const pbState = playerController?.state || (typeof playerController?.getState === 'function' ? playerController.getState() : null) || playerController?.playbackState;
            const qs = pbState?.queueState || appStore?.sonataState?.queueState;
            const currentEntityVal = qs?.currentEntity?.value;
            const entityMeta = appStore?.sonataState?.entityMeta || currentEntityVal?.entity?.data?.meta;

            const ctxType = String(
              currentEntityVal?.context?.data?.type ||
              pbState?.currentContext?.value?.data?.type ||
              appStore?.sonataState?.contextType || ''
            ).toLowerCase();

            const isVibe = Boolean(
              appStore?.sonataState?.isVibeContext ||
              appStore?.sonataState?.isGenerativeContext ||
              ctxType.includes('vibe') ||
              ctxType.includes('radio') ||
              ctxType.includes('generative') ||
              ctxType.includes('wave') ||
              document.querySelector('[data-test-id="VIBE_PLAYERBAR"]') ||
              document.querySelector('[data-test-id="PLAY_QUEUE_VIBE_BLOCK"]')
            );

            const shuffleDom = !!document.querySelector('[data-test-id="SHUFFLE_BUTTON_ON"]');
            const isShuffled = Boolean(qs?.shuffle?.value ?? appStore?.sonataState?.shuffle ?? shuffleDom);

            let currentTrack = null;
            if (entityMeta) {
              const id = String(entityMeta.id || entityMeta.realId || '');
              const albumId = String(entityMeta.albumId || entityMeta.albums?.[0]?.id || '');
              const title = entityMeta.title || '';
              const artist = Array.isArray(entityMeta.artists) ? entityMeta.artists.map(a => a.name).filter(Boolean).join(', ') : '';
              const coverUri = entityMeta.coverUri || entityMeta.album?.coverUri || '';
              const coverUrl = coverUri ? ('https://' + coverUri.replace('%%', '200x200')) : '';
              const duration = (entityMeta.durationMs || 0) / 1000;
              const isLiked = Boolean(entityMeta.isLiked);
              currentTrack = { id, albumId, title, artist, coverUrl, duration, isLiked };
            }

            const queue = [];
            const entityList = qs?.entityList?.value || [];
            const order = qs?.order?.value || entityList.map((_, i) => i);
            const currentOrderIdx = qs?.index?.value ?? qs?.livePlayableIndex?.value ?? 0;

            if (Array.isArray(order) && Array.isArray(entityList) && order.length > 0) {
              const startIdx = Math.max(0, currentOrderIdx);
              const maxItems = isVibe ? 2 : 35;
              const endIdx = Math.min(order.length, startIdx + maxItems);
              for (let oi = startIdx; oi < endIdx; oi++) {
                const ei = order[oi];
                const rawEntity = entityList[ei];
                const meta = rawEntity?.entity?.data?.meta || rawEntity?.data?.meta;
                if (!meta) continue;
                const id = String(meta.id || meta.realId || '');
                const albumId = String(meta.albumId || meta.albums?.[0]?.id || '');
                const title = meta.title || '';
                const artist = Array.isArray(meta.artists) ? meta.artists.map(a => a.name).filter(Boolean).join(', ') : '';
                const coverUri = meta.coverUri || '';
                const coverUrl = coverUri ? ('https://' + coverUri.replace('%%', '100x100')) : '';
                const duration = (meta.durationMs || 0) / 1000;
                queue.push({
                  orderIndex: oi,
                  entityIndex: ei,
                  id,
                  albumId,
                  title,
                  artist,
                  coverUrl,
                  duration,
                  isCurrent: oi === currentOrderIdx
                });
              }
            }

            return {
              ok: true,
              oauth,
              uid,
              isShuffled,
              isVibe,
              ctxType,
              currentTrack,
              queue
            };
          },
          performAction(payload) {
            const { appStore, playerController } = this.findContexts();
            const action = payload.action;
            if (action === 'toggleShuffle') {
              const btn = document.querySelector('[data-test-id="PLAYERBAR_DESKTOP"] [data-test-id^="SHUFFLE_BUTTON"], [data-test-id^="SHUFFLE_BUTTON"]');
              if (btn) {
                btn.click();
                return { ok: true, method: 'dom' };
              }
              if (playerController && typeof playerController.toggleShuffle === 'function') {
                playerController.toggleShuffle();
                return { ok: true, method: 'controller' };
              }
              return { ok: false };
            }
            if (action === 'playQueueIndex') {
              const entityIndex = payload.entityIndex;
              if (playerController && typeof playerController.setEntityByIndex === 'function') {
                playerController.setEntityByIndex(entityIndex);
                return { ok: true };
              }
              return { ok: false };
            }
            if (action === 'setLike') {
              const entityMeta = appStore?.sonataState?.entityMeta;
              const currentLiked = Boolean(entityMeta?.isLiked);
              if (typeof payload.liked === 'boolean' && currentLiked !== payload.liked) {
                const likeBtn = document.querySelector('[data-test-id="PLAYERBAR_DESKTOP"] [data-test-id="LIKE_BUTTON"], [data-test-id="VIBE_PLAYERBAR"] [data-test-id="LIKE_BUTTON"]');
                if (likeBtn) {
                  likeBtn.click();
                  return { ok: true, method: 'dom' };
                }
              }
              return { ok: true, method: 'noop' };
            }
            return { ok: false };
          }
        };
        return true;
      })();
    `;

    const server = http.createServer(async (req, res) => {
      res.setHeader('Content-Type', 'application/json; charset=utf-8');
      // Deliberately no Access-Control-Allow-Origin: this port is not a browser API.
      // Every request must carry the per-session bearer token that Boring Notch wrote,
      // otherwise any local process (or web page) could read the session and drive it.
      const expectedToken = readBridgeToken();
      const authHeader = String(req.headers['authorization'] || '');
      if (!expectedToken || authHeader !== ('Bearer ' + expectedToken)) {
        res.writeHead(401);
        res.end(JSON.stringify({ ok: false, error: 'unauthorized' }));
        return;
      }
      try {
        const wins = electron.BrowserWindow.getAllWindows();
        const win = wins.find(w => !w.isDestroyed()) || wins[0];
        if (!win || !win.webContents) {
          res.writeHead(503);
          res.end(JSON.stringify({ ok: false, error: 'no_window' }));
          return;
        }
        await win.webContents.executeJavaScript(INJECT_HELPER);
        if (req.method === 'GET' && req.url.startsWith('/state')) {
          const state = await win.webContents.executeJavaScript('window.__bnYmHelper.getState()');
          res.writeHead(200);
          res.end(JSON.stringify(state));
          return;
        }
        if (req.method === 'POST' && req.url.startsWith('/action')) {
          let body = '';
          req.on('data', chunk => { body += chunk; });
          req.on('end', async () => {
            try {
              const payload = JSON.parse(body || '{}');
              const result = await win.webContents.executeJavaScript('window.__bnYmHelper.performAction(' + JSON.stringify(payload) + ')');
              res.writeHead(200);
              res.end(JSON.stringify(result || { ok: true }));
            } catch (e) {
              res.writeHead(500);
              res.end(JSON.stringify({ ok: false, error: String(e) }));
            }
          });
          return;
        }
        res.writeHead(404);
        res.end(JSON.stringify({ ok: false }));
      } catch (err) {
        res.writeHead(500);
        res.end(JSON.stringify({ ok: false, error: String(err) }));
      }
    });

    server.on('error', () => {});
    electron.app.whenReady().then(() => {
      server.listen(26539, '127.0.0.1');
    });
  } catch (e) {}
})();
"""

def calc_integrity(data: bytes):
    full_hash = hashlib.sha256(data).hexdigest()
    block_size = 4 * 1024 * 1024
    blocks = []
    for i in range(0, len(data), block_size):
        blocks.append(hashlib.sha256(data[i:i+block_size]).hexdigest())
    return {
        "algorithm": "SHA256",
        "hash": full_hash,
        "blockSize": block_size,
        "blocks": blocks
    }

def main():
    if not os.path.exists(ASAR_PATH):
        return 0
    with open(ASAR_PATH, "rb") as f:
        preamble = f.read(16)
        _, header_data_size, _, str_len = struct.unpack("<IIII", preamble)
        header_json_bytes = f.read(str_len)
        header = json.loads(header_json_bytes.decode("utf-8"))
        base_offset = 8 + header_data_size

        idx_node = header["files"]["index.js"]
        f.seek(base_offset + int(idx_node["offset"]))
        index_bytes = f.read(idx_node["size"])

        if MARKER.encode("utf-8") in index_bytes:
            return 0

        if OLD_MARKER.encode("utf-8") in index_bytes:
            pos = index_bytes.find(OLD_MARKER.encode("utf-8"))
            index_bytes = index_bytes[:pos].rstrip()

        f.seek(base_offset)
        payload = f.read()

    new_index_bytes = index_bytes + b"\n" + BRIDGE_CODE.encode("utf-8")
    new_offset = len(payload)
    new_payload = payload + new_index_bytes

    idx_node["offset"] = str(new_offset)
    idx_node["size"] = len(new_index_bytes)
    idx_node["integrity"] = calc_integrity(new_index_bytes)

    new_header_json = json.dumps(header, separators=(",", ":")).encode("utf-8")
    new_str_len = len(new_header_json)
    padding = (4 - (new_str_len % 4)) % 4
    aligned_str_size = new_str_len + padding
    new_header_flags_size = aligned_str_size + 4
    new_header_data_size = aligned_str_size + 8

    new_preamble = struct.pack("<IIII", 4, new_header_data_size, new_header_flags_size, new_str_len)
    new_asar_hash = hashlib.sha256(new_header_json).hexdigest()

    tmp_asar = ASAR_PATH + ".bn_tmp"
    with open(tmp_asar, "wb") as f:
        f.write(new_preamble)
        f.write(new_header_json)
        f.write(b"\x00" * padding)
        f.write(new_payload)
    os.replace(tmp_asar, ASAR_PATH)

    with open(PLIST_PATH, "rb") as pf:
        plist = plistlib.load(pf)
    if "ElectronAsarIntegrity" in plist and "Resources/app.asar" in plist["ElectronAsarIntegrity"]:
        plist["ElectronAsarIntegrity"]["Resources/app.asar"]["hash"] = new_asar_hash
        with open(PLIST_PATH, "wb") as pf:
            plistlib.dump(plist, pf)

    subprocess.run([
        "codesign", "--force", "--deep", "--sign", "-",
        "--preserve-metadata=entitlements",
        APP_PATH
    ], check=False, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    return 0

if __name__ == "__main__":
    sys.exit(main())
"""#

        try? pythonScript.write(toFile: scriptPath, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptPath)

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        proc.arguments = [scriptPath]
        try? proc.run()
        proc.waitUntilExit()
    }
}

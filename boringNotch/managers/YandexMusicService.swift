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
private let yandexBridgeTokenFile = "yandex-bridge.token"
/// Shared with the separately-compiled bridge installer / LevelDB scanner files.
let yandexMusicBundleID = "ru.yandex.desktop.music"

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
                        // Poll fast only while Yandex Music is the active media
                        // source; otherwise a 2 s bridge hit is wasted work.
                        let isActiveSource = MusicManager.shared.bundleIdentifier == YandexMusicService.yandexBundleID
                        interval = isActiveSource ? 2.0 : 5.0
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
    private static var lastCredentialScanAttempt: Date = .distantPast
    private func loadCredentialsFromLevelDB() async {
        // Negative cache: without a token the whole leveldb directory is re-scanned;
        // concurrent/rapid callers must not repeat that work back-to-back.
        if oauthToken.isEmpty {
            let now = Date()
            if now.timeIntervalSince(Self.lastCredentialScanAttempt) < 60 { return }
            Self.lastCredentialScanAttempt = now
        }
        let credentials = await Task.detached(priority: .utility) {
            Self.scanLevelDBForCredentials()
        }.value

        if !credentials.token.isEmpty { oauthToken = credentials.token }
        if !credentials.uid.isEmpty { userId = credentials.uid }
    }


}

import AppKit
import Foundation

/// Consent flag for patching the third-party Yandex Music client.
private let yandexBridgeConsentKey = "com.theboringteam.boringnotch.yandexBridgeConsent"

/// Coalesces bridge installs: several callers (launch + app-launched notification) must
/// not run the ASAR patch concurrently, and a second request while one is in flight
/// simply waits for the running one instead of starting another.
private actor BridgeInstallCoordinator {
    private var current: Task<Void, Never>?

    func coalesce(_ operation: @escaping @Sendable () async -> Void) async {
        if let current {
            await current.value
            return
        }
        let task = Task { await operation() }
        current = task
        await task.value
        current = nil
    }
}

private let yandexBridgeInstallCoordinator = BridgeInstallCoordinator()

/// Auto-healing Electron bridge installer.
///
/// Splits the embeddable patch script and the ASAR/consent workflow out of
/// `YandexMusicService` so the service file stays focused on networking and state.
extension YandexMusicService {
    // MARK: - Auto-Healing Local Electron Bridge Installer

    func ensureBridgeInstalledInBackground() {
        Task.detached(priority: .utility) {
            await yandexBridgeInstallCoordinator.coalesce {
                await Self.installOrRepairBridgeIfNeeded()
            }
        }
    }

    /// Patching rewrites and re-signs a third-party application, so it requires explicit
    /// consent. The answer is remembered; declining stops every future repair attempt.
    nonisolated static func ensureBridgeConsent() async -> Bool {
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
    static func presentBridgeConsentAlert() -> Bool {
        let alert = NSAlert()
        alert.messageText = "Yandex Music integration"
        alert.informativeText = "Boring Notch needs to modify Yandex Music app to enable integration. This will invalidate its code signature. Proceed?"
        alert.addButton(withTitle: "Proceed")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    nonisolated static func installOrRepairBridgeIfNeeded() async {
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
        const helperReady = await win.webContents.executeJavaScript('typeof window.__bnYmHelper === "object"');
        if (!helperReady) {
          await win.webContents.executeJavaScript(INJECT_HELPER);
        }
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
        // Never block a cooperative-pool thread in `waitUntilExit()`: bridge with a
        // continuation resumed by the termination handler.
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            proc.terminationHandler = { _ in continuation.resume() }
            do {
                try proc.run()
            } catch {
                proc.terminationHandler = nil
                continuation.resume()
            }
        }
    }
}

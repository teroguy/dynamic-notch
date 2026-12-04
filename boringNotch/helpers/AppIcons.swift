//
//  AppIcons.swift
//  boringNotch
//
//  Created by Harsh Vardhan  Goswami  on 16/08/24.
//

import SwiftUI
import AppKit

/// LaunchServices icon resolution crosses process boundaries and is far too slow to
/// run on every SwiftUI body evaluation. Cache icons and display names per bundle.
private enum AppIconCache {
    static let images = NSCache<NSString, NSImage>()
    static let displayNames = NSCache<NSString, NSString>()
}

func AppIcon(for bundleID: String) -> Image {
    let key = bundleID as NSString
    if let cached = AppIconCache.images.object(forKey: key) {
        return Image(nsImage: cached)
    }
    let workspace = NSWorkspace.shared

    if let appURL = workspace.urlForApplication(withBundleIdentifier: bundleID) {
        let appIcon = workspace.icon(forFile: appURL.path)
        AppIconCache.images.setObject(appIcon, forKey: key)
        return Image(nsImage: appIcon)
    }

    return Image(nsImage: workspace.icon(for: .applicationBundle))
}


func AppIconAsNSImage(for bundleID: String) -> NSImage? {
    let workspace = NSWorkspace.shared
    let key = bundleID as NSString

    if let cached = AppIconCache.images.object(forKey: key) {
        return cached
    }

    if let appURL = workspace.urlForApplication(withBundleIdentifier: bundleID) {
        let appIcon = workspace.icon(forFile: appURL.path)
        appIcon.size = NSSize(width: 256, height: 256)
        AppIconCache.images.setObject(appIcon, forKey: key)
        return appIcon
    }
    return nil
}

func appDisplayName(for bundleID: String) -> String {
    let key = bundleID as NSString
    if let cached = AppIconCache.displayNames.object(forKey: key) {
        return cached as String
    }
    let workspace = NSWorkspace.shared
    if let appURL = workspace.urlForApplication(withBundleIdentifier: bundleID),
       let bundle = Bundle(url: appURL) {
        let candidates = [
            bundle.localizedInfoDictionary?["CFBundleDisplayName"] as? String,
            bundle.infoDictionary?["CFBundleDisplayName"] as? String,
            bundle.localizedInfoDictionary?["CFBundleName"] as? String,
            bundle.infoDictionary?["CFBundleName"] as? String
        ]
        let name = candidates.compactMap({ $0 }).first
            ?? appURL.deletingPathExtension().lastPathComponent
        AppIconCache.displayNames.setObject(name as NSString, forKey: key)
        return name
    }
    let lower = bundleID.lowercased()
    let fallback: String
    if lower.contains("music") { fallback = "Apple Music" }
    else if lower.contains("spotify") { fallback = "Spotify" }
    else if lower.contains("safari") { fallback = "Safari" }
    else if lower.contains("chrome") { fallback = "Chrome" }
    else if lower.contains("youtube") { fallback = "YouTube Music" }
    else if lower.contains("telegram") { fallback = "Telegram" }
    else { fallback = "Music" }
    AppIconCache.displayNames.setObject(fallback as NSString, forKey: key)
    return fallback
}


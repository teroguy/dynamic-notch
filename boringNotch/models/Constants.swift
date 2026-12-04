//
//  Constants.swift
//  boringNotch
//
//  Created by Richard Kunkli on 2024. 10. 17..
//

import SwiftUI
import Defaults

private let availableDirectories = FileManager
    .default
    .urls(for: .documentDirectory, in: .userDomainMask)
let documentsDirectory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
    ?? FileManager.default.temporaryDirectory
let bundleIdentifier = Bundle.main.bundleIdentifier ?? "theboringteam.boringnotch"
let appVersion = "\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "") (\(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""))"

let temporaryDirectory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
    ?? FileManager.default.temporaryDirectory
let spacing: CGFloat = 16

struct CustomVisualizer: Codable, Hashable, Equatable, Defaults.Serializable {
    let UUID: UUID
    var name: String
    var url: URL
    var speed: CGFloat = 1.0
}

enum CalendarSelectionState: Codable, Defaults.Serializable {
    case all
    case selected(Set<String>)
}

enum HideNotchOption: String, Defaults.Serializable {
    case always
    case nowPlayingOnly
    case never
}

// Define notification names at file scope
extension Notification.Name {
    static let mediaControllerChanged = Notification.Name("mediaControllerChanged")
}

// Media controller types for selection in settings
enum MediaControllerType: String, CaseIterable, Identifiable, Defaults.Serializable {
    case nowPlaying = "Now Playing"
    case appleMusic = "Apple Music"
    case spotify = "Spotify"
    case youtubeMusic = "YouTube Music"
    
    var id: String { self.rawValue }
}

// Sneak peek styles for selection in settings
enum SneakPeekStyle: String, CaseIterable, Identifiable, Defaults.Serializable {
    case standard = "Default"
    case inline = "Inline"
    
    var id: String { self.rawValue }
}

// Action to perform when Option (⌥) is held while pressing media keys
enum OptionKeyAction: String, CaseIterable, Identifiable, Defaults.Serializable {
    case openSettings = "Open System Settings"
    case showHUD = "Show HUD"
    case none = "No Action"

    var id: String { self.rawValue }
}

extension Defaults.Keys {
    // MARK: General
    static let menubarIcon = Key<Bool>("menubarIcon", default: true)
    static let showOnAllDisplays = Key<Bool>("showOnAllDisplays", default: false)
    static let automaticallySwitchDisplay = Key<Bool>("automaticallySwitchDisplay", default: true)
    static let releaseName = Key<String>("releaseName", default: "Flying Rabbit 🐇🪽")
    
    // MARK: Behavior
    static let minimumHoverDuration = Key<TimeInterval>("minimumHoverDuration", default: 0.3)
    static let enableHaptics = Key<Bool>("enableHaptics", default: true)
    static let openNotchOnHover = Key<Bool>("openNotchOnHover", default: true)
    static let notchHeightMode = Key<WindowHeightMode>(
        "notchHeightMode",
        default: WindowHeightMode.matchRealNotchSize
    )
    static let nonNotchHeightMode = Key<WindowHeightMode>(
        "nonNotchHeightMode",
        default: WindowHeightMode.matchMenuBar
    )
    static let nonNotchHeight = Key<CGFloat>("nonNotchHeight", default: 32)
    static let notchHeight = Key<CGFloat>("notchHeight", default: 32)
    static let openLastTabByDefault = Key<Bool>("openLastTabByDefault", default: false)
    static let showOnLockScreen = Key<Bool>("showOnLockScreen", default: false)
    static let hideFromScreenRecording = Key<Bool>("hideFromScreenRecording", default: false)
    
    // MARK: Appearance
    static let musicLiveActivityEnabled = Key<Bool>("musicLiveActivityEnabled", default: true)
    static let showMirror = Key<Bool>("showMirror", default: false)
    static let mirrorShape = Key<MirrorShapeEnum>("mirrorShape", default: MirrorShapeEnum.rectangle)
    static let settingsIconInNotch = Key<Bool>("settingsIconInNotch", default: true)
    // TODO: Wire to UI
    static let lightingEffect = Key<Bool>("lightingEffect", default: true)
    static let enableShadow = Key<Bool>("enableShadow", default: true)
    static let cornerRadiusScaling = Key<Bool>("cornerRadiusScaling", default: true)

    static let showNotHumanFace = Key<Bool>("showNotHumanFace", default: false)
    // TODO: Wire to UI
    static let showCalendar = Key<Bool>("showCalendar", default: false)
    // TODO: Wire to UI
    static let hideCompletedReminders = Key<Bool>("hideCompletedReminders", default: true)
    static let sliderColor = Key<SliderColorEnum>(
        "sliderUseAlbumArtColor",
        default: SliderColorEnum.white
    )
    static let playerColorTinting = Key<Bool>("playerColorTinting", default: true)
    static let useMusicVisualizer = Key<Bool>("useMusicVisualizer", default: true)
    static let customVisualizers = Key<[CustomVisualizer]>("customVisualizers", default: [])
    static let selectedVisualizer = Key<CustomVisualizer?>("selectedVisualizer", default: nil)
    
    // MARK: Gestures
    static let enableGestures = Key<Bool>("enableGestures", default: true)
    static let closeGestureEnabled = Key<Bool>("closeGestureEnabled", default: true)
    static let gestureSensitivity = Key<CGFloat>("gestureSensitivity", default: 100.0)
    
    // MARK: Media playback
    static let coloredSpectrogram = Key<Bool>("coloredSpectrogram", default: true)
    static let enableSneakPeek = Key<Bool>("enableSneakPeek", default: false)
    static let sneakPeekStyles = Key<SneakPeekStyle>("sneakPeekStyles", default: .standard)
    static let waitInterval = Key<Double>("waitInterval", default: 3)
    // TODO: Wire to UI
    static let enableLyrics = Key<Bool>("enableLyrics", default: false)
    // TODO: Wire to UI
    static let musicControlSlots = Key<[MusicControlButton]>(
        "musicControlSlots",
        default: MusicControlButton.defaultLayout
    )
    
    // MARK: Battery
    static let showPowerStatusNotifications = Key<Bool>("showPowerStatusNotifications", default: true)
    static let showBatteryIndicator = Key<Bool>("showBatteryIndicator", default: true)
    static let showBatteryPercentage = Key<Bool>("showBatteryPercentage", default: true)
    static let showPowerStatusIcons = Key<Bool>("showPowerStatusIcons", default: true)
    

    // MARK: HUD
    static let hudReplacement = Key<Bool>("hudReplacement", default: false)
    static let inlineHUD = Key<Bool>("inlineHUD", default: false)
    static let enableGradient = Key<Bool>("enableGradient", default: false)
    static let systemEventIndicatorShadow = Key<Bool>("systemEventIndicatorShadow", default: false)
    static let systemEventIndicatorUseAccent = Key<Bool>("systemEventIndicatorUseAccent", default: false)
    static let showOpenNotchHUD = Key<Bool>("showOpenNotchHUD", default: true)
    static let showOpenNotchHUDPercentage = Key<Bool>("showOpenNotchHUDPercentage", default: true)
    static let showClosedNotchHUDPercentage = Key<Bool>("showClosedNotchHUDPercentage", default: false)
    // Option key modifier behaviour for media keys
    static let optionKeyAction = Key<OptionKeyAction>("optionKeyAction", default: OptionKeyAction.openSettings)
    
    // MARK: Mouse
    static let mouseInvertScrollVertical = Key<Bool>("mouseInvertScrollVertical", default: false)
    static let mouseInvertScrollHorizontal = Key<Bool>("mouseInvertScrollHorizontal", default: false)
    static let mouseSmoothScrollEnabled = Key<Bool>("mouseSmoothScrollEnabled", default: false)
    static let mouseSmoothScrollStep = Key<Int>("mouseSmoothScrollStep", default: ScrollWheelMath.defaultStep)
    static let mouseSmoothScrollResponse = Key<Int>("mouseSmoothScrollResponse", default: ScrollWheelMath.defaultResponse)
    static let mouseSmoothScrollCoast = Key<Int>("mouseSmoothScrollCoast", default: ScrollWheelMath.defaultCoast)
    static let mouseLinearScrollEnabled = Key<Bool>("mouseLinearScrollEnabled", default: false)
    static let mouseLinearScrollLines = Key<Int>("mouseLinearScrollLines", default: ScrollWheelMath.defaultLinesPerNotch)
    static let mouseDisableAcceleration = Key<Bool>("mouseDisableAcceleration", default: false)
    static let mouseAutoExcludeGames = Key<Bool>("mouseAutoExcludeGames", default: true)
    static let mouseExcludedApps = Key<[String]>("mouseExcludedApps", default: [
        "com.gaijinent.WarThunder",
        "com.gaijinent.WarThunderDL"
    ])

    // MARK: Shelf
    static let boringShelf = Key<Bool>("boringShelf", default: true)
    static let openShelfByDefault = Key<Bool>("openShelfByDefault", default: false)
    static let quickShareProvider = Key<String>("quickShareProvider", default: QuickShareProvider.defaultProvider.id)
    static let copyOnDrag = Key<Bool>("copyOnDrag", default: false)
    static let autoRemoveShelfItems = Key<Bool>("autoRemoveShelfItems", default: false)
    static let expandedDragDetection = Key<Bool>("expandedDragDetection", default: true)
    
    // MARK: Calendar
    static let calendarSelectionState = Key<CalendarSelectionState>("calendarSelectionState", default: .all)
    static let hideAllDayEvents = Key<Bool>("hideAllDayEvents", default: false)
    
    // MARK: Fullscreen Media Detection
    static let hideNotchOption = Key<HideNotchOption>("hideNotchOption", default: .nowPlayingOnly)
    
    // MARK: Media Controller
    static let mediaController = Key<MediaControllerType>("mediaController", default: defaultMediaController)
    
    // MARK: Advanced Settings
    static let useCustomAccentColor = Key<Bool>("useCustomAccentColor", default: false)
    static let customAccentColorData = Key<Data?>("customAccentColorData", default: nil)
    // Show or hide the title bar
    static let hideTitleBar = Key<Bool>("hideTitleBar", default: true)
    
    // Default media controller seed. This runs while `Defaults.Keys` initialize, so it
    // must stay nonisolated and may not touch `MusicManager.shared` (a `@MainActor`
    // singleton). Use the last result of the MediaRemote probe when it is already known;
    // otherwise keep the historical `.nowPlaying` seed. Once the probe resolves,
    // `MusicManager.setActiveControllerBasedOnPreference()` switches to Apple Music if
    // Now Playing is unavailable, so a stale seed is corrected immediately.
    static var defaultMediaController: MediaControllerType {
        if MediaChecker.lastKnownDeprecation == true {
            return .appleMusic
        } else {
            return .nowPlaying
        }
    }

    static let didClearLegacyURLCacheV1 = Key<Bool>("didClearLegacyURLCache_v1", default: false)

    // MARK: AI Coding Agents
    static let enableAgentIntegration = Key<Bool>("enableAgentIntegration", default: true)
    static let agentLiveActivityEnabled = Key<Bool>("agentLiveActivityEnabled", default: true)
    static let autoOpenNotchOnApproval = Key<Bool>("autoOpenNotchOnApproval", default: true)
    static let playAgentNotificationSound = Key<Bool>("playAgentNotificationSound", default: true)
    /// Opt-in gate for Antigravity tools other than read-only operations. Antigravity
    /// IDE Turbo/Review mode is internal and not observable from hook subprocesses, so
    /// forcing approvals by default would prompt for operations the IDE already allowed.
    static let antigravityRequireToolApproval = Key<Bool>(
        "antigravityRequireToolApproval",
        default: false
    )
    /// Stage-3 migration: V2 forced this on; reset existing installs to the opt-in default.
    static let didMigrateAntigravityApprovalDefaultV2 = Key<Bool>(
        "didMigrateAntigravityApprovalDefaultV2",
        default: false
    )

    // MARK: Samsung Galaxy Buds (Budsy integration)
    static let enableGalaxyBudsIntegration = Key<Bool>(
        "enableGalaxyBudsIntegration",
        default: true
    )
    static let budsAutoConnect = Key<Bool>("budsAutoConnect", default: true)
    static let budsShowConnectNotification = Key<Bool>(
        "budsShowConnectNotification",
        default: true
    )
    static let budsSavedAddress = Key<String?>("budsSavedAddress", default: nil)
    static let budsSavedModelRaw = Key<String?>("budsSavedModelRaw", default: nil)
    static let budsCustomEqBands = Key<[Int]>(
        "budsCustomEqBands",
        default: Array(repeating: 0, count: 9)
    )
}

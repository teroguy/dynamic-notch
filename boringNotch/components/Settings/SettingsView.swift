//
//  SettingsView.swift
//  boringNotch
//
//  Created by Richard Kunkli on 07/08/2024.
//

import AVFoundation
import ApplicationServices
import Defaults
import EventKit
import KeyboardShortcuts
import LaunchAtLogin
import SwiftUI
import SwiftUIIntrospect

struct SettingsView: View {
    @State private var selectedTab = "General"
    @State private var accentColorUpdateTrigger = UUID()

    var body: some View {
        NavigationSplitView {
            List(selection: $selectedTab) {
                NavigationLink(value: "General") {
                    Label(String(localized: "General"), systemImage: "gear")
                }
                NavigationLink(value: "Appearance") {
                    Label(String(localized: "Appearance"), systemImage: "eye")
                }
                NavigationLink(value: "Media") {
                    Label(String(localized: "Media"), systemImage: "play.laptopcomputer")
                }
                NavigationLink(value: "Calendar") {
                    Label(String(localized: "Calendar"), systemImage: "calendar")
                }
                NavigationLink(value: "HUD") {
                    Label(String(localized: "HUDs"), systemImage: "dial.medium.fill")
                }
                NavigationLink(value: "Battery") {
                    Label(String(localized: "Battery"), systemImage: "battery.100.bolt")
                }
                NavigationLink(value: "Shelf") {
                    Label(String(localized: "Shelf"), systemImage: "books.vertical")
                }
                NavigationLink(value: "Mouse") {
                    Label("Мышь", systemImage: "computermouse")
                }
                NavigationLink(value: "Agents") {
                    Label(String(localized: "AI Agents"), systemImage: "sparkles")
                }
                NavigationLink(value: "Buds") {
                    Label("Galaxy Buds", systemImage: "airpodspro")
                }
                NavigationLink(value: "Shortcuts") {
                    Label(String(localized: "Shortcuts"), systemImage: "keyboard")
                }
                NavigationLink(value: "Advanced") {
                    Label(String(localized: "Advanced"), systemImage: "gearshape.2")
                }
                NavigationLink(value: "About") {
                    Label(String(localized: "About"), systemImage: "info.circle")
                }
            }
            .listStyle(SidebarListStyle())
            .tint(.effectiveAccent)
            .toolbar(removing: .sidebarToggle)
            .navigationSplitViewColumnWidth(200)
        } detail: {
            Group {
                switch selectedTab {
                case "General":
                    GeneralSettings()
                case "Appearance":
                    Appearance()
                case "Media":
                    Media()
                case "Calendar":
                    CalendarSettings()
                case "HUD":
                    HUD()
                case "Battery":
                    Charge()
                case "Shelf":
                    Shelf()
                case "Mouse":
                    MouseSettingsView()
                case "Agents":
                    AgentSettingsView()
                case "Buds":
                    BudsSettingsView()
                case "Shortcuts":
                    Shortcuts()
                case "Extensions":
                    GeneralSettings()
                case "Advanced":
                    Advanced()
                case "About":
                    About()
                default:
                    GeneralSettings()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .navigationSplitViewStyle(.balanced)
        .toolbar(removing: .sidebarToggle)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Text("")
                    .frame(width: 0, height: 0)
                    .accessibilityHidden(true)
            }
        }
        .formStyle(.grouped)
        .frame(width: 700)
        .background(Color(NSColor.windowBackgroundColor))
        .tint(.effectiveAccent)
        .id(accentColorUpdateTrigger)
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("AccentColorChanged"))) { _ in
            accentColorUpdateTrigger = UUID()
        }
        .onAppear {
            if let pending = SettingsWindowController.shared.consumePendingTab() {
                selectedTab = pending
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("OpenSettingsTab"))) { notification in
            if let tab = notification.object as? String {
                selectedTab = tab
                _ = SettingsWindowController.shared.consumePendingTab()
            }
        }
    }
}

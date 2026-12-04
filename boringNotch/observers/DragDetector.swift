//
//  DragDetector.swift
//  boringNotch
//
//  Created by Alexander on 2025-11-20.
//

import Cocoa
import UniformTypeIdentifiers

/// Tracks drag-and-drop globally with a single set of NSEvent monitors, for every
/// display at once. One detector per screen used to install 3 global monitors per
/// display and multiplied pasteboard IPC on every drag.
final class DragDetector {

    // MARK: - Callbacks

    typealias VoidCallback = () -> Void
    typealias RegionCallback = (_ screenUUID: String) -> Void
    typealias PositionCallback = (_ globalPoint: CGPoint) -> Void

    /// Fired when a content drag enters the notch region of `screenUUID`.
    var onDragEntersNotchRegion: RegionCallback?
    var onDragExitsNotchRegion: RegionCallback?
    var onDragMove: PositionCallback?


    private var mouseDownGlobalMonitor: Any?
    private var mouseDraggedMonitor: Any?
    private var mouseUpGlobalMonitor: Any?
    private var mouseDownLocalMonitor: Any?
    private var mouseUpLocalMonitor: Any?

    private var pasteboardChangeCount: Int = -1
    private var isDragging: Bool = false
    private var isContentDragging: Bool = false
    private var enteredScreenUUID: String?

    /// UUID -> notch region, on each display.
    private var notchRegions: [String: CGRect]
    private let dragPasteboard = NSPasteboard(name: .drag)

    init(notchRegions: [String: CGRect] = [:]) {
        self.notchRegions = notchRegions
    }

    /// Updates the tracked regions (display layout or notch size changed).
    func updateRegions(_ regions: [String: CGRect]) {
        notchRegions = regions
        if let entered = enteredScreenUUID, notchRegions[entered] == nil {
            enteredScreenUUID = nil
        }
    }

    // MARK: - Private Helpers

    /// Checks if the drag pasteboard contains valid content types that can be dropped on the shelf
    private func hasValidDragContent() -> Bool {
        let validTypes: [NSPasteboard.PasteboardType] = [
            .fileURL,
            NSPasteboard.PasteboardType(UTType.url.identifier),
            .string
        ]
        return dragPasteboard.types?.contains(where: validTypes.contains) ?? false
    }

    private func resetDragState() {
        isDragging = false
        isContentDragging = false
        if let entered = enteredScreenUUID {
            enteredScreenUUID = nil
            onDragExitsNotchRegion?(entered)
        }
        pasteboardChangeCount = -1
    }

    func startMonitoring() {
        stopMonitoring()

        // Track pasteboard to detect content drag
        mouseDownGlobalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown]) { [weak self] _ in
            guard let self = self else { return }
            self.pasteboardChangeCount = self.dragPasteboard.changeCount
            self.isDragging = true
            self.isContentDragging = false
            self.enteredScreenUUID = nil
        }

        // Track drag movement and notch region intersection
        mouseDraggedMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDragged]) { [weak self] event in
            guard let self = self else { return }
            guard self.isDragging else { return }

            let newContent = self.dragPasteboard.changeCount != self.pasteboardChangeCount

            // Detect if actual content is being dragged AND it's valid content
            if newContent && !self.isContentDragging && self.hasValidDragContent() {
                self.isContentDragging = true
            }

            // Only process position when content is being dragged
            if self.isContentDragging {
                let mouseLocation = NSEvent.mouseLocation
                self.onDragMove?(mouseLocation)

                // Track notch region entry/exit across all displays
                let containing = self.notchRegions.first { $0.value.contains(mouseLocation) }?.key
                if containing != self.enteredScreenUUID {
                    if let entered = self.enteredScreenUUID {
                        self.onDragExitsNotchRegion?(entered)
                    }
                    self.enteredScreenUUID = containing
                    if let id = containing {
                        self.onDragEntersNotchRegion?(id)
                    }
                }
            }
        }

        mouseUpGlobalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseUp]) { [weak self] _ in
            self?.resetDragState()
        }

        // A drop that finishes inside Boring Notch's own window is not delivered to the
        // global monitor, so also observe local events to clear stale drag state.
        mouseDownLocalMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown]) { [weak self] event in
            self?.resetDragState()
            return event
        }
        mouseUpLocalMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseUp]) { [weak self] event in
            self?.resetDragState()
            return event
        }
    }

    func stopMonitoring() {
        [mouseDownGlobalMonitor, mouseDraggedMonitor, mouseUpGlobalMonitor,
         mouseDownLocalMonitor, mouseUpLocalMonitor].forEach { monitor in
            if let monitor = monitor {
                NSEvent.removeMonitor(monitor)
            }
        }
        mouseDownGlobalMonitor = nil
        mouseDraggedMonitor = nil
        mouseUpGlobalMonitor = nil
        mouseDownLocalMonitor = nil
        mouseUpLocalMonitor = nil
        isDragging = false
        isContentDragging = false
        enteredScreenUUID = nil
    }

    deinit {
        stopMonitoring()
    }
}

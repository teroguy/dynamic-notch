//
//  BudsStatus.swift
//  boringNotch
//
//  Adapted from vedatkilic/budsy (https://github.com/vedatkilic/budsy), MIT License.
//  Copyright (c) 2025 Vedat Kılıç
//
//  Permission is hereby granted, free of charge, to any person obtaining a copy
//  of this software and associated documentation files (the "Software"), to deal
//  in the Software without restriction, including without limitation the rights
//  to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
//  copies of the Software, and to permit persons to whom the Software is
//  furnished to do so, subject to the following conditions:
//
//  The above copyright notice and this permission notice shall be included in
//  all copies or substantial portions of the Software.
//
//  THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND.
//

import Foundation

/// Value snapshot of the earbuds. Deliberately a struct held by `@Published` on
/// `BudsManager`: mutating a nested class would not notify SwiftUI observers.
struct BudsStatus: Equatable, Sendable {
    var batteryLeft: Int = 0
    var batteryRight: Int = 0
    var batteryCase: Int = 0

    var isLeftCharging: Bool = false
    var isRightCharging: Bool = false

    var isLeftWearing: Bool = false
    var isRightWearing: Bool = false

    var placementLeft: Placement = .unknown
    var placementRight: Placement = .unknown

    var isCoupled: Bool = false
    var mainConnection: MainConnection = .right

    var ambientSoundEnabled: Bool = false
    var ambientSoundVolume: Int = 0
    var ambientVoiceFocus: Bool = false

    var noiseControlMode: NoiseControlMode = .off

    var ancLevel: Int = 0
    var ncWithOneEarbud: Bool = false
    var ambientCustomEnabled: Bool = false
    var ambientCustomLeft: Int = 1
    var ambientCustomRight: Int = 1
    var ambientTone: Int = 1
    var detectConversations: Bool = false
    var detectConversationsDuration: Int = 0
    var sidetone: Bool = false
    var ambientDuringCalls: Bool = false

    var touchHoldLeft: TouchHoldAction = .noiseControl
    var touchHoldRight: TouchHoldAction = .noiseControl
    var noiseCycleLeft: NoiseControlCycle = .ancAmbient
    var noiseCycleRight: NoiseControlCycle = .ancAmbient

    var softwareVersion: String = ""
    var serialLeft: String = ""
    var serialRight: String = ""
    var fitLeft: FitResult = .unknown
    var fitRight: FitResult = .unknown

    var seamlessConnectionEnabled: Bool = false

    var equalizerPreset: EqualizerPreset = .off
    var customEqualizerBands: [Int] = Array(repeating: 0, count: 9)
    var customEqualizerEnabled: Bool = false
    var presetEqualizerCurves: [[Int]] = []
    var touchpadLocked: Bool = false

    var deviceColor: DeviceColor = .black

    enum FitResult: Int, Sendable, Equatable {
        case bad = 0
        case good = 1
        case failed = 2
        case unknown = 99

        var displayName: String {
            switch self {
            case .bad: "Поправьте"
            case .good: "Хорошо"
            case .failed: "Ошибка"
            case .unknown: "—"
            }
        }
    }

    enum Placement: Int, Sendable, Equatable {
        case unknown = 0
        case wearing = 1
        case notWearing = 2
        case inCase = 3
        case inClosedCase = 4

        var isInCase: Bool { self == .inCase || self == .inClosedCase }
    }

    enum MainConnection: Int, Sendable, Equatable {
        case right = 0
        case left = 1
    }

    enum DeviceColor: Int, Sendable, Equatable {
        case black = 0
        case white = 1
        case pink = 2
        case blue = 3
        case gold = 4
        case gray = 5
        case green = 6
        case purple = 7
        case violet = 8
        case silver = 9

        var displayName: String {
            switch self {
            case .black: "Black"
            case .white: "White"
            case .pink: "Pink"
            case .blue: "Blue"
            case .gold: "Gold"
            case .gray: "Gray"
            case .green: "Green"
            case .purple: "Purple"
            case .violet: "Violet"
            case .silver: "Silver"
            }
        }
    }
}

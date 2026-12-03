//
//  BudsMessageId.swift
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

/// Samsung Galaxy Buds SPP message identifiers.
/// FOTA ids (185…190) are intentionally omitted: Boring Notch does not ship a
/// firmware updater.
enum BudsMessageId: UInt8, Sendable {
    case resp = 81
    case reset = 80

    case debugGetAllData = 38
    case debugBuildInfo = 40
    case debugSerialNumber = 41

    case statusUpdated = 96
    case extendedStatusUpdated = 97

    // Buds → host: full EQ preset band-curve table plus stored custom gains.
    case customEqualizeRecv = 105

    case setAmbientMode = 128
    case ambientVolume = 132
    case equalizer = 134
    case managerInfo = 136
    case setTouchAndHoldNoiseControls = 121
    case lockTouchpad = 144
    case setTouchpadOption = 146

    case setCallPathControl = 110
    case setAncWithOneEarbud = 111
    case setDetectConversations = 122
    case setDetectConversationsDuration = 123
    case customizeAmbientSound = 130
    case noiseReductionLevel = 131
    case setSidetone = 139

    case findMyEarbudsStart = 160
    case findMyEarbudsStop = 161
    case muteEarbud = 162
    case findMyEarbudsOnWearingStart = 166

    case checkFitOfEarbuds = 157
    case checkFitResult = 158

    case updateTime = 167
    case noiseControlsUpdate = 119
    case noiseControls = 120
    case pairingMode = 114

    // Multipoint: wire value inverted (0 = enabled, 1 = disabled).
    case setSeamlessConnection = 175

    // Custom 9-band equalizer (Buds3/4 Pro).
    case customEqualize = 137
}

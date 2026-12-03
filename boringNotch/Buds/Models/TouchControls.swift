//
//  TouchControls.swift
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
//  THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
//  IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
//  FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
//  AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
//  LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
//  OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
//  THE SOFTWARE.
//
//

import Foundation

enum TouchHoldAction: Int, CaseIterable, Identifiable, Sendable, Equatable {
    case voiceAssistant = 1
    case noiseControl = 2
    case volume = 3
    case spotify = 4

    var id: Int { rawValue }

    var displayName: String {
        switch self {
        case .voiceAssistant: "Voice assistant"
        case .noiseControl: "Noise control"
        case .volume: "Volume"
        case .spotify: "Spotify"
        }
    }
}

enum NoiseControlCycle: Int, CaseIterable, Identifiable, Sendable, Equatable {
    case ancAmbient = 0x08
    case ancOff = 0x0C
    case ambientOff = 0x04

    var id: Int { rawValue }

    var displayName: String {
        switch self {
        case .ancAmbient: "ANC / Ambient"
        case .ancOff: "ANC / Off"
        case .ambientOff: "Ambient / Off"
        }
    }
}

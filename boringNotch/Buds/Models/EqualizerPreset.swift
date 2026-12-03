//
//  EqualizerPreset.swift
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

enum EqualizerPreset: Int, CaseIterable, Identifiable, Sendable, Equatable {
    case off = 0
    case bassBoost = 1
    case soft = 2
    case dynamic = 3
    case clear = 4
    case trebleBoost = 5
    case custom = 6

    var id: Int { rawValue }

    var displayName: String {
        switch self {
        case .off: "Normal"
        case .bassBoost: "Bass Boost"
        case .soft: "Soft"
        case .dynamic: "Dynamic"
        case .clear: "Clear"
        case .trebleBoost: "Treble Boost"
        case .custom: "Custom"
        }
    }

    var iconName: String {
        switch self {
        case .off: "slider.horizontal.3"
        case .bassBoost: "speaker.wave.3"
        case .soft: "cloud"
        case .dynamic: "bolt"
        case .clear: "sparkles"
        case .trebleBoost: "speaker.wave.1"
        case .custom: "slider.vertical.3"
        }
    }
}

//
//  BudsModel.swift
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

enum BudsModel: String, CaseIterable, Identifiable, Sendable, Equatable {
    case buds = "Galaxy Buds"
    case budsPlus = "Galaxy Buds+"
    case budsLive = "Galaxy Buds Live"
    case budsPro = "Galaxy Buds Pro"
    case buds2 = "Galaxy Buds2"
    case buds2Pro = "Galaxy Buds2 Pro"
    case budsFe = "Galaxy Buds FE"
    case budsCore = "Galaxy Buds Core"
    case buds3 = "Galaxy Buds3"
    case buds3Pro = "Galaxy Buds3 Pro"
    case buds3Fe = "Galaxy Buds3 FE"
    case buds4 = "Galaxy Buds4"
    case buds4Pro = "Galaxy Buds4 Pro"

    var id: String { rawValue }

    /// Best-effort inference from the Bluetooth advertised name. More specific
    /// names are matched first so "Buds4 Pro" wins over "Buds4".
    static func detect(from name: String) -> BudsModel? {
        let normalized = name.lowercased().replacingOccurrences(of: " ", with: "")
        let table: [(needle: String, model: BudsModel)] = [
            ("buds4pro", .buds4Pro),
            ("buds4", .buds4),
            ("buds3fe", .buds3Fe),
            ("buds3pro", .buds3Pro),
            ("buds3", .buds3),
            ("buds2pro", .buds2Pro),
            ("buds2", .buds2),
            ("budspro", .budsPro),
            ("budslive", .budsLive),
            ("budsfe", .budsFe),
            ("budscore", .budsCore),
            ("buds+", .budsPlus),
            ("budsplus", .budsPlus),
            ("buds", .buds),
        ]
        for entry in table where normalized.contains(entry.needle) {
            return entry.model
        }
        return nil
    }

    enum ServiceUUID {
        static let legacy = "00001102-0000-1000-8000-00805f9b34fd"
        static let standard = "00001101-0000-1000-8000-00805f9b34fb"
        static let modern = "2e73a4ad-332d-41fc-90e2-16bef06523f2"
        static let alternative = "f8620674-a1ed-41ab-a8b9-de9ad655729d"
    }

    var serviceUUID: String {
        switch self {
        case .buds: ServiceUUID.legacy
        case .budsPlus, .budsLive, .budsPro: ServiceUUID.standard
        default: ServiceUUID.modern
        }
    }

    var serviceUUIDCandidates: [String] {
        let fallbacks = [
            ServiceUUID.modern, ServiceUUID.standard,
            ServiceUUID.alternative, ServiceUUID.legacy,
        ]
        var candidates = [serviceUUID]
        for uuid in fallbacks where !candidates.contains(uuid) {
            candidates.append(uuid)
        }
        return candidates
    }

    var usesLegacyProtocol: Bool { self == .buds }

    var supportsANC: Bool {
        switch self {
        case .budsPro, .buds2, .buds2Pro, .budsFe, .budsCore, .buds3, .buds3Pro, .buds3Fe, .buds4, .buds4Pro:
            true
        default:
            false
        }
    }

    var supportsAncStrength: Bool {
        switch self {
        case .buds2, .budsFe, .budsCore: false
        default: supportsANC
        }
    }

    var supportsCaseBattery: Bool { self != .buds }

    var supportsAdaptiveANC: Bool {
        switch self {
        case .buds3Pro, .buds4Pro: true
        default: false
        }
    }

    var listenModes: [NoiseControlMode] {
        supportsAdaptiveANC ? [.off, .ambient, .adaptive, .anc] : [.off, .ambient, .anc]
    }

    var ancLevelCount: Int {
        switch self {
        case .buds3Pro, .buds4Pro: 5
        default: 2
        }
    }

    var supportsDetectConversations: Bool {
        switch self {
        case .budsPro, .buds2Pro, .buds3Pro, .buds4Pro: true
        default: false
        }
    }

    var supportsSeamlessConnection: Bool {
        switch self {
        case .buds, .budsPlus: false
        default: true
        }
    }

    var supportsCustomEqualizer: Bool {
        switch self {
        case .buds3Pro, .buds3Fe, .buds4, .buds4Pro: true
        default: false
        }
    }

    var maxAmbientVolume: Int {
        switch self {
        case .buds: 5
        default: 4
        }
    }

    var iconName: String { "airpodspro" }
}

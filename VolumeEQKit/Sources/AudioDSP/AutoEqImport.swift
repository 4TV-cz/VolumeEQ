import Foundation

/// Parses parametric EQ profiles in the AutoEq / Equalizer APO text format, for example:
///
///     Preamp: -6.2 dB
///     Filter 1: ON LSC Fc 105 Hz Gain 5.5 dB Q 0.70
///     Filter 2: ON PK Fc 2600 Hz Gain -3.1 dB Q 1.41
///     Filter 3: ON HSC Fc 10000 Hz Gain -2.0 dB Q 0.70
///
/// Headphone correction profiles for thousands of models: https://github.com/jaakkopasanen/AutoEq
public enum AutoEqImport {
    public enum ParseError: Error, CustomStringConvertible, Equatable {
        case noFilters
        case invalidLine(number: Int, text: String)
        case unsupportedFilter(number: Int, type: String)

        public var description: String {
            switch self {
            case .noFilters: "The file contains no enabled filters."
            case .invalidLine(let number, let text): "Line \(number) could not be read: \(text)"
            case .unsupportedFilter(let number, let type): "Line \(number): filter type \(type) is not supported."
            }
        }
    }

    public static func parse(_ text: String, name: String? = nil) throws -> EqualizerSettings {
        var preamp = 0.0
        var bands: [EqualizerBand] = []

        for (index, rawLine) in text.split(whereSeparator: \.isNewline).enumerated() {
            let number = index + 1
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let tokens = line.split(whereSeparator: \.isWhitespace).map(String.init)

            if tokens.first?.lowercased() == "preamp:" {
                guard tokens.count >= 2, let value = Double(tokens[1]) else {
                    throw ParseError.invalidLine(number: number, text: line)
                }
                preamp = value
                continue
            }
            guard tokens.first?.lowercased() == "filter" else { continue } // ignore other directives
            guard let state = tokens.firstIndex(where: { $0 == "ON" || $0 == "OFF" }), state + 1 < tokens.count else {
                throw ParseError.invalidLine(number: number, text: line)
            }
            if tokens[state] == "OFF" { continue }

            let typeToken = tokens[state + 1].uppercased()
            let type: FilterType
            switch typeToken {
            case "PK", "PEQ": type = .peaking
            case "LS", "LSC": type = .lowShelf
            case "HS", "HSC": type = .highShelf
            case "LP", "LPQ": type = .lowPass
            case "HP", "HPQ": type = .highPass
            default: throw ParseError.unsupportedFilter(number: number, type: typeToken)
            }

            func value(after key: String) -> Double? {
                guard let i = tokens.firstIndex(where: { $0.caseInsensitiveCompare(key) == .orderedSame }),
                      i + 1 < tokens.count else { return nil }
                return Double(tokens[i + 1])
            }
            guard let frequency = value(after: "Fc") else {
                throw ParseError.invalidLine(number: number, text: line)
            }
            let gain = value(after: "Gain") ?? 0
            let q = value(after: "Q") ?? (type == .peaking ? EqualizerSettings.graphicQ : 0.707)
            bands.append(EqualizerBand(type: type, frequency: frequency, gain: gain, q: q))
        }

        guard !bands.isEmpty else { throw ParseError.noFilters }
        return EqualizerSettings(
            isEnabled: true,
            preamp: preamp,
            // Like every other curve, an import changes only its bands; the file's preamp is kept as the manual
            // value (switch automatic headroom off to use it).
            isAutoPreampEnabled: true,
            bands: bands,
            presetName: name
        )
    }
}

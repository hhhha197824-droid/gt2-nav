import Foundation
import CoreLocation
import MapKit

struct ParsedDestination {
    let coordinate: CLLocationCoordinate2D
    let title: String
}

enum LinkParserError: LocalizedError {
    case emptyInput
    case cannotFindLocation

    var errorDescription: String? {
        switch self {
        case .emptyInput:
            return "Bạn chưa dán link Google Maps hoặc nhập địa chỉ."
        case .cannotFindLocation:
            return "Không đọc được tọa độ từ nội dung này. Hãy thử sao chép lại link địa điểm trên Google Maps hoặc gõ tên đường."
        }
    }
}

final class GoogleMapsLinkParser {
    static func resolve(input rawInput: String, near userLocation: CLLocation?) async throws -> ParsedDestination {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw LinkParserError.emptyInput
        }

        if let coord = extractRawLatLng(from: trimmed) {
            return ParsedDestination(coordinate: coord, title: "Điểm đến đã chọn")
        }

        if let url = extractFirstURL(from: trimmed) {
            if let coord = extractCoordinateFromURLString(url.absoluteString) {
                return ParsedDestination(coordinate: coord, title: extractPlaceName(from: trimmed, url: url))
            }

            let (finalURL, htmlBody) = try await followRedirects(url: url)
            if let coord = extractCoordinateFromURLString(finalURL.absoluteString) {
                return ParsedDestination(coordinate: coord, title: extractPlaceName(from: trimmed, url: finalURL))
            }
            if let body = htmlBody, let coord = extractCoordinateFromURLString(body) {
                return ParsedDestination(coordinate: coord, title: extractPlaceName(from: trimmed, url: finalURL))
            }
        }

        if let searched = try await searchPlace(query: trimmed, near: userLocation) {
            return searched
        }

        throw LinkParserError.cannotFindLocation
    }

    private static func extractFirstURL(from text: String) -> URL? {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else {
            return nil
        }
        let range = NSRange(text.startIndex..., in: text)
        let match = detector.firstMatch(in: text, options: [], range: range)
        return match?.url
    }

    private static func followRedirects(url: URL) async throws -> (URL, String?) {
        var request = URLRequest(url: url)
        request.timeoutInterval = 12
        request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X)", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        let finalURL = response.url ?? url
        let html = String(data: data, encoding: .utf8)
        return (finalURL, html)
    }

    private static func extractRawLatLng(from text: String) -> CLLocationCoordinate2D? {
        let pattern = #"^\s*(-?\d{1,2}\.\d+)\s*,\s*(-?\d{1,3}\.\d+)\s*$"#
        return matchCoordinate(in: text, pattern: pattern)
    }

    private static func extractCoordinateFromURLString(_ text: String) -> CLLocationCoordinate2D? {
        if let coord = matchCoordinate(in: text, pattern: #"!3d(-?\d{1,2}\.\d+)!4d(-?\d{1,3}\.\d+)"#) {
            return coord
        }
        if let coord = matchCoordinate(in: text, pattern: #"(?:q|query|ll|destination)=(-?\d{1,2}\.\d+)(?:,|%2C)(-?\d{1,3}\.\d+)"#) {
            return coord
        }
        if let coord = matchCoordinate(in: text, pattern: #"@(-?\d{1,2}\.\d+),(-?\d{1,3}\.\d+)"#) {
            return coord
        }
        return nil
    }

    private static func matchCoordinate(in text: String, pattern: String) -> CLLocationCoordinate2D? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else {
            return nil
        }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: range),
              match.numberOfRanges >= 3,
              let latRange = Range(match.range(at: 1), in: text),
              let lngRange = Range(match.range(at: 2), in: text),
              let lat = Double(text[latRange]),
              let lng = Double(text[lngRange]),
              (-90.0...90.0).contains(lat),
              (-180.0...180.0).contains(lng) else {
            return nil
        }
        return CLLocationCoordinate2D(latitude: lat, longitude: lng)
    }

    private static func extractPlaceName(from rawInput: String, url: URL) -> String {
        let path = url.path
        if let placeRange = path.range(of: "/place/") {
            let after = path[placeRange.upperBound...]
            if let slashIdx = after.firstIndex(of: "/") {
                let encoded = String(after[..<slashIdx])
                let decoded = encoded.replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? encoded
                if !decoded.isEmpty {
                    return decoded
                }
            }
        }
        let lines = rawInput.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
        if let first = lines.first, !first.lowercased().hasPrefix("http"), !first.isEmpty {
            return first
        }
        return "Điểm đến Google Maps"
    }

    private static func searchPlace(query: String, near userLocation: CLLocation?) async throws -> ParsedDestination? {
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = query
        if let loc = userLocation {
            request.region = MKCoordinateRegion(
                center: loc.coordinate,
                latitudinalMeters: 30000,
                longitudinalMeters: 30000
            )
        }
        let search = MKLocalSearch(request: request)
        let response = try await search.start()
        guard let item = response.mapItems.first else { return nil }
        return ParsedDestination(
            coordinate: item.placemark.coordinate,
            title: item.name ?? query
        )
    }
}

import Foundation
import CoreLocation
import MapKit

struct ParsedDestination: Equatable {
    let coordinate: CLLocationCoordinate2D
    let title: String

    static func == (lhs: ParsedDestination, rhs: ParsedDestination) -> Bool {
        abs(lhs.coordinate.latitude - rhs.coordinate.latitude) < 0.00001
            && abs(lhs.coordinate.longitude - rhs.coordinate.longitude) < 0.00001
            && lhs.title == rhs.title
    }
}

enum LinkParserError: LocalizedError {
    case emptyInput
    case cannotFindLocation

    var errorDescription: String? {
        switch self {
        case .emptyInput:
            return "Bạn chưa dán link Google Maps hoặc nhập địa chỉ."
        case .cannotFindLocation:
            return "Không đọc được vị trí từ link này. Hãy thử sao chép lại link địa điểm trên Google Maps hoặc chạm giữ thả ghim trên bản đồ."
        }
    }
}

private final class RedirectTracker: NSObject, URLSessionTaskDelegate {
    var urls: [URL] = []

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        if let url = request.url {
            urls.append(url)
        }
        completionHandler(request)
    }
}

final class GoogleMapsLinkParser {
    static func resolve(input rawInput: String, near userLocation: CLLocation?) async throws -> ParsedDestination {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw LinkParserError.emptyInput
        }

        // 1. Tọa độ trực tiếp dạng "10.8411, 106.8098"
        if let coord = extractRawLatLng(from: trimmed) {
            return ParsedDestination(coordinate: coord, title: "Điểm đến đã chọn")
        }

        // 2. Xử lý link Google Maps (bao gồm link rút gọn maps.app.goo.gl)
        if let url = extractFirstURL(from: trimmed) {
            if let coord = extractCoordinateFromText(url.absoluteString) {
                return ParsedDestination(coordinate: coord, title: extractPlaceName(from: trimmed, urls: [url], html: nil))
            }

            let (visitedURLs, htmlBody) = try await followRedirects(url: url)

            for u in visitedURLs.reversed() {
                if let coord = extractCoordinateFromText(u.absoluteString) {
                    return ParsedDestination(coordinate: coord, title: extractPlaceName(from: trimmed, urls: visitedURLs, html: htmlBody))
                }
            }

            if let body = htmlBody, let coord = extractCoordinateFromText(body) {
                return ParsedDestination(coordinate: coord, title: extractPlaceName(from: trimmed, urls: visitedURLs, html: body))
            }

            let fallbackCandidates = extractFallbackQueries(from: trimmed, urls: visitedURLs, html: htmlBody)
            for query in fallbackCandidates {
                if let searched = try? await searchPlace(query: query, near: userLocation) {
                    return searched
                }
            }

            throw LinkParserError.cannotFindLocation
        }

        // 3. Nếu người dùng gõ trực tiếp tên đường / địa điểm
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
        return detector.firstMatch(in: text, options: [], range: range)?.url
    }

    private static func followRedirects(url: URL) async throws -> ([URL], String?) {
        let tracker = RedirectTracker()
        tracker.urls.append(url)

        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue(
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36",
            forHTTPHeaderField: "User-Agent"
        )
        request.setValue("vi-VN,vi;q=0.9,en;q=0.8", forHTTPHeaderField: "Accept-Language")

        let (data, response) = try await URLSession.shared.data(for: request, delegate: tracker)
        if let finalURL = response.url, !tracker.urls.contains(finalURL) {
            tracker.urls.append(finalURL)
        }
        let html = String(data: data, encoding: .utf8)
        return (tracker.urls, html)
    }

    private static func extractRawLatLng(from text: String) -> CLLocationCoordinate2D? {
        return matchCoordinate(in: text, pattern: #"^\s*(-?\d{1,2}\.\d+)\s*,\s*(-?\d{1,3}\.\d+)\s*$"#)
    }

    private static func extractCoordinateFromText(_ text: String) -> CLLocationCoordinate2D? {
        let patterns = [
            #"!3d(-?\d{1,2}\.\d+)!4d(-?\d{1,3}\.\d+)"#,
            #"(?:q|query|ll|destination|center|daddr)=(-?\d{1,2}\.\d+)(?:,|%2C|%2c)(-?\d{1,3}\.\d+)"#,
            #"@(-?\d{1,2}\.\d+),(-?\d{1,3}\.\d+)"#,
            #"\[null,null,(-?\d{1,2}\.\d+),(-?\d{1,3}\.\d+)\]"#
        ]

        for pattern in patterns {
            if let coord = matchCoordinate(in: text, pattern: pattern) {
                return coord
            }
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
              (-180.0...180.0).contains(lng),
              !(lat == 0 && lng == 0) else {
            return nil
        }
        return CLLocationCoordinate2D(latitude: lat, longitude: lng)
    }

    private static func extractPlaceName(from rawInput: String, urls: [URL], html: String?) -> String {
        if let query = extractFallbackQueries(from: rawInput, urls: urls, html: html).first {
            return query
        }
        return "Điểm đến Google Maps"
    }

    private static func extractFallbackQueries(from rawInput: String, urls: [URL], html: String?) -> [String] {
        var results: [String] = []

        for u in urls.reversed() {
            if let comps = URLComponents(url: u, resolvingAgainstBaseURL: false),
               let items = comps.queryItems {
                for key in ["q", "query", "destination"] {
                    if let val = items.first(where: { $0.name == key })?.value {
                        let cleaned = val.replacingOccurrences(of: "+", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
                        if isValidPlaceQuery(cleaned) {
                            results.append(cleaned)
                        }
                    }
                }
            }

            let path = u.path
            if let placeRange = path.range(of: "/place/") {
                let after = path[placeRange.upperBound...]
                let segment = after.firstIndex(of: "/").map { String(after[..<$0]) } ?? String(after)
                let decoded = (segment.replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? segment)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if isValidPlaceQuery(decoded) {
                    results.append(decoded)
                }
            }
        }

        if let body = html {
            let metaPatterns = [
                #"property="og:title"\s+content="([^"]+)""#,
                #"content="([^"]+)"\s+property="og:title""#
            ]
            for pattern in metaPatterns {
                if let regex = try? NSRegularExpression(pattern: pattern, options: []),
                   let match = regex.firstMatch(in: body, options: [], range: NSRange(body.startIndex..., in: body)),
                   match.numberOfRanges >= 2,
                   let r = Range(match.range(at: 1), in: body) {
                    let rawTitle = String(body[r])
                        .replacingOccurrences(of: "&amp;", with: "&")
                        .replacingOccurrences(of: "&#39;", with: "'")
                        .replacingOccurrences(of: " - Google Maps", with: "")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if isValidPlaceQuery(rawTitle) {
                        results.append(rawTitle)
                    }
                }
            }
        }

        let lines = rawInput.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        for line in lines where isValidPlaceQuery(line) {
            results.append(line)
        }

        var unique: [String] = []
        for item in results where !unique.contains(item) {
            unique.append(item)
        }
        return unique
    }

    private static func isValidPlaceQuery(_ text: String) -> Bool {
        let lower = text.lowercased()
        if text.count < 2 { return false }
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") { return false }
        if lower == "google maps" || lower.contains("before you continue") { return false }
        return true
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

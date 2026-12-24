import Foundation
import Combine
import CoreLocation
import MapKit

final class PlaceSearchManager: NSObject, ObservableObject, MKLocalSearchCompleterDelegate {
    @Published var queryFragment: String = "" {
        didSet {
            let trimmed = queryFragment.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                results = []
            } else {
                completer.queryFragment = trimmed
            }
        }
    }
    @Published var results: [MKLocalSearchCompletion] = []

    private let completer = MKLocalSearchCompleter()

    override init() {
        super.init()
        completer.delegate = self
        completer.resultTypes = [.address, .pointOfInterest]
    }

    func updateRegion(center: CLLocationCoordinate2D) {
        completer.region = MKCoordinateRegion(
            center: center,
            latitudinalMeters: 30000,
            longitudinalMeters: 30000
        )
    }

    func clear() {
        queryFragment = ""
        results = []
    }

    func completerDidUpdateResults(_ completer: MKLocalSearchCompleter) {
        DispatchQueue.main.async {
            self.results = Array(completer.results.prefix(6))
        }
    }

    func completer(_ completer: MKLocalSearchCompleter, didFailWithError error: Error) {
        DispatchQueue.main.async {
            self.results = []
        }
    }

    func resolveCompletion(_ completion: MKLocalSearchCompletion) async -> ParsedDestination? {
        let request = MKLocalSearch.Request(completion: completion)
        let search = MKLocalSearch(request: request)
        guard let response = try? await search.start(),
              let item = response.mapItems.first else {
            return nil
        }
        let name = item.name ?? completion.title
        return ParsedDestination(coordinate: item.placemark.coordinate, title: name)
    }
}

final class NavigationManager: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published var isNavigating: Bool = false
    @Published var isLoading: Bool = false
    @Published var statusText: String = "Sẵn sàng nhận điểm đến"
    @Published var destinationName: String = ""
    @Published var currentDirectionBadge: String = "^^ THANG"
    @Published var currentStreetText: String = ""
    @Published var distanceToNextTurn: CLLocationDistance = 0
    @Published var remainingTotalDistance: CLLocationDistance = 0
    @Published var currentSpeedKmh: Int = 0
    @Published var errorMessage: String? = nil
    @Published var lastWatchAlertText: String = ""
    @Published var gpsReady: Bool = false

    @Published var userCoordinate: CLLocationCoordinate2D? = nil
    @Published var selectedDestination: CLLocationCoordinate2D? = nil
    @Published var currentRoute: MKRoute? = nil

    private let locationManager = CLLocationManager()
    private var currentLocation: CLLocation?
    private var destinationCoordinate: CLLocationCoordinate2D?

    private var steps: [MKRoute.Step] = []
    private var currentStepIndex: Int = 0
    private var triggeredMilestones: Set<Int> = []
    private var offRouteCount: Int = 0
    private var lastRerouteDate: Date = .distantPast

    private let alertMilestones: [Int] = [300, 120, 50]

    override init() {
        super.init()
        locationManager.delegate = self
        locationManager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        locationManager.distanceFilter = 5
        locationManager.activityType = .automotiveNavigation
        locationManager.pausesLocationUpdatesAutomatically = false
    }

    func preparePermissions() {
        NotificationManager.shared.requestPermission()
        let status = locationManager.authorizationStatus
        if status == .notDetermined {
            locationManager.requestWhenInUseAuthorization()
        } else if status == .authorizedWhenInUse {
            locationManager.requestAlwaysAuthorization()
        }
        locationManager.startUpdatingLocation()
    }

    func sendTestToWatch() {
        let title = ">> PHAI 100m"
        let body = "Test ket noi thanh cong voi dong ho GT 2!"
        NotificationManager.shared.sendWatchAlert(title: title, body: body)
        DispatchQueue.main.async {
            self.lastWatchAlertText = "\(title) | \(body)"
        }
    }

    func startNavigation(to coordinate: CLLocationCoordinate2D, title: String) {
        DispatchQueue.main.async {
            self.errorMessage = nil
            self.isLoading = true
            self.destinationCoordinate = coordinate
            self.selectedDestination = coordinate
            self.destinationName = title
            self.statusText = "Đang tính lộ trình đến \(title)..."
        }

        locationManager.startUpdatingLocation()
        if locationManager.authorizationStatus == .authorizedWhenInUse {
            locationManager.requestAlwaysAuthorization()
        }

        Task {
            do {
                try await self.waitForLocationIfNeeded()
                await self.calculateRoute(to: coordinate, isReroute: false)
            } catch {
                await MainActor.run {
                    self.isLoading = false
                    self.errorMessage = error.localizedDescription
                    self.statusText = "Không thể bắt đầu dẫn đường"
                }
            }
        }
    }

    func startNavigation(input: String) {
        DispatchQueue.main.async {
            self.errorMessage = nil
            self.isLoading = true
            self.statusText = "Đang đọc link Google Maps..."
        }

        locationManager.startUpdatingLocation()
        if locationManager.authorizationStatus == .authorizedWhenInUse {
            locationManager.requestAlwaysAuthorization()
        }

        Task {
            do {
                let dest = try await GoogleMapsLinkParser.resolve(input: input, near: self.currentLocation)
                await MainActor.run {
                    self.destinationCoordinate = dest.coordinate
                    self.selectedDestination = dest.coordinate
                    self.destinationName = dest.title
                    self.statusText = "Đang tính lộ trình đến \(dest.title)..."
                }
                try await self.waitForLocationIfNeeded()
                await self.calculateRoute(to: dest.coordinate, isReroute: false)
            } catch {
                await MainActor.run {
                    self.isLoading = false
                    self.errorMessage = error.localizedDescription
                    self.statusText = "Không thể bắt đầu dẫn đường"
                }
            }
        }
    }

    func stopNavigation() {
        locationManager.allowsBackgroundLocationUpdates = false
        locationManager.showsBackgroundLocationIndicator = false

        DispatchQueue.main.async {
            self.isNavigating = false
            self.isLoading = false
            self.steps = []
            self.currentStepIndex = 0
            self.triggeredMilestones.removeAll()
            self.destinationCoordinate = nil
            self.selectedDestination = nil
            self.currentRoute = nil
            self.statusText = "Đã dừng dẫn đường"
        }
    }

    private func waitForLocationIfNeeded() async throws {
        if currentLocation != nil { return }
        for _ in 0..<15 {
            try await Task.sleep(nanoseconds: 400_000_000)
            if currentLocation != nil { return }
        }
        if currentLocation == nil {
            throw NSError(
                domain: "GT2Nav",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Chưa lấy được tín hiệu GPS. Hãy bật Định vị cho GT2 Nav trong Cài đặt iPhone và thử lại."]
            )
        }
    }

    private func calculateRoute(to destination: CLLocationCoordinate2D, isReroute: Bool) async {
        guard let origin = currentLocation else { return }

        let request = MKDirections.Request()
        request.source = MKMapItem(placemark: MKPlacemark(coordinate: origin.coordinate))
        request.destination = MKMapItem(placemark: MKPlacemark(coordinate: destination))
        request.transportType = .automobile

        let directions = MKDirections(request: request)
        do {
            let response = try await directions.calculate()
            guard let route = response.routes.first else {
                await MainActor.run {
                    self.isLoading = false
                    self.errorMessage = "Không tìm thấy tuyến đường phù hợp."
                }
                return
            }

            let validSteps = route.steps.filter { !$0.instructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            await MainActor.run {
                self.currentRoute = route
                self.steps = validSteps
                self.currentStepIndex = 0
                self.triggeredMilestones.removeAll()
                self.offRouteCount = 0
                self.isLoading = false
                self.isNavigating = true
                self.remainingTotalDistance = route.distance
                self.statusText = isReroute ? "Đã tính lại lộ trình mới" : "Đang dẫn đường (có thể khóa màn hình)"

                self.locationManager.allowsBackgroundLocationUpdates = true
                self.locationManager.showsBackgroundLocationIndicator = true
                self.locationManager.startUpdatingLocation()

                self.announceCurrentStep(prefixNote: isReroute ? "[TIM LAI DUONG] " : "")
            }
        } catch {
            await MainActor.run {
                self.isLoading = false
                if !isReroute {
                    self.errorMessage = "Lỗi tính đường: \(error.localizedDescription)"
                    self.statusText = "Không thể tính lộ trình"
                }
            }
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        if status == .authorizedWhenInUse || status == .authorizedAlways {
            manager.startUpdatingLocation()
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let latest = locations.last, latest.horizontalAccuracy >= 0, latest.horizontalAccuracy < 80 else {
            return
        }
        currentLocation = latest

        DispatchQueue.main.async {
            self.gpsReady = true
            self.userCoordinate = latest.coordinate
            self.currentSpeedKmh = max(0, Int((latest.speed * 3.6).rounded()))
        }

        if isNavigating {
            processNavigationUpdate(with: latest)
        }
    }

    private func processNavigationUpdate(with location: CLLocation) {
        guard let destCoord = destinationCoordinate, !steps.isEmpty else { return }

        let destLoc = CLLocation(latitude: destCoord.latitude, longitude: destCoord.longitude)
        let distToDest = location.distance(from: destLoc)

        if distToDest < 25 {
            sendAlert(title: "[OK] DA DEN NOI", body: destinationName)
            stopNavigation()
            return
        }

        guard currentStepIndex < steps.count else { return }
        let currentStep = steps[currentStepIndex]
        let stepEndLoc = endLocation(of: currentStep)
        let distToEnd = location.distance(from: stepEndLoc)

        DispatchQueue.main.async {
            self.distanceToNextTurn = distToEnd
            self.remainingTotalDistance = distToDest
            self.currentDirectionBadge = self.directionTag(for: self.nextStepInstructionOrCurrent())
            self.currentStreetText = self.cleanBodyText(self.nextStepInstructionOrCurrent())
        }

        if distToEnd < 25 && currentStepIndex + 1 < steps.count {
            currentStepIndex += 1
            triggeredMilestones.removeAll()
            offRouteCount = 0
            announceCurrentStep(prefixNote: "")
            return
        }

        for milestone in alertMilestones {
            if distToEnd <= Double(milestone) && !triggeredMilestones.contains(milestone) {
                for m in alertMilestones where m >= milestone {
                    triggeredMilestones.insert(m)
                }
                let upcoming = nextStepInstructionOrCurrent()
                let tag = directionTag(for: upcoming)
                let title = "\(tag) \(milestone)m"
                let body = cleanBodyText(upcoming)
                sendAlert(title: title, body: body)
                break
            }
        }

        let distFromLine = minDistanceToPolyline(from: location, polyline: currentStep.polyline)
        if distFromLine > 60 {
            offRouteCount += 1
            if offRouteCount >= 3 && Date().timeIntervalSince(lastRerouteDate) > 15 {
                lastRerouteDate = Date()
                offRouteCount = 0
                Task {
                    await self.calculateRoute(to: destCoord, isReroute: true)
                }
            }
        } else {
            offRouteCount = 0
        }
    }

    private func announceCurrentStep(prefixNote: String) {
        guard currentStepIndex < steps.count else { return }
        let step = steps[currentStepIndex]
        let distText = formatDistanceShort(step.distance)
        let upcoming = nextStepInstructionOrCurrent()
        let tag = directionTag(for: upcoming)
        let title = "\(tag) \(distText)"
        let body = prefixNote + cleanBodyText(upcoming)
        DispatchQueue.main.async {
            self.currentDirectionBadge = tag
            self.currentStreetText = self.cleanBodyText(upcoming)
            self.distanceToNextTurn = step.distance
        }
        sendAlert(title: title, body: body)
    }

    private func nextStepInstructionOrCurrent() -> String {
        if currentStepIndex + 1 < steps.count {
            return steps[currentStepIndex + 1].instructions
        }
        if currentStepIndex < steps.count {
            return steps[currentStepIndex].instructions
        }
        return destinationName
    }

    private func sendAlert(title: String, body: String) {
        NotificationManager.shared.sendWatchAlert(title: title, body: body)
        DispatchQueue.main.async {
            self.lastWatchAlertText = "\(title) | \(body)"
        }
    }

    private func endLocation(of step: MKRoute.Step) -> CLLocation {
        let count = step.polyline.pointCount
        guard count > 0 else { return CLLocation(latitude: 0, longitude: 0) }
        let lastCoord = step.polyline.points()[count - 1].coordinate
        return CLLocation(latitude: lastCoord.latitude, longitude: lastCoord.longitude)
    }

    private func minDistanceToPolyline(from location: CLLocation, polyline: MKPolyline) -> CLLocationDistance {
        let count = polyline.pointCount
        guard count > 0 else { return 0 }
        let points = polyline.points()
        var minDist = CLLocationDistance.greatestFiniteMagnitude
        for i in 0..<count {
            let coord = points[i].coordinate
            let d = location.distance(from: CLLocation(latitude: coord.latitude, longitude: coord.longitude))
            if d < minDist {
                minDist = d
            }
        }
        return minDist
    }

    private func directionTag(for instruction: String) -> String {
        let lower = instruction.lowercased()
        if lower.contains("quay đầu") || lower.contains("u-turn") {
            return "[U] QUAY DAU"
        }
        if lower.contains("vòng xuyến") || lower.contains("bùng binh") || lower.contains("roundabout") {
            return "[O] VONG XUYEN"
        }
        if lower.contains("chếch sang trái") || lower.contains("slight left") || lower.contains("keep left") {
            return "< CHECH TRAI"
        }
        if lower.contains("chếch sang phải") || lower.contains("slight right") || lower.contains("keep right") {
            return "> CHECH PHAI"
        }
        if lower.contains("trái") || lower.contains("left") {
            return "<< TRAI"
        }
        if lower.contains("phải") || lower.contains("right") {
            return ">> PHAI"
        }
        if lower.contains("đích") || lower.contains("destination") || lower.contains("arrive") {
            return "[OK] DEN NOI"
        }
        return "^^ THANG"
    }

    private func cleanBodyText(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count <= 58 {
            return trimmed
        }
        let idx = trimmed.index(trimmed.startIndex, offsetBy: 55)
        return String(trimmed[..<idx]) + "..."
    }

    private func formatDistanceShort(_ meters: CLLocationDistance) -> String {
        if meters >= 1000 {
            return String(format: "%.1fkm", meters / 1000.0)
        }
        let rounded = max(10, Int((meters / 10.0).rounded()) * 10)
        return "\(rounded)m"
    }
}

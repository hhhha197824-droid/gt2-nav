import Foundation
import Combine
import CoreLocation
import MapKit

struct SavedPlace: Codable, Equatable {
    let latitude: Double
    let longitude: Double
    let title: String

    var asDestination: ParsedDestination {
        ParsedDestination(
            coordinate: CLLocationCoordinate2D(latitude: latitude, longitude: longitude),
            title: title
        )
    }
}

enum MilestonePreset: String, CaseIterable, Identifiable {
    case standard = "300,120,50"
    case narrowCity = "200,80,40"
    case highway = "400,150,60"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .standard: return "Chuẩn xe máy (300m - 120m - 50m)"
        case .narrowCity: return "Phố hẹp / Hẻm (200m - 80m - 40m)"
        case .highway: return "Đường lớn (400m - 150m - 60m)"
        }
    }

    var values: [Int] {
        switch self {
        case .standard: return [300, 120, 50]
        case .narrowCity: return [200, 80, 40]
        case .highway: return [400, 150, 60]
        }
    }
}

final class PlaceSearchManager: NSObject, ObservableObject, MKLocalSearchCompleterDelegate {
    @Published var queryFragment: String = "" {
        didSet {
            let trimmed = queryFragment.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed.lowercased().hasPrefix("http") {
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
            self.results = Array(completer.results.prefix(5))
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
    @Published var gpsAccuracyMeters: Int = 0

    // Trạng thái quyền chạy ngầm khi khóa cứng nút nguồn
    @Published var isAlwaysLocationGranted: Bool = false
    @Published var isNotificationGranted: Bool = false
    @Published var hasTestedWatch: Bool = false

    // Dữ liệu bản đồ & mốc rung hiển thị trên UI
    @Published var userCoordinate: CLLocationCoordinate2D? = nil
    @Published var selectedDestination: CLLocationCoordinate2D? = nil
    @Published var currentRoute: MKRoute? = nil
    @Published var triggeredMilestones: Set<Int> = []
    @Published var milestonePreset: MilestonePreset = .standard {
        didSet {
            UserDefaults.standard.set(milestonePreset.rawValue, forKey: Keys.milestonePreset)
        }
    }

    // Địa chỉ lưu nhanh Nhà / Công ty
    @Published var savedHome: SavedPlace? = nil
    @Published var savedWork: SavedPlace? = nil

    private enum Keys {
        static let milestonePreset = "gt2nav_milestone_preset_v3"
        static let savedHome = "gt2nav_saved_home_v3"
        static let savedWork = "gt2nav_saved_work_v3"
    }

    private let locationManager = CLLocationManager()
    private var currentLocation: CLLocation?
    private var destinationCoordinate: CLLocationCoordinate2D?

    private var steps: [MKRoute.Step] = []
    private var currentStepIndex: Int = 0
    private var offRouteCount: Int = 0
    private var lastRerouteDate: Date = .distantPast

    // Bất biến toàn vẹn chuyến đi: chống rung lặp & chống rung muộn sau khi Dừng
    private var activeTripId: String? = nil
    private var sentAlertKeys: Set<String> = []
    private var activeRouteTask: Task<Void, Never>? = nil

    var activeMilestones: [Int] {
        milestonePreset.values
    }

    override init() {
        super.init()
        if let raw = UserDefaults.standard.string(forKey: Keys.milestonePreset),
           let preset = MilestonePreset(rawValue: raw) {
            self.milestonePreset = preset
        }
        self.savedHome = Self.loadSavedPlace(forKey: Keys.savedHome)
        self.savedWork = Self.loadSavedPlace(forKey: Keys.savedWork)

        locationManager.delegate = self
        locationManager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        locationManager.distanceFilter = 5
        locationManager.activityType = .automotiveNavigation
        locationManager.pausesLocationUpdatesAutomatically = false
    }

    func preparePermissions() {
        NotificationManager.shared.requestPermission { [weak self] granted in
            self?.isNotificationGranted = granted
        }
        refreshPermissionStates()

        let status = locationManager.authorizationStatus
        if status == .notDetermined {
            locationManager.requestWhenInUseAuthorization()
        } else if status == .authorizedWhenInUse {
            locationManager.requestAlwaysAuthorization()
        }
        locationManager.startUpdatingLocation()
    }

    func refreshPermissionStates() {
        let auth = locationManager.authorizationStatus
        DispatchQueue.main.async {
            self.isAlwaysLocationGranted = (auth == .authorizedAlways)
        }
        NotificationManager.shared.checkPermissionStatus { [weak self] ok in
            self?.isNotificationGranted = ok
        }
    }

    func saveHome(_ dest: ParsedDestination) {
        let place = SavedPlace(latitude: dest.coordinate.latitude, longitude: dest.coordinate.longitude, title: dest.title)
        savedHome = place
        Self.storeSavedPlace(place, forKey: Keys.savedHome)
    }

    func saveWork(_ dest: ParsedDestination) {
        let place = SavedPlace(latitude: dest.coordinate.latitude, longitude: dest.coordinate.longitude, title: dest.title)
        savedWork = place
        Self.storeSavedPlace(place, forKey: Keys.savedWork)
    }

    func sendTestToWatch() {
        let title = ">> PHAI 100m"
        let body = "Test ket noi thanh cong voi dong ho GT 2!"
        NotificationManager.shared.sendWatchAlert(title: title, body: body)
        DispatchQueue.main.async {
            self.hasTestedWatch = true
            self.lastWatchAlertText = "\(title) | \(body)"
        }
    }

    func resolveInputToDestination(_ input: String) async throws -> ParsedDestination {
        return try await GoogleMapsLinkParser.resolve(input: input, near: currentLocation)
    }

    func startNavigation(to coordinate: CLLocationCoordinate2D, title: String) {
        activeRouteTask?.cancel()
        let newTripId = UUID().uuidString

        DispatchQueue.main.async {
            self.errorMessage = nil
            self.isLoading = true
            self.activeTripId = newTripId
            self.sentAlertKeys.removeAll()
            self.triggeredMilestones.removeAll()
            self.destinationCoordinate = coordinate
            self.selectedDestination = coordinate
            self.destinationName = title
            self.statusText = "Đang tính lộ trình đến \(title)..."
        }

        locationManager.startUpdatingLocation()
        if locationManager.authorizationStatus == .authorizedWhenInUse {
            locationManager.requestAlwaysAuthorization()
        }

        activeRouteTask = Task {
            do {
                try await self.waitForLocationIfNeeded()
                guard !Task.isCancelled else { return }
                await self.calculateRoute(to: coordinate, tripId: newTripId, isReroute: false)
            } catch {
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    if self.activeTripId == newTripId {
                        self.isLoading = false
                        self.errorMessage = error.localizedDescription
                        self.statusText = "Không thể bắt đầu dẫn đường"
                    }
                }
            }
        }
    }

    func startNavigation(input: String) {
        activeRouteTask?.cancel()
        let newTripId = UUID().uuidString

        DispatchQueue.main.async {
            self.errorMessage = nil
            self.isLoading = true
            self.activeTripId = newTripId
            self.sentAlertKeys.removeAll()
            self.triggeredMilestones.removeAll()
            self.statusText = "Đang đọc link Google Maps..."
        }

        locationManager.startUpdatingLocation()
        if locationManager.authorizationStatus == .authorizedWhenInUse {
            locationManager.requestAlwaysAuthorization()
        }

        activeRouteTask = Task {
            do {
                let dest = try await GoogleMapsLinkParser.resolve(input: input, near: self.currentLocation)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard self.activeTripId == newTripId else { return }
                    self.destinationCoordinate = dest.coordinate
                    self.selectedDestination = dest.coordinate
                    self.destinationName = dest.title
                    self.statusText = "Đang tính lộ trình đến \(dest.title)..."
                }
                try await self.waitForLocationIfNeeded()
                guard !Task.isCancelled else { return }
                await self.calculateRoute(to: dest.coordinate, tripId: newTripId, isReroute: false)
            } catch {
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    if self.activeTripId == newTripId {
                        self.isLoading = false
                        self.errorMessage = error.localizedDescription
                        self.statusText = "Không thể bắt đầu dẫn đường"
                    }
                }
            }
        }
    }

    func stopNavigation() {
        // Hủy ngay các tác vụ tính đường đang chạy dở & khóa tripId để không rung muộn
        activeRouteTask?.cancel()
        activeRouteTask = nil
        NotificationManager.shared.clearAllAlerts()

        locationManager.allowsBackgroundLocationUpdates = false
        locationManager.showsBackgroundLocationIndicator = false

        DispatchQueue.main.async {
            self.activeTripId = nil
            self.isNavigating = false
            self.isLoading = false
            self.steps = []
            self.currentStepIndex = 0
            self.triggeredMilestones.removeAll()
            self.sentAlertKeys.removeAll()
            self.destinationCoordinate = nil
            self.selectedDestination = nil
            self.currentRoute = nil
            self.statusText = "Đã dừng dẫn đường (tắt GPS nền tiết kiệm pin)"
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

    private func calculateRoute(to destination: CLLocationCoordinate2D, tripId: String, isReroute: Bool) async {
        guard let origin = currentLocation else { return }

        let request = MKDirections.Request()
        request.source = MKMapItem(placemark: MKPlacemark(coordinate: origin.coordinate))
        request.destination = MKMapItem(placemark: MKPlacemark(coordinate: destination))
        request.transportType = .automobile

        let directions = MKDirections(request: request)
        do {
            let response = try await directions.calculate()
            guard !Task.isCancelled else { return }
            guard let route = response.routes.first else {
                await MainActor.run {
                    if self.activeTripId == tripId {
                        self.isLoading = false
                        self.errorMessage = "Không tìm thấy tuyến đường phù hợp."
                    }
                }
                return
            }

            let validSteps = route.steps.filter { !$0.instructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            await MainActor.run {
                // Nếu người dùng đã bấm Dừng trong lúc chờ mạng thì bỏ qua kết quả đến muộn
                guard self.activeTripId == tripId else { return }

                self.currentRoute = route
                self.steps = validSteps
                self.currentStepIndex = 0
                self.triggeredMilestones.removeAll()
                self.offRouteCount = 0
                self.isLoading = false
                self.isNavigating = true
                self.remainingTotalDistance = route.distance
                self.statusText = isReroute ? "Đã tính lại lộ trình mới" : "Đang dẫn đường (khóa màn hình vẫn chạy)"

                // Giữ GPS sống liên tục khi bấm nút nguồn khóa cứng màn hình
                self.locationManager.allowsBackgroundLocationUpdates = true
                self.locationManager.showsBackgroundLocationIndicator = true
                self.locationManager.startUpdatingLocation()

                let initKey = isReroute ? "reroute:\(Int(Date().timeIntervalSince1970 / 10))" : "step:0:init"
                self.announceCurrentStep(
                    tripId: tripId,
                    idempotencyKey: initKey,
                    prefixNote: isReroute ? "[TIM LAI DUONG] " : ""
                )
            }
        } catch {
            guard !Task.isCancelled else { return }
            await MainActor.run {
                if self.activeTripId == tripId {
                    self.isLoading = false
                    if !isReroute {
                        self.errorMessage = "Lỗi tính đường: \(error.localizedDescription)"
                        self.statusText = "Không thể tính lộ trình"
                    }
                }
            }
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        DispatchQueue.main.async {
            self.isAlwaysLocationGranted = (status == .authorizedAlways)
        }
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
            self.gpsAccuracyMeters = Int(latest.horizontalAccuracy.rounded())
            self.userCoordinate = latest.coordinate
            self.currentSpeedKmh = max(0, Int((latest.speed * 3.6).rounded()))
        }

        if isNavigating {
            processNavigationUpdate(with: latest)
        }
    }

    private func processNavigationUpdate(with location: CLLocation) {
        guard let tripId = activeTripId,
              let destCoord = destinationCoordinate,
              !steps.isEmpty else { return }

        let destLoc = CLLocation(latitude: destCoord.latitude, longitude: destCoord.longitude)
        let distToDest = location.distance(from: destLoc)

        if distToDest < 25 {
            sendIdempotentAlert(
                tripId: tripId,
                key: "arrived",
                title: "[OK] DA DEN NOI",
                body: destinationName
            )
            // Trì hoãn dọn state 1s để không xóa ngay thông báo Đã đến nơi vừa gửi
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                if self?.activeTripId == tripId {
                    self?.stopNavigation()
                }
            }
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
            DispatchQueue.main.async {
                self.triggeredMilestones.removeAll()
            }
            offRouteCount = 0
            announceCurrentStep(
                tripId: tripId,
                idempotencyKey: "step:\(currentStepIndex):init",
                prefixNote: ""
            )
            return
        }

        let milestones = activeMilestones
        for milestone in milestones {
            if distToEnd <= Double(milestone) && !triggeredMilestones.contains(milestone) {
                DispatchQueue.main.async {
                    for m in milestones where m >= milestone {
                        self.triggeredMilestones.insert(m)
                    }
                }
                let upcoming = nextStepInstructionOrCurrent()
                let tag = directionTag(for: upcoming)
                let title = "\(tag) \(milestone)m"
                let body = cleanBodyText(upcoming)
                sendIdempotentAlert(
                    tripId: tripId,
                    key: "step:\(currentStepIndex):ms:\(milestone)",
                    title: title,
                    body: body
                )
                break
            }
        }

        let distFromLine = minDistanceToPolyline(from: location, polyline: currentStep.polyline)
        if distFromLine > 60 {
            offRouteCount += 1
            if offRouteCount >= 3 && Date().timeIntervalSince(lastRerouteDate) > 15 {
                lastRerouteDate = Date()
                offRouteCount = 0
                activeRouteTask?.cancel()
                activeRouteTask = Task {
                    await self.calculateRoute(to: destCoord, tripId: tripId, isReroute: true)
                }
            }
        } else {
            offRouteCount = 0
        }
    }

    private func announceCurrentStep(tripId: String, idempotencyKey: String, prefixNote: String) {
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
        sendIdempotentAlert(tripId: tripId, key: idempotencyKey, title: title, body: body)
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

    private func sendIdempotentAlert(tripId: String, key: String, title: String, body: String) {
        guard activeTripId == tripId else { return }
        let fullKey = "\(tripId):\(key)"
        guard !sentAlertKeys.contains(fullKey) else { return }
        sentAlertKeys.insert(fullKey)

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

    private static func loadSavedPlace(forKey key: String) -> SavedPlace? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(SavedPlace.self, from: data)
    }

    private static func storeSavedPlace(_ place: SavedPlace, forKey key: String) {
        if let data = try? JSONEncoder().encode(place) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }
}

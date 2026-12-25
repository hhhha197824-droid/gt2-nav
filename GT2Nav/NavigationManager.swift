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

enum TurnAction {
    case left
    case right
    case slightLeft
    case slightRight
    case uTurn
    case roundabout
    case arrive
    case straight

    /// Nhãn ngắn dùng trên banner iPhone & câu chỉ dẫn ô tô
    var shortVerb: String {
        switch self {
        case .left: return "Rẽ trái"
        case .right: return "Rẽ phải"
        case .slightLeft: return "Chếch trái"
        case .slightRight: return "Chếch phải"
        case .uTurn: return "Quay đầu"
        case .roundabout: return "Vào vòng xuyến"
        case .arrive: return "Đến nơi"
        case .straight: return "Đi thẳng"
        }
    }

    /// Dạng viết thường để ghép câu tự nhiên: "Rồi rẽ phải vào..."
    var lowerVerb: String {
        switch self {
        case .left: return "rẽ trái"
        case .right: return "rẽ phải"
        case .slightLeft: return "chếch trái"
        case .slightRight: return "chếch phải"
        case .uTurn: return "quay đầu"
        case .roundabout: return "vào vòng xuyến"
        case .arrive: return "đến nơi"
        case .straight: return "đi thẳng"
        }
    }

    /// Ký hiệu gọn hiển thị trên màn hình iPhone
    var phoneBadge: String {
        switch self {
        case .left: return "← RẼ TRÁI"
        case .right: return "→ RẼ PHẢI"
        case .slightLeft: return "↖ CHẾCH TRÁI"
        case .slightRight: return "↗ CHẾCH PHẢI"
        case .uTurn: return "↺ QUAY ĐẦU"
        case .roundabout: return "◎ VÒNG XUYẾN"
        case .arrive: return "★ ĐẾN NƠI"
        case .straight: return "↑ ĐI THẲNG"
        }
    }

    var isRealTurn: Bool {
        return self != .straight
    }
}

/// Một chặng dẫn đường đã được gộp gọn kiểu dẫn đường ô tô:
/// Chạy thẳng trên toàn bộ đoạn polyline này -> đến cuối đoạn (turnCoordinate) thì thực hiện nextAction vào nextStreet.
struct NavLeg {
    let polylineCoords: [CLLocationCoordinate2D]
    let totalDistance: CLLocationDistance
    let turnCoordinate: CLLocationCoordinate2D
    let nextAction: TurnAction
    let nextStreet: String
    let rawNextInstruction: String
}

enum MilestonePreset: String, CaseIterable, Identifiable {
    case autoStandard = "200,60"
    case minimalQuiet = "100"
    case highway = "400,100"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .autoStandard: return "Chuẩn ô tô (200m và 60m trước chỗ quẹo)"
        case .minimalQuiet: return "Siêu yên tĩnh (chỉ báo 1 lần lúc còn 100m)"
        case .highway: return "Đường lớn / tốc độ cao (400m và 100m)"
        }
    }

    var values: [Int] {
        switch self {
        case .autoStandard: return [200, 60]
        case .minimalQuiet: return [100]
        case .highway: return [400, 100]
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
    @Published var currentDirectionBadge: String = "↑ ĐI THẲNG"
    @Published var currentStreetText: String = ""
    @Published var distanceToNextTurn: CLLocationDistance = 0
    @Published var remainingTotalDistance: CLLocationDistance = 0
    @Published var currentSpeedKmh: Int = 0
    @Published var errorMessage: String? = nil
    @Published var lastWatchAlertText: String = ""
    @Published var gpsReady: Bool = false
    @Published var gpsAccuracyMeters: Int = 0

    @Published var isAlwaysLocationGranted: Bool = false
    @Published var isNotificationGranted: Bool = false
    @Published var hasTestedWatch: Bool = false

    @Published var userCoordinate: CLLocationCoordinate2D? = nil
    @Published var selectedDestination: CLLocationCoordinate2D? = nil
    @Published var currentRoute: MKRoute? = nil
    @Published var triggeredMilestones: Set<Int> = []
    @Published var milestonePreset: MilestonePreset = .autoStandard {
        didSet {
            UserDefaults.standard.set(milestonePreset.rawValue, forKey: Keys.milestonePreset)
        }
    }

    @Published var savedHome: SavedPlace? = nil
    @Published var savedWork: SavedPlace? = nil

    private enum Keys {
        static let milestonePreset = "gt2nav_milestone_preset_v4"
        static let savedHome = "gt2nav_saved_home_v3"
        static let savedWork = "gt2nav_saved_work_v3"
    }

    private let locationManager = CLLocationManager()
    private var currentLocation: CLLocation?
    private var destinationCoordinate: CLLocationCoordinate2D?

    // Danh sách các chặng đã gộp gọn (chỉ còn các khúc cua thực sự + đích đến)
    private var legs: [NavLeg] = []
    private var currentLegIndex: Int = 0
    private var offRouteCount: Int = 0
    private var lastRerouteDate: Date = .distantPast

    // Bất biến chống báo liên tục & chống rung muộn
    private var activeTripId: String? = nil
    private var sentAlertKeys: Set<String> = []
    private var lastAlertSentAt: Date = .distantPast
    private var activeRouteTask: Task<Void, Never>? = nil

    // Ngưỡng chống spam chuẩn dẫn đường ô tô
    private let minAlertCooldownSeconds: TimeInterval = 8.0
    private let overviewMinLegDistance: CLLocationDistance = 550.0
    private let advanceTurnThresholdMeters: CLLocationDistance = 28.0
    private let offRouteDistanceMeters: CLLocationDistance = 85.0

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

    func sendTestToWatch(delaySeconds: TimeInterval = 0.25) {
        let title = "Còn 100m: Rẽ phải"
        let body = "Vào Lê Văn Việt (Thử rung GT 2)"
        NotificationManager.shared.sendWatchAlert(title: title, body: body, delaySeconds: delaySeconds)
        DispatchQueue.main.async {
            self.hasTestedWatch = true
            self.lastWatchAlertText = "\(title) • \(body)"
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
            self.lastAlertSentAt = .distantPast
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
            self.lastAlertSentAt = .distantPast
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
        activeRouteTask?.cancel()
        activeRouteTask = nil
        NotificationManager.shared.clearAllAlerts()

        locationManager.allowsBackgroundLocationUpdates = false
        locationManager.showsBackgroundLocationIndicator = false

        DispatchQueue.main.async {
            self.activeTripId = nil
            self.isNavigating = false
            self.isLoading = false
            self.legs = []
            self.currentLegIndex = 0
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

    // MARK: - Gộp các bước thừa của Apple MapKit thành các chặng ô tô gọn gàng
    private func buildAutomotiveLegs(from route: MKRoute, destination: CLLocationCoordinate2D) -> [NavLeg] {
        let rawSteps = route.steps
        guard !rawSteps.isEmpty else { return [] }

        var builtLegs: [NavLeg] = []
        var accCoords: [CLLocationCoordinate2D] = []
        var accDist: CLLocationDistance = 0

        for i in 0..<rawSteps.count {
            let step = rawSteps[i]
            let pts = extractCoords(from: step.polyline)
            if !pts.isEmpty {
                accCoords.append(contentsOf: pts)
            }
            accDist += step.distance

            let isLastStep = (i == rawSteps.count - 1)
            if isLastStep {
                let finalCoord = accCoords.last ?? destination
                builtLegs.append(
                    NavLeg(
                        polylineCoords: accCoords.isEmpty ? [destination] : accCoords,
                        totalDistance: accDist,
                        turnCoordinate: finalCoord,
                        nextAction: .arrive,
                        nextStreet: destinationName,
                        rawNextInstruction: destinationName
                    )
                )
                break
            }

            let nextStep = rawSteps[i + 1]
            let nextAction = parseTurnAction(from: nextStep.instructions)

            // Nếu bước kế tiếp chỉ là "Đi tiếp / Đi thẳng", KHÔNG cắt chặng -> gộp thẳng luôn để đồng hồ im lặng!
            if nextAction.isRealTurn {
                let turnCoord = accCoords.last ?? extractCoords(from: nextStep.polyline).first ?? destination
                let street = extractCleanStreetName(from: nextStep.instructions, action: nextAction)
                builtLegs.append(
                    NavLeg(
                        polylineCoords: accCoords.isEmpty ? [turnCoord] : accCoords,
                        totalDistance: accDist,
                        turnCoordinate: turnCoord,
                        nextAction: nextAction,
                        nextStreet: street,
                        rawNextInstruction: nextStep.instructions
                    )
                )
                accCoords = []
                accDist = 0
            }
        }

        // Phòng hờ nếu tất cả step đều là đi thẳng
        if builtLegs.isEmpty {
            let allCoords = extractCoords(from: route.polyline)
            builtLegs.append(
                NavLeg(
                    polylineCoords: allCoords.isEmpty ? [destination] : allCoords,
                    totalDistance: route.distance,
                    turnCoordinate: destination,
                    nextAction: .arrive,
                    nextStreet: destinationName,
                    rawNextInstruction: destinationName
                )
            )
        }
        return builtLegs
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

            let builtLegs = self.buildAutomotiveLegs(from: route, destination: destination)
            await MainActor.run {
                guard self.activeTripId == tripId else { return }

                self.currentRoute = route
                self.legs = builtLegs
                self.currentLegIndex = 0
                self.triggeredMilestones.removeAll()
                self.offRouteCount = 0
                self.isLoading = false
                self.isNavigating = true
                self.remainingTotalDistance = route.distance
                self.statusText = isReroute ? "Đã tính lại lộ trình" : "Đang dẫn đường (khóa máy vẫn chạy)"

                self.locationManager.allowsBackgroundLocationUpdates = true
                self.locationManager.showsBackgroundLocationIndicator = true
                self.locationManager.startUpdatingLocation()

                self.enterLeg(index: 0, tripId: tripId, isTripStart: !isReroute, isReroute: isReroute)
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

    /// Khởi tạo chặng mới theo đúng logic dẫn đường ô tô:
    /// - Đánh dấu sẵn (pre-mark) các mốc lớn hơn hoặc quá sát chiều dài chặng để KHÔNG BAO GIỜ rung 2 lần liền nhau!
    /// - Nếu đoạn đường dài (> 550m) hoặc mới bắt đầu chuyến: báo 1 câu tổng quan ("Đi thẳng 2.3 km | Rồi rẽ phải vào..."), sau đó IM LẶNG tới khi gần chỗ quẹo.
    /// - Nếu 2 khúc cua gần nhau (<= 550m): chỉ báo khi còn sát chỗ quẹo (hoặc báo 1 câu duy nhất nếu < 220m).
    private func enterLeg(index: Int, tripId: String, isTripStart: Bool, isReroute: Bool) {
        guard index < legs.count else { return }
        currentLegIndex = index
        let leg = legs[index]
        let dist = leg.totalDistance
        let milestones = activeMilestones

        // Pre-mark các mốc >= dist hoặc quá sát dist (trong vòng 70m) để tránh vừa báo tổng quan xong 2 giây sau rung tiếp!
        var initialMarked = Set<Int>()
        for m in milestones {
            if Double(m) >= dist - 70.0 {
                initialMarked.insert(m)
            }
        }
        triggeredMilestones = initialMarked

        // Cập nhật giao diện trên iPhone ngay
        updatePhoneHUD(for: leg, remainingToTurn: dist)

        let keyPrefix = isReroute ? "reroute:\(Int(Date().timeIntervalSince1970 / 15))" : "leg:\(index)"

        if dist >= overviewMinLegDistance {
            // Đoạn đường thẳng dài -> Báo 1 lần tổng quan kiểu ô tô, sau đó im lặng cho tới mốc 200m
            let title = "Đi thẳng \(formatAutomotiveDistance(dist))"
            let body = buildOverviewBody(for: leg, isReroute: isReroute)
            sendIdempotentAlert(
                tripId: tripId,
                key: "\(keyPrefix):overview",
                title: title,
                body: body,
                bypassCooldown: isTripStart || isReroute
            )
        } else if isTripStart || isReroute || dist <= Double((milestones.first ?? 200) + 40) {
            // Đoạn ngắn (ví dụ 80m - 240m tới ngay chỗ quẹo): báo 1 câu ngắn gọn hành động luôn
            let (title, body) = buildApproachCopy(for: leg, meters: dist, isFinalAlert: dist <= Double((milestones.last ?? 60) + 30))
            sendIdempotentAlert(
                tripId: tripId,
                key: "\(keyPrefix):short_entry",
                title: title,
                body: body,
                bypassCooldown: true
            )
        }
        // Trường hợp đoạn trung bình (250m - 549m) khi đang giữa chuyến: im lặng đi tiếp, chờ đúng mốc 200m mới rung 1 cái!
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
        guard let latest = locations.last, latest.horizontalAccuracy >= 0, latest.horizontalAccuracy < 75 else {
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
              currentLegIndex < legs.count else { return }

        let destLoc = CLLocation(latitude: destCoord.latitude, longitude: destCoord.longitude)
        let distToDest = location.distance(from: destLoc)

        // 1. Đã tới đích
        if distToDest < 28 {
            sendIdempotentAlert(
                tripId: tripId,
                key: "arrived",
                title: "Đã đến nơi",
                body: destinationName,
                bypassCooldown: true
            )
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                if self?.activeTripId == tripId {
                    self?.stopNavigation()
                }
            }
            return
        }

        let leg = legs[currentLegIndex]
        let (distToTurn, distOffPolyline) = computeProgressOnLeg(from: location, leg: leg)

        // Tính tổng khoảng cách còn lại tới đích dọc theo các chặng
        var totalRem = distToTurn
        if currentLegIndex + 1 < legs.count {
            for idx in (currentLegIndex + 1)..<legs.count {
                totalRem += legs[idx].totalDistance
            }
        }

        DispatchQueue.main.async {
            self.remainingTotalDistance = totalRem
            self.updatePhoneHUD(for: leg, remainingToTurn: distToTurn)
        }

        // 2. Đã đi qua điểm rẽ -> chuyển sang chặng kế tiếp
        let straightDistToTurn = location.distance(
            from: CLLocation(latitude: leg.turnCoordinate.latitude, longitude: leg.turnCoordinate.longitude)
        )
        if (distToTurn < advanceTurnThresholdMeters || straightDistToTurn < advanceTurnThresholdMeters)
            && currentLegIndex + 1 < legs.count {
            offRouteCount = 0
            enterLeg(index: currentLegIndex + 1, tripId: tripId, isTripStart: false, isReroute: false)
            return
        }

        // 3. Chỉ rung khi chạm đúng mốc gần chỗ quẹo (ví dụ 200m và 60m)
        let milestones = activeMilestones
        let finalMilestone = milestones.last ?? 60
        for milestone in milestones {
            if distToTurn <= Double(milestone) && !triggeredMilestones.contains(milestone) {
                for m in milestones where m >= milestone {
                    triggeredMilestones.insert(m)
                }
                let isFinal = (milestone == finalMilestone)
                let (title, body) = buildApproachCopy(for: leg, meters: Double(milestone), isFinalAlert: isFinal)
                sendIdempotentAlert(
                    tripId: tripId,
                    key: "leg:\(currentLegIndex):ms:\(milestone)",
                    title: title,
                    body: body,
                    bypassCooldown: isFinal
                )
                break
            }
        }

        // 4. Tự tìm đường lại khi đi lạc rõ ràng (> 85m liên tục 5 nhịp, giãn cách tối thiểu 25 giây)
        if distOffPolyline > offRouteDistanceMeters {
            offRouteCount += 1
            if offRouteCount >= 5 && Date().timeIntervalSince(lastRerouteDate) > 25 {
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

    private func updatePhoneHUD(for leg: NavLeg, remainingToTurn: CLLocationDistance) {
        self.distanceToNextTurn = remainingToTurn
        if remainingToTurn > 400 {
            self.currentDirectionBadge = "↑ ĐI THẲNG"
            self.currentStreetText = buildOverviewBody(for: leg, isReroute: false)
        } else {
            self.currentDirectionBadge = leg.nextAction.phoneBadge
            self.currentStreetText = leg.nextStreet.isEmpty ? leg.nextAction.shortVerb : "Vào \(leg.nextStreet)"
        }
    }

    // MARK: - Câu chữ chuẩn dẫn đường trên màn hình ô tô (2 dòng siêu dễ hiểu)
    private func buildOverviewBody(for leg: NavLeg, isReroute: Bool) -> String {
        let prefix = isReroute ? "Đường mới: " : "Rồi "
        if leg.nextAction == .arrive {
            return "\(prefix)đến \(shortStreet(destinationName))"
        }
        if leg.nextStreet.isEmpty {
            return "\(prefix)\(leg.nextAction.lowerVerb)"
        }
        if leg.nextAction == .uTurn {
            return "\(prefix)quay đầu trên \(shortStreet(leg.nextStreet))"
        }
        return "\(prefix)\(leg.nextAction.lowerVerb) vào \(shortStreet(leg.nextStreet))"
    }

    private func buildApproachCopy(for leg: NavLeg, meters: CLLocationDistance, isFinalAlert: Bool) -> (String, String) {
        let distStr = formatAutomotiveDistance(meters)

        if leg.nextAction == .arrive {
            let title = isFinalAlert ? "Sắp đến nơi (\(distStr))" : "Còn \(distStr) tới đích"
            return (title, shortStreet(destinationName))
        }

        let title: String
        if isFinalAlert {
            title = "Sắp \(leg.nextAction.lowerVerb) (\(distStr))"
        } else {
            title = "Còn \(distStr): \(leg.nextAction.shortVerb)"
        }

        let body: String
        if leg.nextStreet.isEmpty {
            body = "Chuẩn bị \(leg.nextAction.lowerVerb)"
        } else if leg.nextAction == .uTurn {
            body = "Trên \(shortStreet(leg.nextStreet))"
        } else if leg.nextAction == .roundabout {
            body = "Theo hướng \(shortStreet(leg.nextStreet))"
        } else {
            body = "Vào \(shortStreet(leg.nextStreet))"
        }
        return (title, body)
    }

    private func sendIdempotentAlert(
        tripId: String,
        key: String,
        title: String,
        body: String,
        bypassCooldown: Bool
    ) {
        guard activeTripId == tripId else { return }
        let fullKey = "\(tripId):\(key)"
        guard !sentAlertKeys.contains(fullKey) else { return }

        // Chống rung liên tiếp trong < 8 giây
        if !bypassCooldown && Date().timeIntervalSince(lastAlertSentAt) < minAlertCooldownSeconds {
            return
        }

        sentAlertKeys.insert(fullKey)
        lastAlertSentAt = Date()

        NotificationManager.shared.sendWatchAlert(title: title, body: body)
        DispatchQueue.main.async {
            self.lastWatchAlertText = "\(title) • \(body)"
        }
    }

    // MARK: - Đo khoảng cách dọc theo mặt đường (chính xác hơn đường chim bay)
    private func computeProgressOnLeg(from location: CLLocation, leg: NavLeg) -> (remainingMeters: CLLocationDistance, offRouteMeters: CLLocationDistance) {
        let coords = leg.polylineCoords
        guard coords.count >= 2 else {
            let d = location.distance(from: CLLocation(latitude: leg.turnCoordinate.latitude, longitude: leg.turnCoordinate.longitude))
            return (d, d)
        }

        var nearestIndex = 0
        var minDist = CLLocationDistance.greatestFiniteMagnitude
        for i in 0..<coords.count {
            let ptLoc = CLLocation(latitude: coords[i].latitude, longitude: coords[i].longitude)
            let d = location.distance(from: ptLoc)
            if d < minDist {
                minDist = d
                nearestIndex = i
            }
        }

        // Cộng dồn quãng đường dọc polyline từ điểm gần nhất đến điểm rẽ cuối chặng
        var remaining: CLLocationDistance = 0
        if nearestIndex < coords.count - 1 {
            for i in nearestIndex..<(coords.count - 1) {
                let a = CLLocation(latitude: coords[i].latitude, longitude: coords[i].longitude)
                let b = CLLocation(latitude: coords[i + 1].latitude, longitude: coords[i + 1].longitude)
                remaining += a.distance(from: b)
            }
        }
        return (remaining, minDist)
    }

    private func extractCoords(from polyline: MKPolyline) -> [CLLocationCoordinate2D] {
        let count = polyline.pointCount
        guard count > 0 else { return [] }
        let points = polyline.points()
        var coords: [CLLocationCoordinate2D] = []
        coords.reserveCapacity(count)
        for i in 0..<count {
            coords.append(points[i].coordinate)
        }
        return coords
    }

    private func parseTurnAction(from instruction: String) -> TurnAction {
        let lower = instruction.lowercased()
        if lower.contains("đích") || lower.contains("destination") || lower.contains("arrive") {
            return .arrive
        }
        if lower.contains("quay đầu") || lower.contains("u-turn") {
            return .uTurn
        }
        if lower.contains("vòng xuyến") || lower.contains("bùng binh") || lower.contains("roundabout") {
            return .roundabout
        }
        if lower.contains("chếch sang trái") || lower.contains("chếch trái") || lower.contains("slight left") || lower.contains("keep left") {
            return .slightLeft
        }
        if lower.contains("chếch sang phải") || lower.contains("chếch phải") || lower.contains("slight right") || lower.contains("keep right") {
            return .slightRight
        }
        if lower.contains("trái") || lower.contains("left") {
            return .left
        }
        if lower.contains("phải") || lower.contains("right") {
            return .right
        }
        return .straight
    }

    /// Bóc sạch tên đường từ câu chỉ dẫn dài của MapKit (bỏ cụm "Rẽ phải vào đường..." để không lặp chữ trên GT 2)
    private func extractCleanStreetName(from instruction: String, action: TurnAction) -> String {
        let trimmed = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        let patterns = [
            #"(?:vào|theo|trên|hướng|sang|tới|lên)\s+(.+)$"#,
            #"(?:onto|on|toward|towards|into)\s+(.+)$"#
        ]
        for pat in patterns {
            if let regex = try? NSRegularExpression(pattern: pat, options: [.caseInsensitive]),
               let match = regex.firstMatch(in: trimmed, options: [], range: NSRange(trimmed.startIndex..., in: trimmed)),
               match.numberOfRanges >= 2,
               let range = Range(match.range(at: 1), in: trimmed) {
                var name = String(trimmed[range]).trimmingCharacters(in: .whitespacesAndNewlines)
                name = name.trimmingCharacters(in: CharacterSet(charactersIn: ".,;"))
                if name.lowercased().hasPrefix("đường ") && name.count > 9 {
                    name = String(name.dropFirst(6))
                }
                if !name.isEmpty {
                    return shortStreet(name)
                }
            }
        }
        return ""
    }

    private func shortStreet(_ text: String) -> String {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.count <= 36 {
            return cleaned
        }
        let idx = cleaned.index(cleaned.startIndex, offsetBy: 33)
        return String(cleaned[..<idx]) + "..."
    }

    private func formatAutomotiveDistance(_ meters: CLLocationDistance) -> String {
        if meters >= 1000 {
            let km = meters / 1000.0
            if km >= 10 {
                return "\(Int(km.rounded())) km"
            }
            return String(format: "%.1f km", km)
        }
        if meters >= 150 {
            let rounded = Int((meters / 50.0).rounded()) * 50
            return "\(rounded)m"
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

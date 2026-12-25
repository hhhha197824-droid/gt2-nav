import SwiftUI
import UIKit
import CoreLocation
import MapKit

enum MapLayerMode: Int, CaseIterable {
    case googleRoad = 0
    case googleSatellite = 1
    case appleDefault = 2

    var label: String {
        switch self {
        case .googleRoad: return "GG Đường"
        case .googleSatellite: return "GG Vệ tinh"
        case .appleDefault: return "Apple"
        }
    }

    var tileTemplate: String? {
        switch self {
        case .googleRoad:
            // scale=2 giúp tên đường và hẻm sắc nét trên màn hình Retina OLED iPhone XS Max
            return "https://mt1.google.com/vt/lyrs=m&hl=vi&scale=2&x={x}&y={y}&z={z}"
        case .googleSatellite:
            return "https://mt1.google.com/vt/lyrs=y&hl=vi&scale=2&x={x}&y={y}&z={z}"
        case .appleDefault:
            return nil
        }
    }

    func next() -> MapLayerMode {
        let all = MapLayerMode.allCases
        return all[(self.rawValue + 1) % all.count]
    }
}

// Bộ đếm giữ nút chống chạm nhầm (0% CPU khi không chạm)
final class HoldButtonController: ObservableObject {
    @Published var progress: CGFloat = 0
    @Published var isHolding: Bool = false

    private var timer: Timer?
    private var startDate: Date?

    func beginHold(duration: TimeInterval, onComplete: @escaping () -> Void) {
        guard !isHolding else { return }
        isHolding = true
        startDate = Date()
        progress = 0

        let generator = UIImpactFeedbackGenerator(style: .light)
        generator.impactOccurred()

        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.03, repeats: true) { [weak self] _ in
            guard let self = self, let start = self.startDate else { return }
            let elapsed = Date().timeIntervalSince(start)
            let pct = min(1.0, elapsed / duration)
            DispatchQueue.main.async {
                self.progress = CGFloat(pct)
                if pct >= 1.0 {
                    self.cancelHold()
                    let doneHaptic = UIImpactFeedbackGenerator(style: .heavy)
                    doneHaptic.impactOccurred()
                    onComplete()
                }
            }
        }
    }

    func cancelHold() {
        timer?.invalidate()
        timer = nil
        startDate = nil
        if isHolding || progress > 0 {
            DispatchQueue.main.async {
                self.isHolding = false
                self.progress = 0
            }
        }
    }

    deinit {
        timer?.invalidate()
    }
}

struct HoldToStopButton: View {
    @StateObject private var controller = HoldButtonController()
    let onConfirmStop: () -> Void

    var body: some View {
        ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: 14)
                .fill(Color.red.opacity(0.22))

            GeometryReader { geo in
                RoundedRectangle(cornerRadius: 14)
                    .fill(Color.red)
                    .frame(width: geo.size.width * controller.progress)
            }

            HStack(spacing: 8) {
                Image(systemName: "stop.circle.fill")
                Text(controller.isHolding ? "Đang giữ để dừng..." : "Giữ 1.5 giây để DỪNG dẫn đường")
                    .fontWeight(.bold)
            }
            .font(.system(size: 15, weight: .bold))
            .foregroundColor(.white)
            .frame(maxWidth: .infinity, minHeight: 52)
        }
        .frame(height: 52)
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(Color.red.opacity(0.65), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    controller.beginHold(duration: 1.5, onComplete: onConfirmStop)
                }
                .onEnded { _ in
                    controller.cancelHold()
                }
        )
        .onDisappear {
            controller.cancelHold()
        }
    }
}

struct InteractiveMapView: UIViewRepresentable {
    var userCoordinate: CLLocationCoordinate2D?
    var pinCoordinate: CLLocationCoordinate2D?
    var pinTitle: String
    var route: MKRoute?
    var mapLayerMode: MapLayerMode
    var centerOnUserTrigger: Int
    var focusPinTrigger: Int
    var onLongPressCoordinate: (CLLocationCoordinate2D) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> MKMapView {
        let mapView = MKMapView()
        mapView.delegate = context.coordinator
        mapView.showsUserLocation = true
        mapView.showsCompass = true
        mapView.showsScale = true

        let longPress = UILongPressGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleLongPress(_:))
        )
        longPress.minimumPressDuration = 0.6
        mapView.addGestureRecognizer(longPress)

        applyMapLayer(mapLayerMode, to: mapView, coordinator: context.coordinator)
        return mapView
    }

    func updateUIView(_ mapView: MKMapView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self

        if coordinator.lastLayerMode != mapLayerMode {
            applyMapLayer(mapLayerMode, to: mapView, coordinator: coordinator)
        }

        if !coordinator.hasCenteredInitially, let userCoord = userCoordinate {
            let region = MKCoordinateRegion(
                center: userCoord,
                latitudinalMeters: 1500,
                longitudinalMeters: 1500
            )
            mapView.setRegion(region, animated: false)
            coordinator.hasCenteredInitially = true
        }

        if centerOnUserTrigger != coordinator.lastCenterTrigger {
            coordinator.lastCenterTrigger = centerOnUserTrigger
            if let userCoord = userCoordinate {
                let region = MKCoordinateRegion(
                    center: userCoord,
                    latitudinalMeters: 1200,
                    longitudinalMeters: 1200
                )
                mapView.setRegion(region, animated: true)
            }
        }

        if !coordinatesEqual(pinCoordinate, coordinator.lastPinCoord) || pinTitle != coordinator.lastPinTitle {
            coordinator.lastPinCoord = pinCoordinate
            coordinator.lastPinTitle = pinTitle
            let existingPins = mapView.annotations.filter { !($0 is MKUserLocation) }
            mapView.removeAnnotations(existingPins)

            if let coord = pinCoordinate {
                let annotation = MKPointAnnotation()
                annotation.coordinate = coord
                annotation.title = pinTitle
                mapView.addAnnotation(annotation)
            }
        }

        if focusPinTrigger != coordinator.lastFocusPinTrigger {
            coordinator.lastFocusPinTrigger = focusPinTrigger
            if let coord = pinCoordinate {
                let region = MKCoordinateRegion(
                    center: coord,
                    latitudinalMeters: 1200,
                    longitudinalMeters: 1200
                )
                mapView.setRegion(region, animated: true)
            }
        }

        if route?.polyline !== coordinator.lastPolyline {
            coordinator.lastPolyline = route?.polyline
            let routeOverlays = mapView.overlays.filter { $0 is MKPolyline }
            mapView.removeOverlays(routeOverlays)
            if let polyline = route?.polyline {
                mapView.addOverlay(polyline, level: .aboveLabels)
                mapView.setVisibleMapRect(
                    polyline.boundingMapRect,
                    edgePadding: UIEdgeInsets(top: 150, left: 40, bottom: 260, right: 40),
                    animated: true
                )
            }
        }
    }

    private func applyMapLayer(_ mode: MapLayerMode, to mapView: MKMapView, coordinator: Coordinator) {
        coordinator.lastLayerMode = mode
        let existingTiles = mapView.overlays.filter { $0 is MKTileOverlay }
        mapView.removeOverlays(existingTiles)

        if let template = mode.tileTemplate {
            let tileOverlay = MKTileOverlay(urlTemplate: template)
            tileOverlay.canReplaceMapContent = true
            tileOverlay.maximumZ = 20
            mapView.insertOverlay(tileOverlay, at: 0, level: .aboveLabels)
        }
    }

    private func coordinatesEqual(_ a: CLLocationCoordinate2D?, _ b: CLLocationCoordinate2D?) -> Bool {
        switch (a, b) {
        case (nil, nil):
            return true
        case let (c1?, c2?):
            return abs(c1.latitude - c2.latitude) < 0.00001 && abs(c1.longitude - c2.longitude) < 0.00001
        default:
            return false
        }
    }

    final class Coordinator: NSObject, MKMapViewDelegate {
        var parent: InteractiveMapView
        var hasCenteredInitially = false
        var lastCenterTrigger = 0
        var lastFocusPinTrigger = 0
        var lastPinCoord: CLLocationCoordinate2D? = nil
        var lastPinTitle: String = ""
        var lastLayerMode: MapLayerMode? = nil
        weak var lastPolyline: MKPolyline? = nil

        init(_ parent: InteractiveMapView) {
            self.parent = parent
        }

        @objc func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
            guard gesture.state == .began,
                  let mapView = gesture.view as? MKMapView else { return }
            let point = gesture.location(in: mapView)
            let coord = mapView.convert(point, toCoordinateFrom: mapView)
            let haptic = UIImpactFeedbackGenerator(style: .medium)
            haptic.impactOccurred()
            parent.onLongPressCoordinate(coord)
        }

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            if let tileOverlay = overlay as? MKTileOverlay {
                return MKTileOverlayRenderer(tileOverlay: tileOverlay)
            }
            if let polyline = overlay as? MKPolyline {
                let renderer = MKPolylineRenderer(polyline: polyline)
                renderer.strokeColor = .systemBlue
                renderer.lineWidth = 6
                return renderer
            }
            return MKOverlayRenderer(overlay: overlay)
        }
    }
}

struct ContentView: View {
    @StateObject private var nav = NavigationManager()
    @StateObject private var searchManager = PlaceSearchManager()

    @State private var selectedPin: ParsedDestination? = nil
    @State private var mapLayerMode: MapLayerMode = .googleRoad
    @State private var centerOnUserTrigger: Int = 0
    @State private var focusPinTrigger: Int = 0
    @State private var showSetupSheet: Bool = false
    @State private var savedConfirmationText: String? = nil

    private let surfaceBg = Color(red: 0.05, green: 0.10, blue: 0.19).opacity(0.95)
    private let cardStroke = Color.white.opacity(0.14)
    private let bannerBg = Color(red: 0.03, green: 0.07, blue: 0.15).opacity(0.97)

    var body: some View {
        ZStack {
            // 1. Bản đồ toàn màn hình (mặc định nền Google Maps tiếng Việt nét 2x)
            InteractiveMapView(
                userCoordinate: nav.userCoordinate,
                pinCoordinate: nav.isNavigating ? nav.selectedDestination : selectedPin?.coordinate,
                pinTitle: nav.isNavigating ? nav.destinationName : (selectedPin?.title ?? "Điểm đến"),
                route: nav.currentRoute,
                mapLayerMode: mapLayerMode,
                centerOnUserTrigger: centerOnUserTrigger,
                focusPinTrigger: focusPinTrigger,
                onLongPressCoordinate: { coord in
                    guard !nav.isNavigating else { return }
                    dismissKeyboard()
                    searchManager.clear()
                    savedConfirmationText = nil
                    selectedPin = ParsedDestination(coordinate: coord, title: "Điểm đã ghim trên bản đồ")
                    reverseGeocode(coordinate: coord)
                }
            )
            .ignoresSafeArea()

            // 2. Lớp giao diện công thái học (Trên: nhìn lướt | Dưới: vùng ngón cái)
            VStack(spacing: 10) {
                if nav.isNavigating {
                    activeTurnBanner
                } else {
                    topStatusStrip
                }

                if let error = nav.errorMessage {
                    HStack(spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundColor(.yellow)
                        Text(error)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundColor(.white)
                        Spacer()
                        Button(action: { nav.errorMessage = nil }) {
                            Image(systemName: "xmark.circle.fill")
                                .font(.title3)
                                .foregroundColor(.white.opacity(0.85))
                        }
                    }
                    .padding(12)
                    .background(Color.red.opacity(0.94))
                    .cornerRadius(14)
                    .shadow(radius: 5)
                }

                Spacer()

                // Nút tiện ích nổi bên phải (Tầm ngón cái)
                HStack {
                    Spacer()
                    VStack(spacing: 10) {
                        Button(action: {
                            nav.sendTestToWatch()
                        }) {
                            Image(systemName: "applewatch.radiowaves.left.and.right")
                                .font(.system(size: 18, weight: .semibold))
                                .frame(width: 48, height: 48)
                                .background(surfaceBg)
                                .foregroundColor(.white)
                                .clipShape(Circle())
                                .overlay(Circle().stroke(cardStroke, lineWidth: 1))
                                .shadow(color: Color.black.opacity(0.32), radius: 6, x: 0, y: 3)
                        }

                        Button(action: {
                            centerOnUserTrigger += 1
                        }) {
                            Image(systemName: "location.fill")
                                .font(.system(size: 18, weight: .semibold))
                                .frame(width: 48, height: 48)
                                .background(surfaceBg)
                                .foregroundColor(Color(red: 0.22, green: 0.74, blue: 0.97))
                                .clipShape(Circle())
                                .overlay(Circle().stroke(cardStroke, lineWidth: 1))
                                .shadow(color: Color.black.opacity(0.32), radius: 6, x: 0, y: 3)
                        }
                    }
                }

                // Bottom Sheet vùng ngón cái
                if nav.isNavigating {
                    activeBottomCard
                } else if let pin = selectedPin {
                    selectedPinCard(pin: pin)
                } else {
                    idleBottomCard
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 6)
            .padding(.bottom, 10)
        }
        .onAppear {
            nav.preparePermissions()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
            nav.refreshPermissionStates()
        }
        .onReceive(nav.$userCoordinate) { coord in
            if let c = coord {
                searchManager.updateRegion(center: c)
            }
        }
        .sheet(isPresented: $showSetupSheet) {
            setupModalView
        }
    }

    // MARK: - Thanh trạng thái nhìn lướt phía trên
    private var topStatusStrip: some View {
        HStack(spacing: 8) {
            Button(action: {
                nav.refreshPermissionStates()
                showSetupSheet = true
            }) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(nav.isAlwaysLocationGranted && nav.isNotificationGranted ? Color.green : Color.orange)
                        .frame(width: 9, height: 9)
                    Text(nav.isAlwaysLocationGranted && nav.isNotificationGranted ? "Khóa máy OK" : "Thiết lập GT 2")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.white)
                }
                .padding(.horizontal, 12)
                .frame(minHeight: 40)
                .background(surfaceBg)
                .clipShape(Capsule())
                .overlay(Capsule().stroke(cardStroke, lineWidth: 1))
            }

            HStack(spacing: 6) {
                Circle()
                    .fill(nav.gpsReady ? Color.green : Color.orange)
                    .frame(width: 9, height: 9)
                Text(nav.gpsReady ? "GPS ±\(nav.gpsAccuracyMeters)m" : "Tìm GPS...")
                    .font(.system(size: 13, weight: .semibold).monospacedDigit())
                    .foregroundColor(.white)
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 40)
            .background(surfaceBg)
            .clipShape(Capsule())
            .overlay(Capsule().stroke(cardStroke, lineWidth: 1))

            Spacer(minLength: 4)

            Button(action: {
                mapLayerMode = mapLayerMode.next()
            }) {
                HStack(spacing: 5) {
                    Image(systemName: "map.fill")
                        .font(.system(size: 12, weight: .bold))
                    Text(mapLayerMode.label)
                        .font(.system(size: 13, weight: .bold))
                }
                .foregroundColor(.white)
                .padding(.horizontal, 12)
                .frame(minHeight: 40)
                .background(surfaceBg)
                .clipShape(Capsule())
                .overlay(Capsule().stroke(cardStroke, lineWidth: 1))
            }
        }
    }

    // MARK: - Banner chỉ dẫn rẽ tương phản cao ngoài trời
    private var activeTurnBanner: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(nav.currentDirectionBadge)
                    .font(.system(size: 22, weight: .heavy, design: .monospaced))
                    .foregroundColor(.white)
                Spacer()
                Text(formatMeters(nav.distanceToNextTurn))
                    .font(.system(size: 28, weight: .heavy).monospacedDigit())
                    .foregroundColor(Color(red: 0.98, green: 0.80, blue: 0.08))
            }

            Text(nav.currentStreetText)
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(Color.white.opacity(0.9))
                .lineLimit(2)

            HStack(spacing: 6) {
                Text("Mốc rung GT 2:")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(Color.white.opacity(0.65))

                ForEach(nav.activeMilestones, id: \.self) { ms in
                    let done = nav.triggeredMilestones.contains(ms)
                    Text("\(ms)m")
                        .font(.system(size: 12, weight: .bold).monospacedDigit())
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(done ? Color.green.opacity(0.28) : Color.white.opacity(0.12))
                        .foregroundColor(done ? Color.green : Color.white.opacity(0.85))
                        .clipShape(Capsule())
                        .overlay(
                            Capsule().stroke(done ? Color.green.opacity(0.7) : Color.clear, lineWidth: 1)
                        )
                }

                Spacer()

                if !nav.isAlwaysLocationGranted {
                    Button(action: { showSetupSheet = true }) {
                        Text("Bật GPS nền")
                            .font(.system(size: 11, weight: .bold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.orange)
                            .foregroundColor(.black)
                            .clipShape(Capsule())
                    }
                }
            }
        }
        .padding(14)
        .background(bannerBg)
        .cornerRadius(18)
        .overlay(
            RoundedRectangle(cornerRadius: 18)
                .stroke(Color(red: 0.22, green: 0.74, blue: 0.97).opacity(0.45), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.42), radius: 10, x: 0, y: 4)
    }

    // MARK: - Bottom Sheet 1: Trạng thái chờ (Vùng ngón cái 1 tay)
    private var idleBottomCard: some View {
        VStack(spacing: 10) {
            // Danh sách gợi ý xổ lên ngay phía trên ô tìm kiếm
            if !searchManager.results.isEmpty {
                VStack(spacing: 0) {
                    ForEach(searchManager.results, id: \.self) { item in
                        Button(action: {
                            dismissKeyboard()
                            Task {
                                if let resolved = await searchManager.resolveCompletion(item) {
                                    await MainActor.run {
                                        searchManager.clear()
                                        savedConfirmationText = nil
                                        selectedPin = resolved
                                        focusPinTrigger += 1
                                    }
                                }
                            }
                        }) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.title)
                                    .font(.system(size: 15, weight: .bold))
                                    .foregroundColor(.white)
                                    .lineLimit(1)
                                if !item.subtitle.isEmpty {
                                    Text(item.subtitle)
                                        .font(.caption)
                                        .foregroundColor(Color.white.opacity(0.68))
                                        .lineLimit(1)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                        }
                        Divider().background(Color.white.opacity(0.12))
                    }
                }
                .background(Color(red: 0.07, green: 0.13, blue: 0.24))
                .cornerRadius(14)
                .overlay(RoundedRectangle(cornerRadius: 14).stroke(cardStroke, lineWidth: 1))
            }

            // Hàng chip 1 chạm: Nhà, Công ty, Dán link GG Maps
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    Button(action: {
                        if let home = nav.savedHome {
                            savedConfirmationText = nil
                            selectedPin = home.asDestination
                            focusPinTrigger += 1
                        } else {
                            nav.errorMessage = "Chưa lưu địa chỉ Nhà. Hãy tìm hoặc nhấn giữ bản đồ rồi bấm 'Lưu làm Nhà'."
                        }
                    }) {
                        HStack(spacing: 5) {
                            Image(systemName: "house.fill")
                            Text("Nhà")
                        }
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 38)
                        .background(Color.white.opacity(0.12))
                        .clipShape(Capsule())
                    }

                    Button(action: {
                        if let work = nav.savedWork {
                            savedConfirmationText = nil
                            selectedPin = work.asDestination
                            focusPinTrigger += 1
                        } else {
                            nav.errorMessage = "Chưa lưu địa chỉ Công ty. Hãy tìm hoặc nhấn giữ bản đồ rồi bấm 'Lưu làm Công ty'."
                        }
                    }) {
                        HStack(spacing: 5) {
                            Image(systemName: "briefcase.fill")
                            Text("Công ty")
                        }
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 38)
                        .background(Color.white.opacity(0.12))
                        .clipShape(Capsule())
                    }

                    Button(action: {
                        dismissKeyboard()
                        if let clip = UIPasteboard.general.string, !clip.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            searchManager.clear()
                            savedConfirmationText = nil
                            nav.startNavigation(input: clip)
                        } else {
                            nav.errorMessage = "Bộ nhớ tạm đang trống. Bạn có thể gõ tên đường hoặc chạm giữ bản đồ để thả ghim."
                        }
                    }) {
                        HStack(spacing: 5) {
                            Image(systemName: "doc.on.clipboard.fill")
                            Text(nav.isLoading ? "Đang đọc link..." : "Dán link GG & Đi luôn")
                        }
                        .font(.system(size: 13, weight: .bold))
                        .foregroundColor(Color(red: 0.73, green: 0.90, blue: 0.99))
                        .padding(.horizontal, 12)
                        .frame(minHeight: 38)
                        .background(Color.blue.opacity(0.32))
                        .clipShape(Capsule())
                        .overlay(Capsule().stroke(Color(red: 0.22, green: 0.74, blue: 0.97).opacity(0.55), lineWidth: 1))
                    }
                    .disabled(nav.isLoading)
                }
            }

            // Ô tìm kiếm vùng ngón cái
            HStack(spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundColor(Color.white.opacity(0.65))

                    TextField("Tìm đường, quán ăn hoặc dán link...", text: $searchManager.queryFragment)
                        .font(.system(size: 16))
                        .foregroundColor(.white)
                        .submitLabel(.search)
                        .onSubmit {
                            submitSearchText()
                        }

                    if !searchManager.queryFragment.isEmpty {
                        Button(action: { searchManager.clear() }) {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundColor(Color.white.opacity(0.65))
                        }
                    }
                }
                .padding(.horizontal, 12)
                .frame(minHeight: 48)
                .background(Color.black.opacity(0.35))
                .cornerRadius(14)
                .overlay(RoundedRectangle(cornerRadius: 14).stroke(cardStroke, lineWidth: 1))

                Button(action: {
                    submitSearchText()
                }) {
                    Text("Tìm")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 16)
                        .frame(minHeight: 48)
                        .background(Color.blue)
                        .cornerRadius(14)
                }
                .disabled(nav.isLoading || searchManager.queryFragment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            if !nav.lastWatchAlertText.isEmpty {
                Text("Tin mới gửi GT 2: \(nav.lastWatchAlertText)")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(Color.white.opacity(0.7))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .lineLimit(1)
            } else {
                Text("Chạm giữ 0.6 giây trên bản đồ để thả ghim • Khóa màn hình bỏ túi vẫn rung GT 2")
                    .font(.caption2)
                    .foregroundColor(Color.white.opacity(0.62))
                    .multilineTextAlignment(.center)
            }
        }
        .padding(14)
        .background(surfaceBg)
        .cornerRadius(20)
        .overlay(RoundedRectangle(cornerRadius: 20).stroke(cardStroke, lineWidth: 1))
        .shadow(color: Color.black.opacity(0.38), radius: 12, x: 0, y: -2)
        .preferredColorScheme(.dark)
    }

    // MARK: - Bottom Sheet 2: Xem trước điểm đến & lưu nhanh
    private func selectedPinCard(pin: ParsedDestination) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("ĐIỂM ĐẾN ĐÃ CHỌN")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(Color(red: 0.22, green: 0.74, blue: 0.97))
                    Text(pin.title)
                        .font(.system(size: 17, weight: .bold))
                        .foregroundColor(.white)
                        .lineLimit(2)
                    if let note = savedConfirmationText {
                        Text(note)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(.green)
                    } else if let userCoord = nav.userCoordinate {
                        let dist = CLLocation(latitude: userCoord.latitude, longitude: userCoord.longitude)
                            .distance(from: CLLocation(latitude: pin.coordinate.latitude, longitude: pin.coordinate.longitude))
                        Text("Cách khoảng \(formatMeters(dist)) (đường chim bay)")
                            .font(.system(size: 12).monospacedDigit())
                            .foregroundColor(Color.white.opacity(0.72))
                    }
                }
                Spacer()
                Button(action: {
                    selectedPin = nil
                    savedConfirmationText = nil
                }) {
                    Image(systemName: "xmark")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundColor(.white)
                        .frame(width: 36, height: 36)
                        .background(Color.white.opacity(0.14))
                        .clipShape(Circle())
                }
            }

            HStack(spacing: 8) {
                Button(action: {
                    nav.saveHome(pin)
                    savedConfirmationText = "Đã lưu làm địa chỉ Nhà"
                }) {
                    HStack(spacing: 4) {
                        Image(systemName: "house")
                        Text("Lưu làm Nhà")
                    }
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity, minHeight: 38)
                    .background(Color.white.opacity(0.12))
                    .cornerRadius(10)
                }

                Button(action: {
                    nav.saveWork(pin)
                    savedConfirmationText = "Đã lưu làm địa chỉ Công ty"
                }) {
                    HStack(spacing: 4) {
                        Image(systemName: "briefcase")
                        Text("Lưu làm Công ty")
                    }
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity, minHeight: 38)
                    .background(Color.white.opacity(0.12))
                    .cornerRadius(10)
                }
            }

            Button(action: {
                nav.startNavigation(to: pin.coordinate, title: pin.title)
            }) {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.triangle.turn.up.right.diamond.fill")
                    Text(nav.isLoading ? "Đang tính đường..." : "Bắt đầu dẫn đường sang GT 2")
                        .fontWeight(.bold)
                }
                .font(.system(size: 16, weight: .bold))
                .frame(maxWidth: .infinity, minHeight: 52)
                .background(Color.blue)
                .foregroundColor(.white)
                .cornerRadius(14)
            }
            .disabled(nav.isLoading)
        }
        .padding(16)
        .background(surfaceBg)
        .cornerRadius(20)
        .overlay(RoundedRectangle(cornerRadius: 20).stroke(cardStroke, lineWidth: 1))
        .shadow(color: Color.black.opacity(0.4), radius: 12, x: 0, y: -2)
    }

    // MARK: - Bottom Sheet 3: Đang dẫn đường (Giữ 1.5 giây để Dừng)
    private var activeBottomCard: some View {
        VStack(spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(nav.destinationName)
                        .font(.system(size: 15, weight: .bold))
                        .foregroundColor(.white)
                        .lineLimit(1)
                    Text("Còn \(formatMeters(nav.remainingTotalDistance)) • \(nav.currentSpeedKmh) km/h")
                        .font(.system(size: 12).monospacedDigit())
                        .foregroundColor(Color.white.opacity(0.75))
                }
                Spacer()
                Button(action: {
                    mapLayerMode = mapLayerMode.next()
                }) {
                    Text(mapLayerMode.label)
                        .font(.system(size: 12, weight: .bold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(Color.white.opacity(0.14))
                        .cornerRadius(10)
                }
            }

            if !nav.lastWatchAlertText.isEmpty {
                Text("GT 2: \(nav.lastWatchAlertText)")
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundColor(Color.white.opacity(0.8))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.black.opacity(0.35))
                    .cornerRadius(10)
                    .lineLimit(1)
            }

            HoldToStopButton {
                nav.stopNavigation()
                selectedPin = nil
            }
        }
        .padding(14)
        .background(surfaceBg)
        .cornerRadius(20)
        .overlay(RoundedRectangle(cornerRadius: 20).stroke(cardStroke, lineWidth: 1))
        .shadow(color: Color.black.opacity(0.42), radius: 12, x: 0, y: -2)
    }

    // MARK: - Bảng Thiết lập & Kiểm tra khóa màn hình
    private var setupModalView: some View {
        NavigationView {
            List {
                Section(header: Text("Kiểm tra 3 điều kiện khóa nút nguồn bỏ túi")) {
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: nav.isAlwaysLocationGranted ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                            .foregroundColor(nav.isAlwaysLocationGranted ? .green : .orange)
                            .font(.title3)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("1. Quyền Vị trí: Luôn luôn")
                                .font(.system(size: 15, weight: .bold))
                            Text(nav.isAlwaysLocationGranted ? "Đã đạt — GPS chạy liên tục khi bấm nút nguồn khóa máy." : "Bắt buộc chuyển sang 'Luôn luôn' để không mất GPS khi khóa màn hình.")
                                .font(.caption)
                                .foregroundColor(.secondary)
                            if !nav.isAlwaysLocationGranted {
                                Button("Mở Cài đặt GT2 Nav ngay") {
                                    if let url = URL(string: UIApplication.openSettingsURLString) {
                                        UIApplication.shared.open(url)
                                    }
                                }
                                .font(.system(size: 12, weight: .bold))
                                .padding(.top, 2)
                            }
                        }
                    }

                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: nav.isNotificationGranted ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                            .foregroundColor(nav.isNotificationGranted ? .green : .orange)
                            .font(.title3)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("2. Quyền Thông báo & Huawei Health")
                                .font(.system(size: 15, weight: .bold))
                            Text("Trong Huawei Health → Watch GT 2 → Thông báo: bật mục 'Khác (Other)'.")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }

                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: nav.hasTestedWatch ? "checkmark.circle.fill" : "applewatch.radiowaves.left.and.right")
                            .foregroundColor(nav.hasTestedWatch ? .green : .blue)
                            .font(.title3)
                        VStack(alignment: .leading, spacing: 6) {
                            Text("3. Kiểm tra rung đồng hồ GT 2")
                                .font(.system(size: 15, weight: .bold))
                            Button("Gửi tin rung thử sang GT 2") {
                                nav.sendTestToWatch()
                            }
                            .font(.system(size: 12, weight: .bold))
                        }
                    }
                }

                Section(header: Text("Nhịp mốc báo rung sang GT 2")) {
                    Picker("Khoảng cách báo rẽ", selection: $nav.milestonePreset) {
                        ForEach(MilestonePreset.allCases) { preset in
                            Text(preset.label).tag(preset)
                        }
                    }
                    .pickerStyle(.inline)
                }
            }
            .navigationTitle("Thiết lập GT2 Nav")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Xong") {
                        showSetupSheet = false
                    }
                }
            }
        }
    }

    private func submitSearchText() {
        let query = searchManager.queryFragment.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return }
        dismissKeyboard()
        searchManager.results = []
        nav.errorMessage = nil

        Task {
            do {
                let resolved = try await nav.resolveInputToDestination(query)
                await MainActor.run {
                    searchManager.clear()
                    savedConfirmationText = nil
                    selectedPin = resolved
                    focusPinTrigger += 1
                }
            } catch {
                await MainActor.run {
                    nav.errorMessage = error.localizedDescription
                }
            }
        }
    }

    private func reverseGeocode(coordinate: CLLocationCoordinate2D) {
        let loc = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
        CLGeocoder().reverseGeocodeLocation(loc) { placemarks, _ in
            if let place = placemarks?.first {
                let parts = [place.name, place.subLocality, place.locality].compactMap { $0 }
                let label = parts.isEmpty ? "Điểm đã ghim trên bản đồ" : parts.joined(separator: ", ")
                DispatchQueue.main.async {
                    if let current = self.selectedPin,
                       abs(current.coordinate.latitude - coordinate.latitude) < 0.00001 {
                        self.selectedPin = ParsedDestination(coordinate: coordinate, title: label)
                    }
                }
            }
        }
    }

    private func dismissKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    private func formatMeters(_ meters: CLLocationDistance) -> String {
        if meters >= 1000 {
            return String(format: "%.1f km", meters / 1000.0)
        }
        return "\(Int(meters.rounded())) m"
    }
}

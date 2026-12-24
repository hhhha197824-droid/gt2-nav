import SwiftUI
import UIKit
import CoreLocation
import MapKit

struct InteractiveMapView: UIViewRepresentable {
    var userCoordinate: CLLocationCoordinate2D?
    var pinCoordinate: CLLocationCoordinate2D?
    var pinTitle: String
    var route: MKRoute?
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

        return mapView
    }

    func updateUIView(_ mapView: MKMapView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self

        // Tự đưa bản đồ về vị trí hiện tại lần đầu mở app
        if !coordinator.hasCenteredInitially, let userCoord = userCoordinate {
            let region = MKCoordinateRegion(
                center: userCoord,
                latitudinalMeters: 1500,
                longitudinalMeters: 1500
            )
            mapView.setRegion(region, animated: false)
            coordinator.hasCenteredInitially = true
        }

        // Khi người dùng bấm nút về vị trí hiện tại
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

        // Cập nhật ghim điểm đến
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

        // Di chuyển bản đồ tới điểm vừa chọn từ ô tìm kiếm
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

        // Cập nhật đường dẫn đường màu xanh dương
        if route?.polyline !== coordinator.lastPolyline {
            coordinator.lastPolyline = route?.polyline
            mapView.removeOverlays(mapView.overlays)
            if let polyline = route?.polyline {
                mapView.addOverlay(polyline)
                mapView.setVisibleMapRect(
                    polyline.boundingMapRect,
                    edgePadding: UIEdgeInsets(top: 130, left: 40, bottom: 260, right: 40),
                    animated: true
                )
            }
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
        weak var lastPolyline: MKPolyline? = nil

        init(_ parent: InteractiveMapView) {
            self.parent = parent
        }

        @objc func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
            guard gesture.state == .began,
                  let mapView = gesture.view as? MKMapView else { return }
            let point = gesture.location(in: mapView)
            let coord = mapView.convert(point, toCoordinateFrom: mapView)
            parent.onLongPressCoordinate(coord)
        }

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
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
    @State private var centerOnUserTrigger: Int = 0
    @State private var focusPinTrigger: Int = 0

    var body: some View {
        ZStack {
            // 1. Bản đồ toàn màn hình
            InteractiveMapView(
                userCoordinate: nav.userCoordinate,
                pinCoordinate: nav.isNavigating ? nav.selectedDestination : selectedPin?.coordinate,
                pinTitle: nav.isNavigating ? nav.destinationName : (selectedPin?.title ?? "Điểm đến"),
                route: nav.currentRoute,
                centerOnUserTrigger: centerOnUserTrigger,
                focusPinTrigger: focusPinTrigger,
                onLongPressCoordinate: { coord in
                    guard !nav.isNavigating else { return }
                    dismissKeyboard()
                    searchManager.clear()
                    selectedPin = ParsedDestination(coordinate: coord, title: "Điểm đã ghim trên bản đồ")
                    reverseGeocode(coordinate: coord)
                }
            )
            .ignoresSafeArea()

            // 2. Lớp giao diện nổi trên bản đồ
            VStack(spacing: 10) {
                if nav.isNavigating {
                    activeTurnBanner
                } else {
                    searchBarSection
                }

                if let error = nav.errorMessage {
                    HStack {
                        Text(error)
                            .font(.footnote)
                            .foregroundColor(.white)
                        Spacer()
                        Button(action: { nav.errorMessage = nil }) {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundColor(.white.opacity(0.85))
                        }
                    }
                    .padding(12)
                    .background(Color.red.opacity(0.92))
                    .cornerRadius(12)
                    .shadow(radius: 4)
                }

                Spacer()

                // Các nút tròn nổi bên phải (Test GT 2 & Về vị trí tôi)
                HStack {
                    Spacer()
                    VStack(spacing: 10) {
                        Button(action: {
                            nav.sendTestToWatch()
                        }) {
                            Image(systemName: "applewatch.radiowaves.left.and.right")
                                .font(.system(size: 18, weight: .semibold))
                                .frame(width: 46, height: 46)
                                .background(Color(.systemBackground).opacity(0.95))
                                .foregroundColor(.primary)
                                .clipShape(Circle())
                                .shadow(color: Color.black.opacity(0.18), radius: 5, x: 0, y: 2)
                        }

                        Button(action: {
                            centerOnUserTrigger += 1
                        }) {
                            Image(systemName: "location.fill")
                                .font(.system(size: 18, weight: .semibold))
                                .frame(width: 46, height: 46)
                                .background(Color(.systemBackground).opacity(0.95))
                                .foregroundColor(.blue)
                                .clipShape(Circle())
                                .shadow(color: Color.black.opacity(0.18), radius: 5, x: 0, y: 2)
                        }
                    }
                }

                // Thẻ thông tin phía dưới cùng
                if nav.isNavigating {
                    activeBottomCard
                } else if let pin = selectedPin {
                    selectedPinCard(pin: pin)
                } else {
                    idleBottomCard
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 8)
            .padding(.bottom, 10)
        }
        .onAppear {
            nav.preparePermissions()
        }
        .onReceive(nav.$userCoordinate) { coord in
            if let c = coord {
                searchManager.updateRegion(center: c)
            }
        }
    }

    // MARK: - Thanh tìm kiếm + gợi ý địa điểm
    private var searchBarSection: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundColor(.secondary)

                    TextField("Tìm đường, quán ăn, địa chỉ...", text: $searchManager.queryFragment)
                        .submitLabel(.search)
                        .onSubmit {
                            let query = searchManager.queryFragment.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !query.isEmpty else { return }
                            dismissKeyboard()
                            searchManager.results = []
                            nav.startNavigation(input: query)
                        }

                    if !searchManager.queryFragment.isEmpty {
                        Button(action: {
                            searchManager.clear()
                        }) {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundColor(.secondary)
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 12)
                .background(Color(.systemBackground).opacity(0.96))
                .cornerRadius(14)
                .shadow(color: Color.black.opacity(0.15), radius: 6, x: 0, y: 2)

                // Nút dán nhanh link Google Maps nếu cần
                Button(action: {
                    dismissKeyboard()
                    if let clip = UIPasteboard.general.string, !clip.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        searchManager.clear()
                        selectedPin = nil
                        nav.startNavigation(input: clip)
                    } else {
                        nav.errorMessage = "Bộ nhớ tạm đang trống. Bạn có thể gõ tên địa điểm ở ô tìm kiếm hoặc chạm giữ trên bản đồ."
                    }
                }) {
                    Image(systemName: "doc.on.clipboard.fill")
                        .font(.system(size: 18, weight: .semibold))
                        .frame(width: 46, height: 46)
                        .background(Color.blue)
                        .foregroundColor(.white)
                        .cornerRadius(14)
                        .shadow(color: Color.black.opacity(0.18), radius: 5, x: 0, y: 2)
                }
                .disabled(nav.isLoading)
            }

            // Danh sách gợi ý khi đang gõ
            if !searchManager.results.isEmpty {
                VStack(spacing: 0) {
                    ForEach(searchManager.results, id: \.self) { item in
                        Button(action: {
                            dismissKeyboard()
                            Task {
                                if let resolved = await searchManager.resolveCompletion(item) {
                                    await MainActor.run {
                                        searchManager.clear()
                                        selectedPin = resolved
                                        focusPinTrigger += 1
                                    }
                                }
                            }
                        }) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.title)
                                    .font(.subheadline.bold())
                                    .foregroundColor(.primary)
                                    .lineLimit(1)
                                if !item.subtitle.isEmpty {
                                    Text(item.subtitle)
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                        .lineLimit(1)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                        }
                        Divider()
                    }
                }
                .background(Color(.systemBackground).opacity(0.98))
                .cornerRadius(14)
                .shadow(color: Color.black.opacity(0.16), radius: 8, x: 0, y: 3)
            }
        }
    }

    // MARK: - Thẻ chỉ dẫn rẽ phía trên khi đang chạy xe
    private var activeTurnBanner: some View {
        VStack(spacing: 6) {
            HStack {
                Text(nav.currentDirectionBadge)
                    .font(.system(size: 22, weight: .heavy, design: .monospaced))
                    .foregroundColor(.white)
                Spacer()
                Text(formatMeters(nav.distanceToNextTurn))
                    .font(.system(size: 26, weight: .bold))
                    .foregroundColor(.yellow)
            }
            Text(nav.currentStreetText)
                .font(.subheadline.bold())
                .foregroundColor(.white.opacity(0.95))
                .frame(maxWidth: .infinity, alignment: .leading)
                .lineLimit(2)
        }
        .padding(14)
        .background(Color(red: 0.06, green: 0.14, blue: 0.28).opacity(0.95))
        .cornerRadius(16)
        .shadow(color: Color.black.opacity(0.25), radius: 8, x: 0, y: 3)
    }

    // MARK: - Thẻ xác nhận điểm đến vừa chọn trên bản đồ
    private func selectedPinCard(pin: ParsedDestination) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Điểm đến đã chọn")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Text(pin.title)
                        .font(.headline)
                        .lineLimit(2)
                }
                Spacer()
                Button(action: {
                    selectedPin = nil
                }) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title2)
                        .foregroundColor(.secondary)
                }
            }

            Button(action: {
                nav.startNavigation(to: pin.coordinate, title: pin.title)
            }) {
                HStack {
                    Image(systemName: "arrow.triangle.turn.up.right.diamond.fill")
                    Text(nav.isLoading ? "Đang tính đường..." : "Bắt đầu dẫn đường sang GT 2")
                        .fontWeight(.bold)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 15)
                .background(Color.blue)
                .foregroundColor(.white)
                .cornerRadius(14)
            }
            .disabled(nav.isLoading)
        }
        .padding(16)
        .background(Color(.systemBackground).opacity(0.97))
        .cornerRadius(18)
        .shadow(color: Color.black.opacity(0.18), radius: 10, x: 0, y: 3)
    }

    // MARK: - Thẻ dưới cùng khi đang dẫn đường
    private var activeBottomCard: some View {
        VStack(spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(nav.destinationName)
                        .font(.subheadline.bold())
                        .lineLimit(1)
                    Text("Còn \(formatMeters(nav.remainingTotalDistance)) • \(nav.currentSpeedKmh) km/h")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                Spacer()
                Button(action: {
                    nav.stopNavigation()
                    selectedPin = nil
                }) {
                    Text("DỪNG")
                        .font(.subheadline.bold())
                        .padding(.horizontal, 18)
                        .padding(.vertical, 10)
                        .background(Color.red)
                        .foregroundColor(.white)
                        .cornerRadius(12)
                }
            }

            if !nav.lastWatchAlertText.isEmpty {
                Text("GT 2: \(nav.lastWatchAlertText)")
                    .font(.system(.caption, design: .monospaced))
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .lineLimit(1)
            }
        }
        .padding(14)
        .background(Color(.systemBackground).opacity(0.97))
        .cornerRadius(18)
        .shadow(color: Color.black.opacity(0.18), radius: 10, x: 0, y: 3)
    }

    // MARK: - Thanh trạng thái nhỏ khi chờ chọn điểm
    private var idleBottomCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Circle()
                    .fill(nav.gpsReady ? Color.green : Color.orange)
                    .frame(width: 9, height: 9)
                Text(nav.isLoading ? nav.statusText : (nav.gpsReady ? "GPS sẵn sàng • Nhấn giữ trên bản đồ để thả ghim" : "Đang lấy tín hiệu GPS..."))
                    .font(.caption.bold())
                    .foregroundColor(.primary)
            }
            if !nav.lastWatchAlertText.isEmpty {
                Text("Tin mới nhất gửi GT 2: \(nav.lastWatchAlertText)")
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color(.systemBackground).opacity(0.95))
        .cornerRadius(14)
        .shadow(color: Color.black.opacity(0.14), radius: 6, x: 0, y: 2)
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

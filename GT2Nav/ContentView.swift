import SwiftUI
import UIKit
import CoreLocation

struct ContentView: View {
    @StateObject private var nav = NavigationManager()
    @State private var inputText: String = ""

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(spacing: 18) {
                    HStack {
                        Circle()
                            .fill(nav.gpsReady ? Color.green : Color.orange)
                            .frame(width: 10, height: 10)
                        Text(nav.gpsReady ? "GPS iPhone đã sẵn sàng" : "Đang chờ tín hiệu GPS...")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                        Spacer()
                        if nav.isNavigating {
                            Text("\(nav.currentSpeedKmh) km/h")
                                .font(.subheadline.bold())
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(Color.blue.opacity(0.15))
                                .cornerRadius(8)
                        }
                    }
                    .padding(.horizontal, 4)

                    if nav.isNavigating {
                        activeNavigationCard
                    } else {
                        inputCard
                    }

                    if let error = nav.errorMessage {
                        Text(error)
                            .font(.footnote)
                            .foregroundColor(.red)
                            .padding()
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.red.opacity(0.1))
                            .cornerRadius(12)
                    }

                    if !nav.lastWatchAlertText.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Tin mới nhất gửi sang đồng hồ GT 2:")
                                .font(.caption.bold())
                                .foregroundColor(.secondary)
                            Text(nav.lastWatchAlertText)
                                .font(.system(.callout, design: .monospaced))
                                .foregroundColor(.primary)
                        }
                        .padding()
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(.secondarySystemBackground))
                        .cornerRadius(12)
                    }

                    Button(action: {
                        nav.sendTestToWatch()
                    }) {
                        HStack {
                            Image(systemName: "applewatch.radiowaves.left.and.right")
                            Text("Gửi tin thử sang đồng hồ GT 2")
                                .fontWeight(.semibold)
                        }
                        .frame(maxWidth: .infinity)
                        .padding()
                        .background(Color(.secondarySystemBackground))
                        .foregroundColor(.primary)
                        .cornerRadius(14)
                    }

                    Text("Mẹo: Sau khi bấm Dẫn đường, bạn khóa màn hình iPhone bỏ túi. Đồng hồ GT 2 sẽ tự rung báo rẽ ở các mốc 300m, 120m và 50m.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.top, 4)
                }
                .padding()
            }
            .navigationTitle("GT2 Nav")
            .onAppear {
                nav.preparePermissions()
            }
        }
    }

    private var inputCard: some View {
        VStack(spacing: 14) {
            Button(action: {
                if let clip = UIPasteboard.general.string, !clip.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    inputText = clip
                    nav.startNavigation(input: clip)
                } else {
                    nav.errorMessage = "Bộ nhớ tạm đang trống. Hãy mở Google Maps -> Chia sẻ -> Sao chép liên kết trước."
                }
            }) {
                HStack {
                    Image(systemName: "doc.on.clipboard.fill")
                    Text(nav.isLoading ? "Đang tính đường..." : "Dán link Google Maps & Đi luôn")
                        .fontWeight(.bold)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 18)
                .background(Color.blue)
                .foregroundColor(.white)
                .cornerRadius(16)
            }
            .disabled(nav.isLoading)

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                Text("Hoặc nhập / dán link thủ công:")
                    .font(.caption)
                    .foregroundColor(.secondary)

                TextField("Dán link maps.app.goo.gl hoặc gõ tên đường...", text: $inputText)
                    .textFieldStyle(.roundedBorder)
                    .submitLabel(.go)
                    .onSubmit {
                        nav.startNavigation(input: inputText)
                    }

                Button(action: {
                    nav.startNavigation(input: inputText)
                }) {
                    Text("Bắt đầu dẫn đường")
                        .fontWeight(.semibold)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(Color.green)
                        .foregroundColor(.white)
                        .cornerRadius(12)
                }
                .disabled(nav.isLoading || inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding()
        .background(Color(.systemBackground))
        .cornerRadius(18)
        .shadow(color: Color.black.opacity(0.06), radius: 8, x: 0, y: 2)
    }

    private var activeNavigationCard: some View {
        VStack(spacing: 16) {
            Text(nav.statusText)
                .font(.caption.bold())
                .foregroundColor(.green)

            Text(nav.currentDirectionBadge)
                .font(.system(size: 32, weight: .heavy, design: .monospaced))
                .foregroundColor(.blue)
                .multilineTextAlignment(.center)

            Text(formatMeters(nav.distanceToNextTurn))
                .font(.system(size: 44, weight: .bold))

            Text(nav.currentStreetText)
                .font(.headline)
                .multilineTextAlignment(.center)
                .padding(.horizontal)

            Text("Đích đến: \(nav.destinationName) (còn \(formatMeters(nav.remainingTotalDistance)))")
                .font(.footnote)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)

            Button(action: {
                nav.stopNavigation()
            }) {
                HStack {
                    Image(systemName: "stop.circle.fill")
                    Text("DỪNG DẪN ĐƯỜNG")
                        .fontWeight(.bold)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 18)
                .background(Color.red)
                .foregroundColor(.white)
                .cornerRadius(16)
            }
        }
        .padding()
        .frame(maxWidth: .infinity)
        .background(Color(.secondarySystemBackground))
        .cornerRadius(18)
    }

    private func formatMeters(_ meters: CLLocationDistance) -> String {
        if meters >= 1000 {
            return String(format: "%.1f km", meters / 1000.0)
        }
        return "\(Int(meters.rounded())) m"
    }
}

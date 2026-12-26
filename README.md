# GT2 Nav — Dẫn đường cho Huawei Watch GT 2 (iOS)

Ứng dụng dẫn đường gọn nhẹ dành riêng cho **iPhone (iOS 15+)** kết hợp với **Huawei Watch GT 2**, gửi chỉ dẫn rẽ ngắn gọn kiểu dẫn đường ô tô sang đồng hồ mà vẫn **khóa cứng màn hình iPhone bỏ túi** được.

> **English summary below** — Scroll down for English documentation.

---

## Tính năng chính

* **Khóa cứng màn hình vẫn chạy GPS:** Hoạt động liên tục ở chế độ nền (yêu cầu cấp quyền Vị trí *Luôn luôn*).
* **Chỉ dẫn chuẩn dẫn đường ô tô trên GT 2:** Tự động gộp các đoạn đường thẳng dài, im lặng khi đi thẳng và chỉ rung báo khi gần đến chỗ quẹo (200m & 60m, hoặc chế độ siêu yên tĩnh 100m).
* **Câu chữ 2 dòng dễ đọc trong 0,5 giây:** Ví dụ `Đi thẳng 2.4 km` / `Rồi rẽ phải vào Lê Văn Việt` → `Còn 200m: Rẽ phải` / `Vào Lê Văn Việt`.
* **Bản đồ trực quan ngay trong app:** Hỗ trợ nền Google Maps đường phố (nét 2x Retina), Google Vệ tinh và Apple Maps; chạm giữ 0,6 giây để thả ghim.
* **Hỗ trợ dán link rút gọn Google Maps:** Tự giải mã link `maps.app.goo.gl/...` và tọa độ trực tiếp.
* **Giao diện 1 tay vùng ngón cái:** Lưu nhanh địa chỉ **Nhà / Công ty**, nút **Giữ 1,5 giây để DỪNG** chống chạm nhầm trong túi quần.

## Yêu cầu hệ thống

* **iPhone:** iOS 15.0 trở lên (đã bật **Chế độ Nhà phát triển / Developer Mode** để cài file `.ipa` tự ký).
* **Đồng hồ:** Huawei Watch GT 2 (hoặc các dòng Huawei Watch nhận thông báo qua ứng dụng **Huawei Health**).

## Cách cài đặt nhanh

1. Tải file **`GT2Nav.ipa`** mới nhất tại mục **[Releases](../../releases)** (hoặc tự đóng gói qua tab **Actions**).
2. Cài file `GT2Nav.ipa` lên iPhone bằng **AltStore**, **Sideloadly** hoặc **SideStore**.
3. Trên iPhone, vào **Cài đặt → Cài đặt chung → Quản lý VPN & Thiết bị** → chọn **Tin cậy** Apple ID của bạn.
4. Mở **GT2 Nav**, chạm vào nút **Thiết lập GT 2** (góc trên bên trái) và kiểm tra đủ 3 mục:
   * **Vị trí:** Chuyển sang **Luôn luôn (Always)** để khóa màn hình không mất GPS.
   * **Thông báo iPhone:** Bật **Cho phép thông báo** và bật **Âm thanh (Sounds)**.
   * **Huawei Health:** Vào *Thiết bị → Watch GT 2 → Thông báo* và bật mục **Khác (Other)**.

---

## English Overview

**GT2 Nav** is a lightweight, personal iOS navigation app built with SwiftUI and MapKit that forwards clean, automotive-style turn-by-turn alerts to a **Huawei Watch GT 2** via iOS notifications (ANCS) — even while the iPhone screen is locked in your pocket.

### Key Features
* **Background GPS while screen is locked** (`Always` location permission).
* **Automotive-style quiet alerts:** Coalesces consecutive straight segments and only vibrates near real turns (default `200m` and `60m`, or quiet `100m` mode).
* **Built-in interactive map:** Supports Google Road (2x Retina), Google Satellite, and Apple Maps layers, plus long-press pin dropping and `maps.app.goo.gl` short-link parsing.
* **One-handed ergonomic UI:** Thumb-zone search bar, saved Home/Work shortcuts, and a 1.5-second Hold-to-Stop button to prevent accidental pocket taps.

### Installation
1. Download the latest `GT2Nav.ipa` from **[Releases](../../releases)** (or build it via GitHub Actions).
2. Sideload `GT2Nav.ipa` onto your iPhone (iOS 15+) using **AltStore**, **Sideloadly**, or **SideStore** (Developer Mode required for free Apple ID signing).
3. Grant **Always** Location permission, enable **Notifications + Sounds** for GT2 Nav in iOS Settings, and enable **Other** notifications in **Huawei Health**.

---

## Miễn trừ trách nhiệm / Disclaimer

* Ứng dụng này là dự án mã nguồn mở phục vụ mục đích **cá nhân và học tập**, không liên kết chính thức với Apple, Google hay Huawei.
* Luôn tập trung quan sát giao thông và tuân thủ luật lệ đường bộ khi điều khiển phương tiện. Tác giả không chịu trách nhiệm cho bất kỳ sự cố nào phát sinh trong quá trình sử dụng.
* *This project is for personal and educational use only and is not affiliated with Apple, Google, or Huawei. Always prioritize road safety and traffic laws.*

## Giấy phép / License

Phát hành theo giấy phép [MIT License](LICENSE).

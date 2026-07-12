// SPDX-License-Identifier: LicenseRef-UPP-NC-1.0
// Copyright (c) 2025 Mixin Zhao

// Uses coordinate exclusions to reduce false positives.
// Geofences are approximate; accuracy varies by device/iOS.
// Uses UC Davis as an example (Aggie ParkPlace). 
// Assumes one parking payment per day, even if you change lots. 

// License & disclaimers:
// - See LICENSE for terms and warranty/liability disclaimer.
// - See DISCLAIMERS for limits (no legal/compliance guarantee, background limits, etc.).
// Not affiliated with or endorsed by UC Davis, AIMS Mobile Pay, or Apple.


import SwiftUI
import UIKit
import CoreLocation
import MapKit
import UserNotifications
import Foundation
#if canImport(FirebaseCore)
import FirebaseCore
#endif

// Narrower geofence + search box focused on campus core
private let desiredGeofenceRadius: CLLocationDistance = 175
private let desiredCampusSentinelRadius: CLLocationDistance = 2_500
private let maxActiveGeofences = 19
private let campusCenter = CLLocationCoordinate2D(latitude: 38.5390, longitude: -121.7500)

private let campusLatRange = 38.528...38.555                   // was 38.50...38.57
private let campusLonRange = (-121.770)...(-121.725)

// Shrink the MKLocalSearch region so it returns fewer off-campus hits
private let campusSearchSpan = MKCoordinateSpan(latitudeDelta: 0.05, longitudeDelta: 0.05)

// When moving this far from the last anchor, we’ll reshuffle the nearest 20
private let reshuffleThresholdMeters: CLLocationDistance = 400

struct Lot: Identifiable {
    let id: String            // stable
    let name: String
    let coordinate: CLLocationCoordinate2D
    let distance: CLLocationDistance
}

private struct SeededParkingLot {
    let name: String
    let coordinate: CLLocationCoordinate2D
    let alwaysMonitor: Bool
}

// UC Davis Campus Map parking markers. MKLocalSearch can omit campus-owned
// lots, so use these as the deterministic candidate pool and only use search as
// supplemental data.
private let seededUCDavisParkingLots: [SeededParkingLot] = [
    SeededParkingLot(name: "Gateway Parking Structure (Visitor/C)", coordinate: CLLocationCoordinate2D(latitude: 38.533257, longitude: -121.748928), alwaysMonitor: false),
    SeededParkingLot(name: "Pavilion Parking Structure (Visitor/C)", coordinate: CLLocationCoordinate2D(latitude: 38.53969, longitude: -121.758182), alwaysMonitor: false),
    SeededParkingLot(name: "Quad Parking Structure (Visitor/C)", coordinate: CLLocationCoordinate2D(latitude: 38.544416, longitude: -121.749561), alwaysMonitor: false),
    SeededParkingLot(name: "VP 1A (Visitor/C)", coordinate: CLLocationCoordinate2D(latitude: 38.533821, longitude: -121.747024), alwaysMonitor: false),
    SeededParkingLot(name: "VP 1B (Visitor/C)", coordinate: CLLocationCoordinate2D(latitude: 38.532567, longitude: -121.74903), alwaysMonitor: false),
    SeededParkingLot(name: "VP 2 (Visitor/C)", coordinate: CLLocationCoordinate2D(latitude: 38.531721, longitude: -121.749738), alwaysMonitor: false),
    SeededParkingLot(name: "VP 5 (Visitor/C)", coordinate: CLLocationCoordinate2D(latitude: 38.538759, longitude: -121.745137), alwaysMonitor: false),
    SeededParkingLot(name: "VP 25 (Visitor/C)", coordinate: CLLocationCoordinate2D(latitude: 38.54304, longitude: -121.757572), alwaysMonitor: false),
    SeededParkingLot(name: "VP 30 (Visitor/C)", coordinate: CLLocationCoordinate2D(latitude: 38.539726, longitude: -121.763139), alwaysMonitor: false),
    SeededParkingLot(name: "VP 35 (Visitor/C)", coordinate: CLLocationCoordinate2D(latitude: 38.543254, longitude: -121.761509), alwaysMonitor: false),
    SeededParkingLot(name: "VP 40 (Visitor/C)", coordinate: CLLocationCoordinate2D(latitude: 38.538669, longitude: -121.758319), alwaysMonitor: false),
    SeededParkingLot(name: "VP 47 (Visitor/C)", coordinate: CLLocationCoordinate2D(latitude: 38.534836, longitude: -121.756465), alwaysMonitor: false),
    SeededParkingLot(name: "VP 48 (Visitor/C)", coordinate: CLLocationCoordinate2D(latitude: 38.53679, longitude: -121.759114), alwaysMonitor: false),
    SeededParkingLot(name: "VP 49 (Visitor/C)", coordinate: CLLocationCoordinate2D(latitude: 38.533746, longitude: -121.759511), alwaysMonitor: false),
    SeededParkingLot(name: "VP 50 (Visitor/C)", coordinate: CLLocationCoordinate2D(latitude: 38.532033, longitude: -121.762806), alwaysMonitor: false),
    SeededParkingLot(name: "VP 51 (Visitor/C)", coordinate: CLLocationCoordinate2D(latitude: 38.531833, longitude: -121.765454), alwaysMonitor: false),
    SeededParkingLot(name: "VP 53 (Visitor/C)", coordinate: CLLocationCoordinate2D(latitude: 38.534336, longitude: -121.766406), alwaysMonitor: false),
    SeededParkingLot(name: "VP 54 (Visitor/C)", coordinate: CLLocationCoordinate2D(latitude: 38.53101, longitude: -121.76181), alwaysMonitor: false),
    SeededParkingLot(name: "VP 55 (Visitor/C)", coordinate: CLLocationCoordinate2D(latitude: 38.531066, longitude: -121.762612), alwaysMonitor: false),
    SeededParkingLot(name: "VP 56 (Visitor/C)", coordinate: CLLocationCoordinate2D(latitude: 38.535146, longitude: -121.762888), alwaysMonitor: false),
    SeededParkingLot(name: "VP 57 (Visitor/C)", coordinate: CLLocationCoordinate2D(latitude: 38.533406, longitude: -121.767661), alwaysMonitor: false),
    SeededParkingLot(name: "VP PCL (Visitor/C)", coordinate: CLLocationCoordinate2D(latitude: 38.531836, longitude: -121.759548), alwaysMonitor: false),
    SeededParkingLot(name: "VP 80 (Visitor/C)", coordinate: CLLocationCoordinate2D(latitude: 38.539447, longitude: -121.732007), alwaysMonitor: false),
    SeededParkingLot(name: "VP 81 (Visitor/C)", coordinate: CLLocationCoordinate2D(latitude: 38.537987, longitude: -121.732794), alwaysMonitor: false),
    SeededParkingLot(name: "VP 82 (Visitor/C)", coordinate: CLLocationCoordinate2D(latitude: 38.538914, longitude: -121.733681), alwaysMonitor: false),
    SeededParkingLot(name: "VP 83 (Visitor/C)", coordinate: CLLocationCoordinate2D(latitude: 38.53919, longitude: -121.735242), alwaysMonitor: false),
    // Removed Gateway/Pavilion/Quad "(A Permit)" pins — each was within ~30 m
    // of its "(Visitor/C)" twin above, so a 175 m geofence fully covered both
    // and the duplicates wasted 3 of the 19 dynamic monitoring slots. The
    // Visitor/C pin still fires for everyone parked at that structure.
    SeededParkingLot(name: "P 3 (A Permit)", coordinate: CLLocationCoordinate2D(latitude: 38.53672, longitude: -121.750159), alwaysMonitor: false),
    SeededParkingLot(name: "P 4 (A Permit)", coordinate: CLLocationCoordinate2D(latitude: 38.536137, longitude: -121.746991), alwaysMonitor: false),
    SeededParkingLot(name: "P 5A (A Permit)", coordinate: CLLocationCoordinate2D(latitude: 38.538851, longitude: -121.74583), alwaysMonitor: false),
    SeededParkingLot(name: "P 6 (A Permit)", coordinate: CLLocationCoordinate2D(latitude: 38.538644, longitude: -121.748809), alwaysMonitor: false),
    SeededParkingLot(name: "P 10 (A Permit)", coordinate: CLLocationCoordinate2D(latitude: 38.540532, longitude: -121.745383), alwaysMonitor: false),
    SeededParkingLot(name: "P 14 (A Permit)", coordinate: CLLocationCoordinate2D(latitude: 38.543881, longitude: -121.75136), alwaysMonitor: false),
    // Removed second "P 14 (A Permit)" pin at (38.543917, -121.752908) — it
    // was redundant: ~134 m from P 14 above (covered by its 175 m geofence)
    // and only ~42 m from P 15 below, wasting one of the 19 dynamic slots.
    SeededParkingLot(name: "P 15 (A Permit)", coordinate: CLLocationCoordinate2D(latitude: 38.544290960046, longitude: -121.75283975484), alwaysMonitor: false),
    SeededParkingLot(name: "P 20 (A Permit)", coordinate: CLLocationCoordinate2D(latitude: 38.542929, longitude: -121.753777), alwaysMonitor: false),
    SeededParkingLot(name: "P 21 (A Permit)", coordinate: CLLocationCoordinate2D(latitude: 38.544473, longitude: -121.754748), alwaysMonitor: false),
    SeededParkingLot(name: "P 26 (A Permit)", coordinate: CLLocationCoordinate2D(latitude: 38.541195, longitude: -121.755504), alwaysMonitor: false),
    SeededParkingLot(name: "P 27 (A Permit)", coordinate: CLLocationCoordinate2D(latitude: 38.541563, longitude: -121.754484), alwaysMonitor: false),
    SeededParkingLot(name: "P 41 (A Permit)", coordinate: CLLocationCoordinate2D(latitude: 38.538633, longitude: -121.757204), alwaysMonitor: false),
    SeededParkingLot(name: "P 44 (A Permit)", coordinate: CLLocationCoordinate2D(latitude: 38.535815, longitude: -121.754925), alwaysMonitor: false),
    SeededParkingLot(name: "P 46 (A Permit)", coordinate: CLLocationCoordinate2D(latitude: 38.53472, longitude: -121.75333), alwaysMonitor: false),
    SeededParkingLot(name: "P 52 (A Permit)", coordinate: CLLocationCoordinate2D(latitude: 38.533319, longitude: -121.765773), alwaysMonitor: false),
    SeededParkingLot(name: "P 56A (A Permit)", coordinate: CLLocationCoordinate2D(latitude: 38.535141, longitude: -121.763733), alwaysMonitor: true),
]

@main
struct AggieParkPlaceApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @StateObject private var coordinator = AppCoordinator()
    @StateObject private var ticketManager = TicketManager.shared
    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(coordinator.geo)
                .environmentObject(ticketManager)
                .onAppear { coordinator.bootstrap() } // now only starts location; NOT notification wiring
        }
    }
}

final class AppCoordinator: ObservableObject {
    // Reference the shared instance instead of creating a new one
    let geo = GeoManager.shared

    func bootstrap() {
        geo.bootstrap()
    }
}

// MARK: - Brand palette (Aggie ParkPlace Design System)
// Refined UC-Davis-derived tokens: navy + gold + cream + a lighter
// "Aggie" blue than SwiftUI's stock .blue. See design bundle README.
enum Brand {
    static let navy    = Color(red: 0x0B/255.0, green: 0x2A/255.0, blue: 0x4A/255.0)
    static let navyInk = Color(red: 0x05/255.0, green: 0x1B/255.0, blue: 0x33/255.0)
    static let blue    = Color(red: 0x1E/255.0, green: 0x6F/255.0, blue: 0xB8/255.0)
    static let gold    = Color(red: 0xFD/255.0, green: 0xB5/255.0, blue: 0x15/255.0)
    static let cream   = Color(red: 0xF5/255.0, green: 0xEC/255.0, blue: 0xD4/255.0)
    static let goldInk = Color(red: 0x7A/255.0, green: 0x52/255.0, blue: 0x00/255.0)

    static let screenBackground = adaptive(light: rgb(255, 255, 255), dark: rgb(0, 0, 0))
    static let primaryText = adaptive(light: rgb(11, 42, 74), dark: rgb(242, 242, 242))
    static let secondaryText = adaptive(light: rgb(143, 143, 148), dark: rgb(130, 130, 136))
    static let tertiaryText = adaptive(light: rgb(176, 176, 180), dark: rgb(70, 70, 74))

    static let actionBlue = adaptive(light: rgb(43, 119, 190), dark: rgb(31, 78, 125))
    static let actionBlueStroke = adaptive(light: rgb(88, 151, 210), dark: rgb(47, 111, 174))

    static let cardFill = adaptive(light: rgba(255, 255, 255, 0.88), dark: rgba(39, 39, 37, 0.94))
    static let cardStroke = adaptive(light: rgba(255, 255, 255, 0.95), dark: rgba(255, 255, 255, 0.20))
    static let cardShadow = adaptive(light: rgba(0, 0, 0, 0.10), dark: rgba(0, 0, 0, 0.55))

    static let lockedFill = adaptive(light: rgb(247, 247, 248), dark: rgb(75, 75, 73))
    static let lockedStroke = adaptive(light: rgb(238, 238, 239), dark: rgb(96, 96, 94))
    static let lockedText = adaptive(light: rgb(198, 198, 201), dark: rgb(121, 121, 119))

    static let readyGoldFill = adaptive(light: rgb(255, 239, 206), dark: rgb(118, 96, 58))
    static let readyGoldStroke = adaptive(light: rgb(255, 224, 151), dark: rgb(137, 111, 49))
    static let readyGoldText = adaptive(light: rgb(126, 83, 0), dark: rgb(255, 190, 48))

    static let readySecondaryFill = adaptive(light: rgba(255, 255, 255, 0.92), dark: rgb(72, 72, 70))
    static let readySecondaryStroke = adaptive(light: rgb(241, 241, 242), dark: rgb(96, 96, 94))
    static let readySecondaryText = adaptive(light: rgb(20, 43, 67), dark: rgb(229, 229, 226))

    private static func rgb(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat) -> UIColor {
        UIColor(red: red / 255.0, green: green / 255.0, blue: blue / 255.0, alpha: 1.0)
    }

    private static func rgba(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat, _ alpha: CGFloat) -> UIColor {
        UIColor(red: red / 255.0, green: green / 255.0, blue: blue / 255.0, alpha: alpha)
    }

    private static func adaptive(light: UIColor, dark: UIColor) -> Color {
        Color(UIColor { traits in
            traits.userInterfaceStyle == .dark ? dark : light
        })
    }
}

private struct AdaptiveGlassGroup<Content: View>: View {
    private let spacing: CGFloat
    private let content: () -> Content

    init(spacing: CGFloat = 16, @ViewBuilder content: @escaping () -> Content) {
        self.spacing = spacing
        self.content = content
    }

    var body: some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) {
                content()
            }
        } else {
            content()
        }
        #else
        content()
        #endif
    }
}

private extension View {
    @ViewBuilder
    func appGlassPanel(
        cornerRadius: CGFloat = 12,
        tint: Color? = nil,
        interactive: Bool = false,
        fallbackFill: Color = Color(UIColor.secondarySystemBackground)
    ) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            self.glassEffect(.regular.tint(tint).interactive(interactive), in: shape)
        } else {
            self.background(fallbackFill, in: shape)
        }
        #else
        self.background(fallbackFill, in: shape)
        #endif
    }

    @ViewBuilder
    func appGlassCapsule(
        tint: Color? = nil,
        interactive: Bool = false,
        fallbackFill: Color
    ) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            self.glassEffect(.regular.tint(tint).interactive(interactive), in: Capsule())
        } else {
            self.background(fallbackFill, in: Capsule())
        }
        #else
        self.background(fallbackFill, in: Capsule())
        #endif
    }
}

struct LoadingButton: View {
    let title: String
    @Binding var isLoading: Bool
    let action: () -> Void

    private let height: CGFloat = 50

    var body: some View {
        Button {
            guard !isLoading else { return }
            action()
        } label: {
            ZStack {
                Text(title)
                    .foregroundColor(.white)
                    .font(.headline.weight(.bold))
                    .opacity(isLoading ? 0 : 1)
                if isLoading {
                    ProgressView()
                        .progressViewStyle(.circular)
                        .tint(.white)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .appGlassCapsule(
                tint: Brand.blue.opacity(isLoading ? 0.07 : 0.68),
                interactive: !isLoading,
                fallbackFill: Brand.actionBlue
            )
            .overlay(
                Capsule()
                    .stroke(Brand.actionBlueStroke.opacity(0.85), lineWidth: 1)
            )
            .shadow(color: Brand.actionBlue.opacity(0.18), radius: 8, x: 0, y: 3)
            .contentShape(Rectangle()) // reliable hit test
        }
        .buttonStyle(PressableButtonStyle())          // ← instant press feedback
        .disabled(isLoading)
    }
}

struct StatusBar: View {
    let text: String
    private let height: CGFloat = 36   // 18 for 1 line, ~36 for 2 lines

    var body: some View {
        ZStack {
            Text(text.isEmpty ? " " : text)
                .font(.footnote)
                .foregroundColor(Brand.tertiaryText)
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .minimumScaleFactor(0.95)
        }
        .frame(maxWidth: .infinity)
        .frame(height: height)          // reserves space → no reflow
    }
}

struct PressableButtonStyle: ButtonStyle {
    var scale: CGFloat = 0.97
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scale : 1.0)
            .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
    }
}

struct PayControlsView: View {
    @EnvironmentObject var geo: GeoManager
    @EnvironmentObject var ticketManager: TicketManager
    private let pillH: CGFloat = 46

    private var locked: Bool { !geo.payFlowActive && !geo.paidToday }

    private var ampBG: Color { locked ? Brand.lockedFill : Brand.actionBlue }
    private var ampFG: Color { locked ? Brand.lockedText : .white }
    private var ampStroke: Color { locked ? Brand.lockedStroke : Brand.actionBlueStroke }
    private var paidBG: Color { locked ? Brand.lockedFill : Brand.readyGoldFill }
    private var paidFG: Color { locked ? Brand.lockedText : Brand.readyGoldText }
    private var paidStroke: Color { locked ? Brand.lockedStroke : Brand.readyGoldStroke }
    private var laterBG: Color { locked ? Brand.lockedFill : Brand.readySecondaryFill }
    private var laterFG: Color { locked ? Brand.lockedText : Brand.readySecondaryText }
    private var laterStroke: Color { locked ? Brand.lockedStroke : Brand.readySecondaryStroke }
    private var ampGlassTint: Color { locked ? Color.white.opacity(0.07) : Brand.blue.opacity(0.68) }
    private var paidGlassTint: Color { locked ? Color.white.opacity(0.07) : Brand.gold.opacity(0.22) }
    private var laterGlassTint: Color { locked ? Color.white.opacity(0.07) : Color.white.opacity(0.12) }

    private var pillTone: StatusPill.Tone {
        if geo.paidToday { return .paid }
        if geo.payFlowActive { return .ready }
        return .locked
    }
    private var pillTitle: String {
        if geo.paidToday { return "Paid \u{2713}" }
        if geo.payFlowActive { return "Ready" }
        return "Locked"
    }
    private var subtitleText: String {
        if geo.paidToday { return "You\u{2019}ve paid for parking today." }
        if geo.payFlowActive { return "Mark as paid or set a reminder." }
        return "Unlocks after you enter a UC Davis lot."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {

            HStack {
                Text("Parking payment")
                    .font(.headline.weight(.bold))
                    .foregroundColor(Brand.primaryText)
                Spacer()
                StatusPill(title: pillTitle, tone: pillTone)
            }

            Text(subtitleText)
            .font(.subheadline)
            .foregroundColor(Brand.secondaryText)

            if geo.paidToday {
                HStack {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundColor(Brand.goldInk)
                        .font(.title2)
                    Text("Paid today")
                        .font(.headline)
                        .foregroundColor(Brand.goldInk)
                }
                .frame(maxWidth: .infinity, minHeight: pillH)
                .appGlassPanel(
                    cornerRadius: 12,
                    tint: Brand.gold.opacity(0.22),
                    fallbackFill: Brand.gold.opacity(0.28)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(Brand.readyGoldStroke.opacity(0.8), lineWidth: 1)
                )
            } else {
            // Open AMP — primary CTA (solid Aggie blue)
            Button {
                geo.openAmp()
            } label: {
                Text("Open AMP")
                    .font(.headline.weight(.bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.95)
                    .frame(maxWidth: .infinity, minHeight: pillH)
                    .contentShape(Rectangle())
            }
            .foregroundColor(ampFG)
            .appGlassPanel(
                cornerRadius: 12,
                tint: ampGlassTint,
                interactive: !locked,
                fallbackFill: ampBG
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(ampStroke.opacity(0.9), lineWidth: 1)
            )
            .disabled(locked)

            // Two equal-sized action buttons
            HStack(spacing: 12) {
                Button {
                    geo.markPaidFromUI()
                } label: {
                    Text("I paid")
                        .font(.subheadline.weight(.bold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.95)
                        .frame(maxWidth: .infinity, minHeight: pillH)
                        .contentShape(Rectangle())
                }
                .foregroundColor(paidFG)
                .appGlassPanel(
                    cornerRadius: 12,
                    tint: paidGlassTint,
                    interactive: !locked,
                    fallbackFill: paidBG
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(paidStroke.opacity(0.9), lineWidth: 1)
                )
                .disabled(locked)

                Button {
                    geo.remindLaterFromUI()
                } label: {
                    Text("Remind me later")
                        .font(.subheadline.weight(.bold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.90)
                        .frame(maxWidth: .infinity, minHeight: pillH)
                        .contentShape(Rectangle())
                }
                .foregroundColor(laterFG)
                .appGlassPanel(
                    cornerRadius: 12,
                    tint: laterGlassTint,
                    interactive: !locked,
                    fallbackFill: laterBG
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(laterStroke.opacity(0.9), lineWidth: 1)
                )
                .disabled(locked)
            }
            } // end !paidToday branch

            if ticketManager.enforcementReportingAvailable {
                // Report Enforcement — outline (non-shouty) per design system.
                // Disabled while a write is in flight (or before any GPS fix
                // arrives) so a stuck button can't fire repeated taps into
                // Firestore while still surfacing visual progress.
                let canReport = !ticketManager.isReporting && geo.lastKnownCoordinate != nil
                Button {
                    if let loc = geo.lastKnownCoordinate {
                        ticketManager.reportTicket(at: loc)
                    }
                } label: {
                    HStack(spacing: 8) {
                        if ticketManager.isReporting {
                            ProgressView()
                                .progressViewStyle(.circular)
                                .tint(Brand.navy)
                        } else {
                            Image(systemName: "exclamationmark.triangle.fill")
                        }
                        Text(ticketManager.isReporting ? "Reporting…" : "Report Enforcement")
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(canReport ? Brand.navy : Brand.lockedText)
                    .frame(maxWidth: .infinity, minHeight: pillH)
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(Brand.navy.opacity(canReport ? 0.18 : 0.08), lineWidth: 1)
                    )
                    .appGlassPanel(
                        cornerRadius: 12,
                        tint: Color.white.opacity(0.10),
                        interactive: canReport,
                        fallbackFill: Brand.readySecondaryFill
                    )
                }
                .disabled(!canReport)
                .padding(.top, 4)
            }
        }
        .padding()
        .appGlassPanel(
            cornerRadius: 20,
            tint: Color.white.opacity(0.13),
            fallbackFill: Brand.cardFill
        )
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(Brand.cardStroke, lineWidth: 1)
        )
        .shadow(color: Brand.cardShadow, radius: 24, x: 0, y: 16)
    }
}

// Small, readable state chip. Tone-driven so fg/bg can diverge
// (locked: muted blue; ready/paid: gold on gold-tint).
private struct StatusPill: View {
    enum Tone { case locked, ready, paid }
    let title: String
    let tone: Tone

    private var bg: Color {
        switch tone {
        case .locked:        return Brand.lockedFill
        case .ready, .paid:  return Brand.readyGoldFill.opacity(0.72)
        }
    }
    private var fg: Color {
        switch tone {
        case .locked:        return Brand.lockedText
        case .ready, .paid:  return Brand.readyGoldText
        }
    }
    private var stroke: Color {
        switch tone {
        case .locked:        return Brand.lockedStroke
        case .ready, .paid:  return Brand.readyGoldStroke
        }
    }
    var body: some View {
        Text(title)
            .font(.caption2).bold()
            .tracking(0.8)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .foregroundColor(fg)
            .appGlassCapsule(tint: bg, fallbackFill: bg)
            .overlay(Capsule().stroke(stroke.opacity(0.85), lineWidth: 1))
    }
}

// Light haptic on taps
private func hapticLight() {
    UIImpactFeedbackGenerator(style: .light).impactOccurred()
}


struct ContentView: View {
    @EnvironmentObject var geo: GeoManager
    @EnvironmentObject var ticketManager: TicketManager

    var body: some View {
        AdaptiveGlassGroup(spacing: 14) {
            GeometryReader { proxy in
                ScrollView(showsIndicators: false) {
                    VStack(spacing: 0) {
                        Text("Aggie ParkPlace")
                            .font(.system(size: 30, weight: .bold))
                            .foregroundColor(Brand.primaryText)
                            .padding(.bottom, 10)

                        Text("Notifies you when you enter a UC Davis lot.")
                            .font(.system(size: 16, weight: .regular))
                            .foregroundColor(Brand.secondaryText)
                            .multilineTextAlignment(.center)
                            .lineLimit(1)
                            .minimumScaleFactor(0.82)
                            .allowsTightening(true)
                            .frame(maxWidth: 340)
                            .padding(.bottom, 22)

                        if !ticketManager.recentReports.isEmpty {
                            HStack(spacing: 10) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundColor(Brand.gold)
                                Text("Enforcement reported nearby!")
                                    .font(.headline)
                                    .foregroundColor(Brand.cream)
                                Spacer()
                            }
                            .padding()
                            .frame(maxWidth: .infinity)
                            .appGlassPanel(
                                cornerRadius: 12,
                                tint: Brand.navy.opacity(0.55),
                                fallbackFill: Brand.navy
                            )
                            .padding(.bottom, 18)
                        }

                        VStack(spacing: 6) {
                            Text("Location permission: \(geo.permissionLabel)")
                                .font(.subheadline)
                                .foregroundColor(Brand.tertiaryText)
                            Text("Arrival alerts require “Always” Location and Notifications.")
                                .font(.footnote)
                                .foregroundColor(Brand.tertiaryText)
                                .multilineTextAlignment(.center)
                                .lineLimit(2)
                                .frame(maxWidth: 300)
                        }
                        .padding(.bottom, 38)

                        LoadingButton(title: "Refresh lots now", isLoading: $geo.isSearching) {
                            geo.checkAuthorizationAndProceed()
                        }
                        .padding(.bottom, 18)

                        StatusBar(text: geo.statusText)
                            .foregroundColor(Brand.tertiaryText)
                            .padding(.bottom, 26)

                        if geo.needsSettingsHop {
                            Button("Open Settings") { geo.openSettings() }
                                .font(.footnote.weight(.semibold))
                                .foregroundColor(Brand.actionBlue)
                                .padding(.horizontal, 14).padding(.vertical, 8)
                                .appGlassCapsule(
                                    tint: Brand.blue.opacity(0.12),
                                    interactive: true,
                                    fallbackFill: Brand.blue.opacity(0.12)
                                )
                                .padding(.bottom, 16)
                        }

                        PayControlsView()

                        if geo.needsAlwaysUpgrade {
                            Button {
                                geo.openSettings()
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "exclamationmark.triangle.fill")
                                    Text("Background alerts off — tap to enable Always location")
                                        .lineLimit(2)
                                        .multilineTextAlignment(.center)
                                }
                            }
                            .font(.footnote.weight(.semibold))
                            .foregroundColor(Brand.readyGoldText)
                            .padding(.horizontal, 14).padding(.vertical, 10)
                            .appGlassCapsule(
                                tint: Brand.gold.opacity(0.28),
                                interactive: true,
                                fallbackFill: Brand.gold.opacity(0.28)
                            )
                            .padding(.top, 16)
                        }

                        if geo.notificationDenied {
                            Button("Enable notifications") { geo.openSettings() }
                                .font(.footnote.weight(.semibold))
                                .foregroundColor(Brand.readyGoldText)
                                .padding(.horizontal, 14).padding(.vertical, 8)
                                .appGlassCapsule(
                                    tint: Brand.gold.opacity(0.28),
                                    interactive: true,
                                    fallbackFill: Brand.gold.opacity(0.28)
                                )
                                .padding(.top, 16)
                        }
                    }
                    .padding(.horizontal, 34)
                    .padding(.top, topPadding(for: proxy.size.height))
                    .padding(.bottom, bottomPadding(for: proxy.size.height))
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: proxy.size.height)
                }
                .background(Brand.screenBackground.ignoresSafeArea())
                .animation(nil, value: geo.statusText)
                .animation(nil, value: geo.permissionLabel)
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
                    geo.handleForegroundRefresh()
                }
            }
        }
    }

    private func topPadding(for height: CGFloat) -> CGFloat {
        min(max(height * 0.12, 24), 96)
    }

    private func bottomPadding(for height: CGFloat) -> CGFloat {
        min(max(height * 0.08, 32), 72)
    }
}

// Top of class
/// Phase 2.0 adds a longer global throttle + daily cap to block further banners that day.
final class GeofenceEventRouter {
    static let shared = GeofenceEventRouter()
    private init() {}
    
    // Persisted pending IDs. The on-disk key for the final reminder is kept
    // as "router.pending60ID" so older installs don't lose track of an
    // already-scheduled notification on upgrade.
    private var _pendingT0ID: String? {
        get { UserDefaults.standard.string(forKey: UDKey.pendingT0ID) }
        set { UserDefaults.standard.set(newValue, forKey: UDKey.pendingT0ID) }
    }
    private var _pending30ID: String? {
        get { UserDefaults.standard.string(forKey: UDKey.pending30ID) }
        set { UserDefaults.standard.set(newValue, forKey: UDKey.pending30ID) }
    }
    private var _pendingFinalID: String? {
        get { UserDefaults.standard.string(forKey: UDKey.pendingFinalID) }
        set { UserDefaults.standard.set(newValue, forKey: UDKey.pendingFinalID) }
    }

    private func cancelAllPendingLocked() {
        var toCancel: [String] = []
        if let a = _pendingT0ID { toCancel.append(a) }
        if let b = _pending30ID { toCancel.append(b) }
        if let c = _pendingFinalID { toCancel.append(c) }
        if !toCancel.isEmpty {
            NotificationHandler.cancelPending(toCancel)
            // Also strip any of these that already fired, so a "Paid" tap in
            // the 1-second window before T0 actually appears yanks the banner
            // from the lock screen instead of leaving a stale "Tap to pay"
            // alert sitting next to a "Paid today" UI.
            NotificationHandler.removeDelivered(toCancel)
        }
        _pendingT0ID = nil
        _pending30ID = nil
        _pendingFinalID = nil
        _flowExpiration = nil
    }
    
    // MARK: - Phase 3 stubs (safe to add now)

    func handleUserOpenedNotification() {
        gateQueue.sync {
            ensureDayContextLocked()
            // Do NOT cancel pending follow-ups or mark completed here.
            // The user only tapped the banner (redirected to AMP) and may
            // not have paid. Let the 30m / 60m reminders fire as scheduled.
            _lastNotifyAt = Date()
        }
    }

    func handleUserMarkedPaid() {
        gateQueue.sync {
            ensureDayContextLocked()
            cancelAllPendingLocked()
            _flowStage = .completed
            _lastNotifyAt = Date()
        }
    }

    func handleUserSnooze(requestID: String?) {
        gateQueue.sync {
            ensureDayContextLocked()

            // A non-nil requestID that doesn't match either banner from the
            // *current* chain is a stranded reminder from a chain that has
            // since been reset (e.g., the user ignored both T0 and the 30-min
            // banner, the chain reset 35 min later, and a fresh chain
            // started). Treating that tap as an in-app snooze used to
            // regress the new chain back to .secondScheduled. Ignore it.
            if let rid = requestID,
               rid != _pendingT0ID,
               rid != _pending30ID {
                return
            }

            let cameFrom30 = (requestID != nil && requestID == _pending30ID)

            if cameFrom30 {
                // Snoozed the 30-minute reminder; schedule the final reminder
                // 30 minutes later, which lands about one hour after T0.
                // Cancel pending IDs to keep the T0/30/final invariant clean.
                cancelAllPendingLocked()

                let finalSeconds: TimeInterval = 30 * 60
                let id = NotificationHandler.schedule(
                    title: "Reminder: pay for parking",
                    body: "Final reminder today.",
                    category: "PAY_OPEN",
                    in: finalSeconds
                )
                _pendingFinalID = id
                _flowStage = .finalScheduled

                // Persist an expiration timestamp so the flow auto-expires even
                // if the app is suspended by iOS.
                _flowExpiration = Date().addingTimeInterval(finalSeconds + 5 * 60)
                _lastNotifyAt = Date()
            } else if _flowStage == .finalScheduled {
                // In-app "Remind me later" tapped while the final reminder is
                // already scheduled — do not regress the stage or reschedule a
                // 30-minute reminder. Just record the activity timestamp.
                _lastNotifyAt = Date()
            } else if _flowStage == .secondScheduled {
                // Snoozed at T0 (banner OR in-app) → (re)schedule the 30-minute
                // reminder from *now*. Clear pending IDs to maintain the
                // invariant that the three pending IDs are mutually exclusive.
                cancelAllPendingLocked()
                let id = NotificationHandler.schedule(
                    title: "Pay for parking?",
                    body: "Mark as paid or get one more reminder.",
                    category: "PAY_DECIDE",
                    in: 30 * 60
                )
                _pending30ID = id
                _flowStage = .secondScheduled
                _lastNotifyAt = Date()
            }
            // Other states (.none, .completed, .reminded) are ignored:
            //   • .none     — no chain has started yet; nothing to snooze.
            //   • .completed — user already paid; do not un-complete the day.
            //   • .reminded  — daily cap already hit; do not bypass it.
            // These cases used to fall through to the else branch and silently
            // start a fresh 30-min reminder, which let an in-app tap reset
            // both the cap and the paid status.
        }
    }

    // MARK: - Phase 2.0 state (persisted)
    private enum FlowStage: Int {
        // Raw values are persisted in UserDefaults — never reorder. Raw value
        // 1 was a never-assigned `.initialSent` case that was dropped; if any
        // legacy install has it on disk, the getter falls back to `.none`.
        case none            = 0
        case secondScheduled = 2
        case finalScheduled  = 3
        case completed       = 4
        case reminded        = 5
    }

    // Keys for UserDefaults
    private enum UDKey {
        static let flowDay        = "router.flowDay"
        static let flowStage      = "router.flowStage"
        static let lastNotify     = "router.lastNotifyAt"
        static let pendingT0ID    = "router.pendingT0ID"
        static let pending30ID    = "router.pending30ID"
        // Storage key kept as "router.pending60ID" for forward-compat with
        // installs upgrading from before the `_pendingFinalID` rename.
        static let pendingFinalID = "router.pending60ID"
        static let flowExpiration = "router.flowExpiration"
    }

    // Global throttle (Phase 2.0): prevents rapid re-starts of today's chain
    private let globalMinGap: TimeInterval = 120
    // Not used to decide if today's chain may start—that’s globalMinGap + daily cap.

    // After this much inactivity, an in-progress chain (not paid) is reset so
    // a fresh re-entry into a lot can fire a new T0 banner. Without this, the
    // user gets at most one notification per Pacific calendar day even if they
    // park, leave, and re-park hours later.
    //
    // 35 min (not 30) so that the 30-min reminder firing exactly at the gap
    // boundary doesn't immediately make the chain look stale to the next
    // region-enter callback. The user still gets a fresh T0 if they re-park
    // long after the reminder, just not in the same minute it's still buzzing
    // on their lock screen.
    private let chainResetGap: TimeInterval = 35 * 60
    
    // Day formatter (yyyy-MM-dd) — fixed Pacific time zone so the "day"
    // boundary never shifts when the user changes time zones mid-chain.
    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "America/Los_Angeles") ?? .current
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    // Day + stage state
    private var _flowDay: String? {
        get { UserDefaults.standard.string(forKey: UDKey.flowDay) }
        set { UserDefaults.standard.set(newValue, forKey: UDKey.flowDay) }
    }
    private var _flowStage: FlowStage {
        get {
            let raw = UserDefaults.standard.integer(forKey: UDKey.flowStage)
            return FlowStage(rawValue: raw) ?? .none
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: UDKey.flowStage) }
    }
    
    private var _lastNotifyAt: Date? {
        get { UserDefaults.standard.object(forKey: UDKey.lastNotify) as? Date }
        set { UserDefaults.standard.set(newValue, forKey: UDKey.lastNotify) }
    }

    /// Persisted expiration date for the "finalScheduled" stage.
    /// Replaces unreliable `asyncAfter` timers that never fire when suspended.
    private var _flowExpiration: Date? {
        get { UserDefaults.standard.object(forKey: UDKey.flowExpiration) as? Date }
        set { UserDefaults.standard.set(newValue, forKey: UDKey.flowExpiration) }
    }

    // Helpers
    private func todayString(_ date: Date = Date()) -> String {
        Self.dayFormatter.string(from: date)
    }

    private func ensureDayContextLocked(now: Date = Date()) {
        let today = todayString(now)
        if _flowDay != today {
            cancelAllPendingLocked()
            _flowDay = today
            _flowStage = .none
            _lastNotifyAt = nil                  // ← reset daily throttle
            _flowExpiration = nil
        }
        // Expire finalScheduled if the persisted expiration has passed
        // (handles app suspension where asyncAfter won't fire).
        if _flowStage == .finalScheduled, let exp = _flowExpiration, now >= exp {
            if let id = _pendingFinalID { NotificationHandler.cancelPending([id]) }
            _flowStage = .reminded
            _pendingFinalID = nil
            _flowExpiration = nil
        }
        // Reset a stale, in-progress chain so that a fresh re-entry into a
        // lot can post a new T0 banner. Without this, the first entry of the
        // day starts a chain that blocks every subsequent entry until
        // midnight Pacific — re-parking a couple of hours later would
        // silently fire nothing.
        //
        // `.reminded` is excluded: it's the terminal state after the final
        // reminder fires without payment. The snooze handler explicitly
        // documents that this state is the daily cap and must not be
        // bypassed; previously this branch reset `.reminded` to `.none`
        // after 35 min, which let a single day generate unlimited chains.
        if _flowStage != .none && _flowStage != .completed && _flowStage != .reminded,
           let last = _lastNotifyAt,
           now.timeIntervalSince(last) >= chainResetGap {
            cancelAllPendingLocked()
            _flowStage = .none
            _lastNotifyAt = nil
        }
    }

    private func passesGlobalThrottleLocked(now: Date = Date()) -> Bool {
        guard let last = _lastNotifyAt else { return true }
        return now.timeIntervalSince(last) >= globalMinGap
    }

    private func canStartTodayLocked(now: Date = Date()) -> Bool {
        ensureDayContextLocked(now: now)
        // Only allow a chain if none has started today, and throttle bounce.
        guard _flowStage == .none else { return false }
        return passesGlobalThrottleLocked(now: now)
    }

    @discardableResult
    private func markChainStartedLocked(now: Date = Date()) -> Bool {
        guard canStartTodayLocked(now: now) else { return false }
        // Stage is set to .secondScheduled by scheduleFollowUpsLocked immediately after,
        // so we just mark the day and throttle here.
        _flowDay = todayString(now)
        _lastNotifyAt = now
        return true
    }

    // Temporary micro-dedupe to absorb paired enter/inside callbacks
    // AFTER (properties)
    private let gateQueue = DispatchQueue(label: "GeofenceEventRouter.gate")

    
    // Inside GeofenceEventRouter
    private func scheduleFollowUpsLocked() {
        let id = NotificationHandler.schedule(
            title: "Pay for parking?",
            body: "Mark as paid or get one more reminder.",
            category: "PAY_DECIDE",
            in: 30 * 60,
            completion: { error in
                #if DEBUG
                if let error = error {
                    print("30-min reminder schedule failed: \(error.localizedDescription)")
                }
                #endif
            }
        )
        _pending30ID = id
        _flowStage = .secondScheduled
        _lastNotifyAt = Date()
    }

    func handleRegionEnter(regionID: String) {
        // Generate the T0 reqID up front so it can be persisted *inside* the
        // gate alongside the chain's other pending IDs. Without this, an "I
        // paid" tap during the 1-second pre-fire window had no ID to cancel.
        let t0ID = UUID().uuidString
        var shouldPostT0 = false
        gateQueue.sync {
            if markChainStartedLocked() {
                scheduleFollowUpsLocked()
                _pendingT0ID = t0ID
                shouldPostT0 = true
            }
        }
        if shouldPostT0 {
            NotificationHandler.notifyPayNow(
                id: t0ID,
                title: "Entered UC Davis parking",
                body: "Tap to pay for parking."
            )
            DispatchQueue.main.async { GeoManager.shared.payFlowActive = true }
        }
    }

    func handleRegionInside(regionID: String) {
        let t0ID = UUID().uuidString
        var shouldPostT0 = false
        gateQueue.sync {
            if markChainStartedLocked() {
                scheduleFollowUpsLocked()
                _pendingT0ID = t0ID
                shouldPostT0 = true
            }
        }
        if shouldPostT0 {
            NotificationHandler.notifyPayNow(
                id: t0ID,
                title: "In UC Davis parking",
                body: "Tap to pay for parking."
            )
            DispatchQueue.main.async { GeoManager.shared.payFlowActive = true }
        }
    }

    // MARK: - Public query for UI sync
    /// Returns whether today's flow has reached `.completed` (user marked paid).
    func isPaidToday() -> Bool {
        var result = false
        gateQueue.sync {
            ensureDayContextLocked()
            result = (_flowStage == .completed)
        }
        return result
    }

    /// Returns whether today's flow is active (chain started but not completed).
    func isFlowActiveToday() -> Bool {
        var result = false
        gateQueue.sync {
            ensureDayContextLocked()
            let s = _flowStage
            result = (s == .secondScheduled || s == .finalScheduled)
        }
        return result
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    let notif = NotificationHandler()

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        let center = UNUserNotificationCenter.current()
        center.delegate = notif
        NotificationHandler.registerCategories(center)

        // Configure Firebase once, then start Firestore-dependent services.
        configureOptionalFirebase()
        TicketManager.shared.bootstrapIfNeeded()

        // Only prompt if the user hasn't been asked yet; otherwise just sync the current status.
        center.getNotificationSettings { settings in
            if settings.authorizationStatus == .notDetermined {
                center.requestAuthorization(options: [.alert, .sound, .badge]) { granted, error in
                    GeoManager.shared.updateNotificationAuthFromPrompt(granted: granted, error: error)
                }
            } else {
                let granted = (settings.authorizationStatus == .authorized
                            || settings.authorizationStatus == .provisional
                            || settings.authorizationStatus == .ephemeral)
                GeoManager.shared.updateNotificationAuthFromPrompt(granted: granted, error: nil)
            }
        }

        // Background location launch: GeoManager.shared.lm already has its
        // delegate set in init(), so it receives pending region callbacks.
        // A second CLLocationManager here would just duplicate them.
        if launchOptions?[.location] != nil {
            GeoManager.shared.ensureSentinelArmed()
            GeoManager.shared.requestSentinelState()
        }
        return true
    }

    private func configureOptionalFirebase() {
        #if canImport(FirebaseCore)
        guard FirebaseApp.app() == nil else { return }
        guard Bundle.main.path(forResource: "GoogleService-Info", ofType: "plist") != nil else {
            print("GoogleService-Info.plist not found; skipping Firebase services.")
            return
        }
        FirebaseApp.configure()
        #endif
    }
}

// MARK: - Location / Geofencing (permission-safe)
final class GeoManager: NSObject, ObservableObject, CLLocationManagerDelegate {
    static let shared = GeoManager() // Make it a singleton
    
    private let lm = CLLocationManager()
    @Published var statusText: String = "Requesting location permission…"
    @Published var lots: [Lot] = []
    @Published var needsSettingsHop: Bool = false
    @Published var permissionLabel: String = "Not determined"
    @Published var needsAlwaysUpgrade: Bool = false
    @Published var notificationDenied: Bool = false
    @Published var isSearching: Bool = false
    private var _isSearchingBacking = false
    @Published var payFlowActive: Bool = false   // show in-app controls when a chain is active
    @Published var paidToday: Bool = false

    private let stateLock = NSRecursiveLock()
    private var _lastKnownLocation: CLLocation?
    private var _precisionModeActive = false
    private var _regionApplyToken: UInt64 = 0
    private var lastKnownLocation: CLLocation? {
        get { stateLock.lock(); defer { stateLock.unlock() }; return _lastKnownLocation }
        set { stateLock.lock(); defer { stateLock.unlock() }; _lastKnownLocation = newValue }
    }
    private var precisionModeActive: Bool {
        get { stateLock.lock(); defer { stateLock.unlock() }; return _precisionModeActive }
        set { stateLock.lock(); defer { stateLock.unlock() }; _precisionModeActive = newValue }
    }
    private var regionApplyToken: UInt64 {
        get { stateLock.lock(); defer { stateLock.unlock() }; return _regionApplyToken }
        set { stateLock.lock(); defer { stateLock.unlock() }; _regionApplyToken = newValue }
    }
    var lastKnownCoordinate: CLLocationCoordinate2D? { lastKnownLocation?.coordinate }
    // We used to persist a boolean so we'd ask for Always at most once across
    // all launches. iOS, however, silently no-ops the upgrade prompt after
    // the first attempt, so persisting on the *call* (rather than on a real
    // status change) burned the only chance whenever the prompt didn't show.
    // An in-memory per-session flag avoids spamming Core Location while
    // letting iOS handle its own once-per-install prompt limit.
    private var requestedAlwaysThisSession = false
    private var precisionStopWorkItem: DispatchWorkItem?
    private var foregroundFixBurstWorkItem: DispatchWorkItem?
    private var cachedMaxRegionRadius: CLLocationDistance = 0
    // GeoManager.swift – near your other constants
    private let excludedCoordinates = [
        CLLocationCoordinate2D(latitude: 38.547401850985445, longitude: -121.76088731557454)
    ]
    private var monitoredSentinel: CLCircularRegion?
    private let showPrecisionStatusUI = false

    // MARK: - Campus sentinel (always-armed wake region)
    static let campusSentinelID = "campus.sentinel"

    func campusSentinel() -> CLCircularRegion {
        // Cover west-campus lots when the device supports a wider monitored
        // region. Some devices cap this near 1 km, so pinned lot regions below
        // still provide coverage for known missing lots.
        let maxRadius = lm.maximumRegionMonitoringDistance
        let radius = maxRadius > 0 ? min(maxRadius, desiredCampusSentinelRadius) : desiredCampusSentinelRadius
        let r = CLCircularRegion(center: campusCenter,
                                 radius: radius,
                                 identifier: Self.campusSentinelID)
        r.notifyOnEntry = true
        r.notifyOnExit = false
        return r
    }

    /// Ask CL for current sentinel state (used on background wakes)
    func requestSentinelState() {
        // Always cross-check the cached `monitoredSentinel` against
        // `lm.monitoredRegions` — iOS can drop a monitored region under
        // memory pressure, in which case `requestState` against a stale
        // reference silently returns nothing.
        if let active = lm.monitoredRegions
            .first(where: { $0.identifier == Self.campusSentinelID }) as? CLCircularRegion {
            monitoredSentinel = active
            lm.requestState(for: active)
            return
        }
        // Sentinel was dropped (or never armed). Re-arm and request again.
        // ensureSentinelArmed always assigns monitoredSentinel before
        // returning, so no extra unwrap is needed afterwards.
        monitoredSentinel = nil
        ensureSentinelArmed()
        if let sentinel = monitoredSentinel {
            lm.requestState(for: sentinel)
        }
    }


    private let campusGateMeters: CLLocationDistance = 15_000 // 15 km

    private func nearCampus(_ loc: CLLocation) -> Bool {
        let cc = CLLocation(latitude: campusCenter.latitude, longitude: campusCenter.longitude)
        return loc.distance(from: cc) <= campusGateMeters
    }

    // Returns true if this coordinate is within `threshold` metres of any excluded point
    private func isExcluded(_ coordinate: CLLocationCoordinate2D, threshold: CLLocationDistance = 50) -> Bool {
        let candidateLocation = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
        return excludedCoordinates.contains { exclusion in
            let excludedLocation = CLLocation(latitude: exclusion.latitude, longitude: exclusion.longitude)
            return candidateLocation.distance(from: excludedLocation) < threshold
        }
    }
    
    private struct ParkingCandidate {
        let region: CLCircularRegion
        let name: String
        let alwaysMonitor: Bool
    }
    private func setStatus(_ s: String) {
        onMain { if self.statusText != s { self.statusText = s } }
    }

    // Make the initializer private so only the singleton can be created
    private override init() {
        super.init()
        lm.delegate = self  // Set early so background launches receive events
        cachedMaxRegionRadius = lm.maximumRegionMonitoringDistance
    }
    
    // Small helper to guarantee main-thread updates for @Published state.
    private func onMain(_ work: @escaping () -> Void) {
        if Thread.isMainThread { work() } else { DispatchQueue.main.async(execute: work) }
    }

    // Dedupe by ~10 m grid to avoid near-duplicates
    private func key(_ c: CLLocationCoordinate2D) -> String {
        let lat = (c.latitude * 1e4).rounded() / 1e4
        let lon = (c.longitude * 1e4).rounded() / 1e4
        return "\(lat),\(lon)"
    }

    private func regionRadius() -> CLLocationDistance {
        cachedMaxRegionRadius > 0 ? min(cachedMaxRegionRadius, desiredGeofenceRadius) : desiredGeofenceRadius
    }

    private func makeParkingRegion(center: CLLocationCoordinate2D) -> CLCircularRegion {
        let region = CLCircularRegion(center: center, radius: regionRadius(), identifier: key(center))
        region.notifyOnEntry = true
        region.notifyOnExit = true
        return region
    }

    private func seededParkingCandidates() -> [ParkingCandidate] {
        seededUCDavisParkingLots.compactMap { lot in
            let c = lot.coordinate
            guard campusLatRange.contains(c.latitude),
                  campusLonRange.contains(c.longitude),
                  !isExcluded(c) else { return nil }
            return ParkingCandidate(region: makeParkingRegion(center: c), name: lot.name, alwaysMonitor: lot.alwaysMonitor)
        }
    }

    private func seededParkingRegionIDs() -> Set<String> {
        Set(seededUCDavisParkingLots.filter(\.alwaysMonitor).map { key($0.coordinate) })
    }

    private func nearestEnteredLotRegion(
        to location: CLLocation,
        in regions: [CLCircularRegion]? = nil
    ) -> CLCircularRegion? {
        let candidates = regions ?? lm.monitoredRegions.compactMap { $0 as? CLCircularRegion }
        return candidates
            .filter { $0.identifier != Self.campusSentinelID }
            .compactMap { region -> (region: CLCircularRegion, distance: CLLocationDistance)? in
                let center = CLLocation(latitude: region.center.latitude, longitude: region.center.longitude)
                let distance = location.distance(from: center)
                return distance <= region.radius ? (region, distance) : nil
            }
            .min { $0.distance < $1.distance }?
            .region
    }

    @discardableResult
    private func activatePayFlowIfAlreadyInsideLot(
        at location: CLLocation,
        regions: [CLCircularRegion]? = nil
    ) -> Bool {
        guard let region = nearestEnteredLotRegion(to: location, in: regions) else { return false }
        GeofenceEventRouter.shared.handleRegionInside(regionID: region.identifier)
        // Sync both `paidToday` and `payFlowActive` from the router.
        // `handleRegionInside` may have rolled the day forward (via
        // ensureDayContextLocked), so the cached `paidToday=true` from
        // yesterday must be cleared too — not just `payFlowActive`.
        syncPaidState()
        return true
    }

    private func ensureSeededParkingRegionsArmed() {
        let work = {
            var alreadyMonitored = Set(self.lm.monitoredRegions.map { $0.identifier })
            // Reserve room for the campus sentinel + dynamic regions added later
            // by applyMonitoredRegions. Apple caps total regions at 20 per app.
            for candidate in self.seededParkingCandidates()
            where candidate.alwaysMonitor && alreadyMonitored.insert(candidate.region.identifier).inserted {
                guard alreadyMonitored.count <= maxActiveGeofences else { break }
                self.lm.startMonitoring(for: candidate.region)
            }
        }
        if Thread.isMainThread { work() } else { DispatchQueue.main.async(execute: work) }
    }

    private func mergeSeededCandidates(with dynamicCandidates: [ParkingCandidate]) -> [ParkingCandidate] {
        var merged = seededParkingCandidates()
        for candidate in dynamicCandidates {
            let candidateCenter = CLLocation(
                latitude: candidate.region.center.latitude,
                longitude: candidate.region.center.longitude
            )
            let alreadyCovered = merged.contains { existing in
                if existing.region.identifier == candidate.region.identifier { return true }
                let existingCenter = CLLocation(
                    latitude: existing.region.center.latitude,
                    longitude: existing.region.center.longitude
                )
                return candidateCenter.distance(from: existingCenter) < 40
            }
            if !alreadyCovered { merged.append(candidate) }
        }
        return merged
    }
    
    // ---- Entry point ----
    func bootstrap() {
        lm.pausesLocationUpdatesAutomatically = true
        updatePermissionLabel()
        checkAuthorizationAndProceed()
        checkNotificationAuthorization()
        syncPaidState()
    }

    func handleForegroundRefresh() {
        checkAuthorizationAndProceed()
        checkNotificationAuthorization()
        syncPaidState()
    }

    /// Sync UI flags with the persisted flow stage in GeofenceEventRouter.
    /// Keeps the pay controls available for the entire active chain, including
    /// after the user has driven away from the lot — they may still need to
    /// tap "I paid" once they remember they parked. The chain itself caps the
    /// window (final reminder + grace expires it), and `didExitRegion` no
    /// longer relocks while the chain is active.
    func syncPaidState() {
        let router = GeofenceEventRouter.shared
        let paid = router.isPaidToday()
        let active = router.isFlowActiveToday()

        onMain {
            self.paidToday = paid
            self.payFlowActive = active && !paid
        }
    }

    private func updatePermissionLabel() {
        // safe to write via onMain to avoid “Publishing changes from background threads” warnings
        switch lm.authorizationStatus {
        case .authorizedAlways:
            onMain {
                self.permissionLabel = "Always"
                self.needsAlwaysUpgrade = false
            }
        case .authorizedWhenInUse:
            onMain {
                self.permissionLabel = "While Using the App"
                // iOS suppresses `requestAlwaysAuthorization()` after the
                // first attempt, so the small status string is the user's
                // only signal today. Promote it to a real `@Published`
                // flag so the UI can show a persistent banner.
                self.needsAlwaysUpgrade = true
                if !self.statusText.lowercased().contains("background") {
                    self.statusText = "Location ready (While Using). Background arrival alerts require “Always”."
                }
            }
        case .denied, .restricted:
            onMain {
                self.permissionLabel = "Never / Ask Next Time or When I Share"
                self.needsAlwaysUpgrade = false
            }
        case .notDetermined:
            onMain {
                self.permissionLabel = "Not determined"
                self.needsAlwaysUpgrade = false
            }
        @unknown default:
            onMain {
                self.permissionLabel = "Unknown"
                self.needsAlwaysUpgrade = false
            }
        }
    }
    
    private func maybeRequestAlwaysUpgrade() {
        guard lm.authorizationStatus == .authorizedWhenInUse else { return }
        guard !requestedAlwaysThisSession else { return }
        requestedAlwaysThisSession = true
        lm.requestAlwaysAuthorization()
    }
    
    private func stopAllRegions(except ids: Set<String> = []) {
        let work = {
            // Bump token so any in-flight applyMonitoredRegions bails.
            self.regionApplyToken &+= 1
            let toStop = Array(self.lm.monitoredRegions.compactMap { $0 as? CLCircularRegion })
                .filter { !ids.contains($0.identifier) }
            for region in toStop { self.lm.stopMonitoring(for: region) }
        }
        if Thread.isMainThread { work() } else { DispatchQueue.main.async(execute: work) }
    }

    // Open AMP app (fallback to web)
    func openAmp() {
        onMain {
            let openWeb = {
                if let web = URL(string: "https://aimsmobilepay.com") {
                    UIApplication.shared.open(web)
                }
            }
            guard let appURL = URL(string: "aimsmobilepay://") else {
                openWeb()
                return
            }
            UIApplication.shared.open(appURL, options: [:]) { opened in
                if !opened {
                    DispatchQueue.main.async(execute: openWeb)
                }
            }
        }
    }

    private func startPrecisionMode(duration: TimeInterval = 120, reason: String) {
        let doStart = { [self] in
            guard !self.precisionModeActive else { return }
            // allowsBackgroundLocationUpdates requires Always authorization;
            // setting it with WhenInUse can crash on iOS 14+.
            guard self.lm.authorizationStatus == .authorizedAlways else { return }
            self.precisionModeActive = true

            self.lm.allowsBackgroundLocationUpdates = true
            self.lm.pausesLocationUpdatesAutomatically = false
            self.lm.activityType = .automotiveNavigation
            self.lm.desiredAccuracy = kCLLocationAccuracyBest
            self.lm.distanceFilter = 10
            self.lm.startUpdatingLocation()

            if self.showPrecisionStatusUI {
                self.setStatus("Precision mode (\(reason))")
            } else {
                #if DEBUG
                print("[Precision] start (\(reason))")
                #endif
            }

            // Cancel any existing timer before scheduling a new one.
            self.precisionStopWorkItem?.cancel()
            let work = DispatchWorkItem { [weak self] in self?.stopPrecisionMode() }
            self.precisionStopWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
        }
        if Thread.isMainThread { doStart() } else { DispatchQueue.main.async(execute: doStart) }
    }

    private func stopPrecisionMode() {
        let doStop = { [self] in
            guard self.precisionModeActive else { return }
            self.precisionStopWorkItem?.cancel()
            self.precisionStopWorkItem = nil
            self.lm.stopUpdatingLocation()
            self.lm.allowsBackgroundLocationUpdates = false
            self.lm.pausesLocationUpdatesAutomatically = true
            self.lm.desiredAccuracy = kCLLocationAccuracyHundredMeters
            self.lm.distanceFilter = kCLDistanceFilterNone
            self.precisionModeActive = false

            if self.showPrecisionStatusUI {
                self.setStatus("Precision mode ended")
            } else {
                #if DEBUG
                print("[Precision] end")
                #endif
            }
        }
        if Thread.isMainThread { doStop() } else { DispatchQueue.main.async(execute: doStop) }
    }

    /// Briefly enables continuous location updates so a fresh fix arrives
    /// after the app comes to the foreground. Significant-location-change
    /// updates do **not** fire while the device is parked, so without this
    /// `lastKnownLocation` can be hundreds of metres stale, breaking the
    /// "I parked, then opened the app" recovery path entirely.
    ///
    /// Foreground-only — does not toggle `allowsBackgroundLocationUpdates`,
    /// so this is safe to run with WhenInUse authorization (precisionMode
    /// stays gated on Always for that reason).
    private func startForegroundFixBurst(duration: TimeInterval = 30) {
        let doStart = { [self] in
            // Precision mode already streams high-accuracy fixes — don't
            // double-up.
            guard !self.precisionModeActive else { return }
            // Without authorization the call is a no-op at the system level,
            // so it's safe to invoke unconditionally.
            self.lm.startUpdatingLocation()

            self.foregroundFixBurstWorkItem?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self = self else { return }
                // Don't kill a precision-mode stream that started during our
                // burst — its own stopPrecisionMode is responsible for cleanup.
                guard !self.precisionModeActive else {
                    self.foregroundFixBurstWorkItem = nil
                    return
                }
                self.lm.stopUpdatingLocation()
                self.foregroundFixBurstWorkItem = nil
            }
            self.foregroundFixBurstWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
        }
        if Thread.isMainThread { doStart() } else { DispatchQueue.main.async(execute: doStart) }
    }

    // In-app "I paid"
    func markPaidFromUI() {
        GeofenceEventRouter.shared.handleUserMarkedPaid()
        onMain {
            self.payFlowActive = false
            self.paidToday = true
            self.stopPrecisionMode()
        }
    }

    // In-app "Remind me later" (same as tapping banner action at T0)
    func remindLaterFromUI() {
        GeofenceEventRouter.shared.handleUserSnooze(requestID: nil)
        // Derive from router state — `handleUserSnooze` no-ops in
        // .completed / .reminded / .none, in which case the buttons should
        // stay locked.
        onMain { self.payFlowActive = GeofenceEventRouter.shared.isFlowActiveToday() }
    }

    
    // GeoManager
    func checkNotificationAuthorization() {
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            self.onMain {
                let allowed: Bool
                switch settings.authorizationStatus {
                case .authorized, .provisional, .ephemeral: allowed = true
                default: allowed = false
                }
                self.notificationDenied = !allowed
                if !allowed { self.setStatus("Notifications are off or quiet. Enable alerts in Settings to get entry reminders.") }
            }
        }
    }

    /// Called once right after the system prompt in AppDelegate.
    func updateNotificationAuthFromPrompt(granted: Bool, error: Error?) {
        onMain {
            self.notificationDenied = !granted
            if !granted {
                self.setStatus("Notifications are off. Enable alerts to get entry reminders.")
            }
            // Optional: log the underlying error in DEBUG
            #if DEBUG
            if let error { print("UN auth error:", error.localizedDescription) }
            #endif
        }
    }

    func ensureSentinelArmed() {
        // If already monitoring, cache the instance and return
        if let s = lm.monitoredRegions
            .first(where: { $0.identifier == Self.campusSentinelID }) as? CLCircularRegion {
            monitoredSentinel = s
            return
        }
        // Otherwise start and retain
        let r = campusSentinel()
        lm.startMonitoring(for: r)
        monitoredSentinel = r
    }

    
    // Centralized permission logic
    func checkAuthorizationAndProceed() {
        updatePermissionLabel()
        switch lm.authorizationStatus {
        case .notDetermined:
            onMain {
                self.setStatus("Requesting permission…")
                self.needsSettingsHop = false
            }
            lm.requestWhenInUseAuthorization()

        case .authorizedWhenInUse:
            onMain { self.needsSettingsHop = false }
            startServices()
            maybeRequestAlwaysUpgrade() // Now only called in the correct context

        case .authorizedAlways:
            onMain { self.needsSettingsHop = false }
            startServices() // No upgrade needed, just start services

        case .denied, .restricted:
            onMain {
                self.needsSettingsHop = true
                self.setStatus("Location denied. Open Settings to enable Ask Next Time, While Using, or Always.")
            }
            stopServices()
            clearData()

        @unknown default:
            onMain { self.setStatus("Unknown authorization state.") }
        }
    }

    func locationManager(_ manager: CLLocationManager, monitoringDidFailFor region: CLRegion?, withError error: Error) {
        onMain { self.statusText = "Monitoring failed: \(error.localizedDescription)" }
    }

    private func stopServices() {
        lm.stopUpdatingLocation()
        lm.stopMonitoringSignificantLocationChanges()
        stopAllRegions()
    }

    private func clearData() {
        onMain { self.lots = [] }
    }

    private func startServices() {
        guard CLLocationManager.isMonitoringAvailable(for: CLCircularRegion.self) else {
            onMain { self.statusText = "Region monitoring unavailable on this device." }
            return
        }
        lm.activityType = .automotiveNavigation
        lm.desiredAccuracy = kCLLocationAccuracyHundredMeters
        lm.startMonitoringSignificantLocationChanges()
        lm.requestLocation()

        // Force fresh fixes on foreground entry. `requestLocation()` may
        // return a cached fix from the drive in (iOS chooses), and SLC
        // updates don't fire while parked — so without this burst the
        // recovery path runs against a stale anchor and never detects
        // "I'm already in a lot".
        startForegroundFixBurst(duration: 30)

        // 🔹 Always ensure the sentinel is armed
        ensureSentinelArmed()
        ensureSeededParkingRegionsArmed()

        self.setStatus("Location ready. Refreshing UC Davis lots…")
        refreshLotsAndRegions()
    }


    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        checkAuthorizationAndProceed()
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let newest = locations.last else { return }

        // Snapshot once so the two derived flags can't disagree if another
        // thread writes the property between the reads. Each lastKnownLocation
        // access acquires the state lock independently.
        let previous = lastKnownLocation
        let isFirstFix = (previous == nil)
        let movedFar = previous.map { newest.distance(from: $0) >= reshuffleThresholdMeters } ?? false

        // Always keep the latest anchor
        lastKnownLocation = newest

        // Only trigger a refresh when not already searching.
        // Read the thread-safe backing bool because this delegate callback
        // can fire on any thread.
        let currentlySearching: Bool = {
            stateLock.lock(); defer { stateLock.unlock() }
            return _isSearchingBacking
        }()
        if !currentlySearching && (isFirstFix || movedFar) {
            refreshLotsAndRegions()
        }
        let nowInside = activatePayFlowIfAlreadyInsideLot(at: newest)
        // If we are near campus and have monitored regions, ramp up temporarily.
        if nearCampus(newest),
           !precisionModeActive,
           nearestRegionDistance(to: newest) < 1000 {          // 1 km is a good threshold
            startPrecisionMode(duration: 90, reason: "near lot")
        }
        // If we already turned precision mode on and this fix is confident
        // enough to confirm we're inside a lot, end precision mode early.
        if precisionModeActive,
           newest.horizontalAccuracy > 0,
           newest.horizontalAccuracy < 25,
           nowInside {
            stopPrecisionMode()
        }

    }

    private func nearestRegionDistance(to loc: CLLocation) -> CLLocationDistance {
        let regions = lm.monitoredRegions.compactMap { $0 as? CLCircularRegion }
            .filter { $0.identifier != Self.campusSentinelID }  // exclude large sentinel
        guard !regions.isEmpty else { return .greatestFiniteMagnitude }
        return regions.map {
            CLLocation(latitude: $0.center.latitude, longitude: $0.center.longitude).distance(from: loc)
        }.min() ?? .greatestFiniteMagnitude
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        onMain {
            // Default message for unexpected errors
            var friendlyMessage = "An unknown location error occurred. Please try again."

            // Check if the error is from Core Location (CLError)
            if let clError = error as? CLError {
                switch clError.code {
                case .locationUnknown:
                    // This is our specific "kCLErrorDomain error 0"
                    friendlyMessage = "Couldn't get a location fix. Try moving outdoors and refreshing. 🛰️"
                case .denied:
                    // This error means the user denied permission in Settings
                    friendlyMessage = "Location access is denied. Please enable it in Settings."
                case .network:
                    // This error means there was a network issue
                    friendlyMessage = "Network issue. Please check your internet connection and try again."
                default:
                    friendlyMessage = "A location service error occurred. Please try again later."
                }
            }
            
            // Update the UI with our new friendly message
            self.setStatus(friendlyMessage)
        }
    }

    func locationManager(_ manager: CLLocationManager,
                         didDetermineState state: CLRegionState,
                         for region: CLRegion) {
        guard let c = region as? CLCircularRegion else { return }

        if c.identifier == Self.campusSentinelID, state == .inside {
            // Woke up and already inside the sentinel → re-arm lots
            refreshLotsAndRegions()
            startPrecisionMode(duration: 90, reason: "inside campus sentinel")
            return
        }

        if state == .inside {
            GeofenceEventRouter.shared.handleRegionInside(regionID: region.identifier)
            // Sync both `paidToday` and `payFlowActive` from the router.
            // `handleRegionInside` may have rolled the day forward (via
            // ensureDayContextLocked), so cached `paidToday=true` from a
            // previous day must be cleared too — not just `payFlowActive`.
            DispatchQueue.main.async { self.syncPaidState() }
        }
    }

    func locationManager(_ manager: CLLocationManager, didEnterRegion region: CLRegion) {
        guard let c = region as? CLCircularRegion else { return }
        if c.identifier == Self.campusSentinelID {
            // Back near campus → re-arm lot regions now
            refreshLotsAndRegions()
            startPrecisionMode(duration: 90, reason: "entered campus sentinel")
            return
        }
        GeofenceEventRouter.shared.handleRegionEnter(regionID: c.identifier)
        // Sync both flags so a new-day chain start clears yesterday's
        // `paidToday=true` along with raising `payFlowActive`.
        DispatchQueue.main.async { self.syncPaidState() }
    }

    // Detect when the user leaves a parking lot
    func locationManager(_ manager: CLLocationManager, didExitRegion region: CLRegion) {
        guard let c = region as? CLCircularRegion else { return }
        if c.identifier == Self.campusSentinelID { return }
        // Only re-lock if the user hasn't paid AND no follow-up reminders are pending.
        DispatchQueue.main.async {
            if !self.paidToday && !GeofenceEventRouter.shared.isFlowActiveToday() {
                self.payFlowActive = false
            }
        }
    }

    // Open Settings when denied
    func openSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        onMain { UIApplication.shared.open(url) }
    }
    
    // MARK: - Search result caching (offline fallback)
    private let cachedLotsKey = "cachedParkingLots"

    private func cacheCandidates(_ candidates: [ParkingCandidate]) {
        let data = candidates.map {
            ["lat": $0.region.center.latitude, "lon": $0.region.center.longitude, "name": $0.name]
        }
        UserDefaults.standard.set(data, forKey: cachedLotsKey)
    }

    private func loadCachedCandidates() -> [ParkingCandidate]? {
        guard let data = UserDefaults.standard.array(forKey: cachedLotsKey) as? [[String: Any]] else { return nil }
        let candidates = data.compactMap { dict -> ParkingCandidate? in
            guard let lat = dict["lat"] as? Double,
                  let lon = dict["lon"] as? Double,
                  let name = dict["name"] as? String else { return nil }
            let coord = CLLocationCoordinate2D(latitude: lat, longitude: lon)
            // Re-apply current bounds and exclusions so an updated exclusion
            // list takes effect on cached results, not just fresh searches.
            guard campusLatRange.contains(coord.latitude),
                  campusLonRange.contains(coord.longitude),
                  !self.isExcluded(coord) else { return nil }
            return ParkingCandidate(region: self.makeParkingRegion(center: coord), name: name, alwaysMonitor: false)
        }
        return candidates.isEmpty ? nil : candidates
    }

    // ---- Existing search API ----
    func refreshLotsAndRegions() {
        // Defensive: do nothing if not authorized
            let status = lm.authorizationStatus
            guard status == .authorizedWhenInUse || status == .authorizedAlways else {
                onMain {
                    self.needsSettingsHop = (status == .denied || status == .restricted)
                    self.setStatus(self.needsSettingsHop
                        ? "Location denied. Open Settings to enable Ask Next Time, While Using, or Always."
                        : "Location permission not granted.")
                    self.lots = []
                }
                return
            }
        // Use last known location or bail if we don't have one
        let current = lastKnownLocation
        if let current, !nearCampus(current) {
            // Pause monitoring if too far
            stopAllRegions(except: Set([Self.campusSentinelID]).union(seededParkingRegionIDs()))
            ensureSeededParkingRegionsArmed()
            onMain {
                self.lots = []
                self.setStatus("Paused (too far from campus) — sentinel and seeded lots armed")
            }
            return
            }

        // Guard against concurrent refreshes using stateLock.
        let shouldProceed: Bool = {
            stateLock.lock()
            defer { stateLock.unlock() }
            guard !_isSearchingBacking else { return false }
            _isSearchingBacking = true
            return true
        }()
        guard shouldProceed else { return }
        onMain { self.isSearching = true }

        let req = MKLocalSearch.Request()
        req.naturalLanguageQuery = "parking"
        req.region = MKCoordinateRegion(center: campusCenter, span: campusSearchSpan)

        MKLocalSearch(request: req).start { [weak self] result, error in
            guard let self = self else { return }
            defer {
                self.stateLock.lock()
                self._isSearchingBacking = false
                self.stateLock.unlock()
                self.onMain { self.isSearching = false }
            }

            if let error = error {
                // Fall back to cached results when offline
                if let cached = self.loadCachedCandidates() {
                    self.setStatus("Using cached lots (offline)")
                    self.applyMonitoredRegions(self.mergeSeededCandidates(with: cached))
                } else {
                    let seeded = self.seededParkingCandidates()
                    if seeded.isEmpty {
                        self.setStatus("Search error: \(error.localizedDescription)")
                    } else {
                        self.setStatus("Using seeded UC Davis lots")
                        self.applyMonitoredRegions(seeded)
                    }
                }
                return
            }
            guard let items = result?.mapItems, !items.isEmpty else {
                let seeded = self.seededParkingCandidates()
                if seeded.isEmpty {
                    self.onMain {
                        self.lots = []
                        self.setStatus("No parking results found.")
                    }
                } else {
                    self.setStatus("Using seeded UC Davis lots")
                    self.applyMonitoredRegions(seeded)
                }
                return
            }

            // Build candidate regions within campus bounds
            let candidates: [ParkingCandidate] = items.compactMap { item in
                let c = item.placemark.coordinate
                guard campusLatRange.contains(c.latitude),
                      campusLonRange.contains(c.longitude),
                      !self.isExcluded(c) else { return nil }

                let name = item.name ?? "Parking"
                return ParkingCandidate(region: self.makeParkingRegion(center: c), name: name, alwaysMonitor: false)
            }

            let mergedCandidates = self.mergeSeededCandidates(with: candidates)
            self.cacheCandidates(mergedCandidates)
            // Start/stop monitoring and update UI based on the anchor we chose
            self.applyMonitoredRegions(mergedCandidates)
        }
    }

    // 1) Recompute anchor inside apply (remove the anchor parameter)
    private func applyMonitoredRegions(_ candidates: [ParkingCandidate]) {
        // Capture the current token; if stopAllRegions bumps it before we
        // reach main, we bail out instead of re-registering stale regions.
        let token = regionApplyToken
        DispatchQueue.global(qos: .userInitiated).async {
            // ⬇️ Use the freshest anchor you have *now*
            let anchor = self.lastKnownLocation
                ?? CLLocation(latitude: campusCenter.latitude, longitude: campusCenter.longitude)

            let pinned = candidates.filter { $0.alwaysMonitor }.sorted {
                let d0 = anchor.distance(from: CLLocation(latitude: $0.region.center.latitude, longitude: $0.region.center.longitude))
                let d1 = anchor.distance(from: CLLocation(latitude: $1.region.center.latitude, longitude: $1.region.center.longitude))
                return d0 < d1
            }

            // Sort dynamic lots by distance to current anchor after the pinned
            // campus lots, so verified omissions do not get trimmed by the
            // 20-region system limit.
            let dynamic = candidates.filter { !$0.alwaysMonitor }.sorted {
                let d0 = anchor.distance(from: CLLocation(latitude: $0.region.center.latitude, longitude: $0.region.center.longitude))
                let d1 = anchor.distance(from: CLLocation(latitude: $1.region.center.latitude, longitude: $1.region.center.longitude))
                return d0 < d1
            }
            let sorted = pinned + dynamic

            var seen = Set<String>()
            var unique: [ParkingCandidate] = []
            unique.reserveCapacity(min(sorted.count, maxActiveGeofences))
            for c in sorted {
                let k = self.key(c.region.center)
                if seen.insert(k).inserted { unique.append(c) }
                if unique.count == maxActiveGeofences { break }
            }

            let selectedRegions = unique.map { $0.region }
            let newLots: [Lot] = unique.map { c in
                let d = anchor.distance(from: CLLocation(latitude: c.region.center.latitude, longitude: c.region.center.longitude))
                return Lot(id: self.key(c.region.center), name: c.name, coordinate: c.region.center, distance: d)
            }.sorted { $0.distance < $1.distance }

            self.onMain {
                // If a newer stopAllRegions or refresh invalidated our token, bail.
                guard self.regionApplyToken == token else { return }

                let selectedIDs = Set(selectedRegions.map { $0.identifier })

                // Stop unselected regions FIRST so we stay under the 20-region/app
                // limit before registering the new ones. Never stop the sentinel.
                for existing in Array(self.lm.monitoredRegions) {
                    if let cr = existing as? CLCircularRegion,
                       cr.identifier != Self.campusSentinelID,
                       !selectedIDs.contains(cr.identifier) {
                        self.lm.stopMonitoring(for: cr)
                    }
                }

                // Then start any new ones not already monitored.
                let alreadyMonitored = Set(self.lm.monitoredRegions.map { $0.identifier })
                for region in selectedRegions where !alreadyMonitored.contains(region.identifier) {
                    self.lm.startMonitoring(for: region)
                }

                // Scoped probe: ask iOS to evaluate state for any region whose
                // center is within 1.5× radius of our current anchor. iOS often
                // has a fresher fix internally than `lastKnownLocation` (which
                // is fed only by significant location changes — those never
                // fire while parked, so a user who opens the app while already
                // in a lot can be hundreds of metres stale). Without this, the
                // `activatePayFlowIfAlreadyInsideLot` fallback below misses the
                // case because it's gated on the same stale anchor.
                //
                // The previous blanket version of this probe caused false
                // "already inside" callbacks when the device was merely near a
                // lot; the 1.5× scope eliminates that — at >262 m from a 175 m
                // region, we don't ask iOS at all.
                if let latestLocation = self.lastKnownLocation {
                    for region in selectedRegions where region.identifier != Self.campusSentinelID {
                        let center = CLLocation(latitude: region.center.latitude,
                                                longitude: region.center.longitude)
                        if latestLocation.distance(from: center) <= region.radius * 1.5 {
                            self.lm.requestState(for: region)
                        }
                    }
                }

                self.lots = newLots
                self.setStatus("Monitoring \(selectedRegions.count) lots")
                if let latestLocation = self.lastKnownLocation {
                    self.activatePayFlowIfAlreadyInsideLot(at: latestLocation, regions: selectedRegions)
                }
            }
        }
    }
} // ← close GeoManager

// MARK: - Notifications
final class NotificationHandler: NSObject, UNUserNotificationCenterDelegate {
    // Existing category (kept for current behavior)
    
    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound])
    }
    
    // Pre-register categories we’ll use in Phase 3 (harmless to register now)
    static var payOpenCategory: UNNotificationCategory {
        // Regular notification, no explicit actions; default tap opens AMP
        UNNotificationCategory(identifier: "PAY_OPEN",
                               actions: [],
                               intentIdentifiers: [],
                               options: [])
    }
    
    static var payDecideCategory: UNNotificationCategory {
        // Decision notification: “Paid” or “Remind me later”
        let paid = UNNotificationAction(identifier: "PAY_MARK_PAID",
                                        title: "Paid",
                                        options: []) // no foreground needed
        let later = UNNotificationAction(identifier: "PAY_REMIND_LATER",
                                         title: "Remind me later",
                                         options: []) // schedule follow-up later
        return UNNotificationCategory(identifier: "PAY_DECIDE",
                                      actions: [paid, later],
                                      intentIdentifiers: [],
                                      options: [])
    }

    static var reportAlertCategory: UNNotificationCategory {
        UNNotificationCategory(identifier: "REPORT_ALERT",
                               actions: [],
                               intentIdentifiers: [],
                               options: [])
    }
    
    /// Register all categories at launch so actions can render when used
    // AFTER (excerpt)
    static func registerCategories(_ center: UNUserNotificationCenter = .current()) {
        center.setNotificationCategories([
            NotificationHandler.payOpenCategory,
            NotificationHandler.payDecideCategory,
            NotificationHandler.reportAlertCategory
        ])
    }
    
    @discardableResult
    static func notifyPayNow(id: String = UUID().uuidString,
                             title: String,
                             body: String) -> String {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.categoryIdentifier = "PAY_DECIDE"  // T0 now has “Paid” / “Remind me later”
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 1, repeats: false)
        let req = UNNotificationRequest(identifier: id, content: content, trigger: trigger)
        UNUserNotificationCenter.current().add(req) { error in
            // iOS only returns an error here for malformed requests; a user
            // who has notifications denied will get success from `add` but
            // see no banner. Still, surface the malformed-request case so
            // it doesn't fail silently.
            #if DEBUG
            if let error = error {
                print("notifyPayNow add failed (id=\(id)): \(error.localizedDescription)")
            }
            #endif
        }
        return id
    }

    static func notifyEnforcementReport(count: Int) {
        guard count > 0 else { return }
        let content = UNMutableNotificationContent()
        content.title = "Enforcement reported nearby"
        content.body = (count == 1)
            ? "A driver reported parking enforcement near campus."
            : "\(count) drivers reported parking enforcement near campus."
        content.sound = .default
        content.categoryIdentifier = "REPORT_ALERT"
        content.threadIdentifier = "enforcement-reports"
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 1, repeats: false)
        let req = UNNotificationRequest(identifier: "report.\(UUID().uuidString)", content: content, trigger: trigger)
        UNUserNotificationCenter.current().add(req) { error in
            #if DEBUG
            if let error = error {
                print("notifyEnforcementReport add failed: \(error.localizedDescription)")
            }
            #endif
        }
    }
    
    static func schedule(id: String = UUID().uuidString,
                         title: String,
                         body: String,
                         category: String,
                         in seconds: TimeInterval,
                         sound: UNNotificationSound? = .default,
                         completion: ((Error?) -> Void)? = nil) -> String {
        // UNTimeIntervalNotificationTrigger requires interval > 0; clamp to avoid a crash.
        let seconds = max(1, seconds)
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = sound
        content.categoryIdentifier = category

        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: seconds, repeats: false)
        let req = UNNotificationRequest(identifier: id, content: content, trigger: trigger)
        UNUserNotificationCenter.current().add(req) { error in
            completion?(error)
        }
        return id
    }
    
    static func cancelPending(_ ids: [String]) {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ids)
    }
    
    static func removeDelivered(_ ids: [String]) {
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ids)
    }
    
    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        
        let reqID = response.notification.request.identifier
        let category = response.notification.request.content.categoryIdentifier
        NotificationHandler.removeDelivered([reqID])
        
        switch response.actionIdentifier {
            
        case "PAY_MARK_PAID":
            GeofenceEventRouter.shared.handleUserMarkedPaid()
            DispatchQueue.main.async {
                GeoManager.shared.payFlowActive = false
                GeoManager.shared.paidToday = true
            }

        case "PAY_REMIND_LATER":
            // The router compares this ID with the stored 30-minute request ID
            // to distinguish T0 from the second reminder.
            let idToPass = (response.notification.request.content.categoryIdentifier == "PAY_DECIDE") ? reqID : nil
            GeofenceEventRouter.shared.handleUserSnooze(requestID: idToPass)
            DispatchQueue.main.async {
                GeoManager.shared.payFlowActive = GeofenceEventRouter.shared.isFlowActiveToday()
            }

        case UNNotificationDefaultActionIdentifier:
            // User tapped the banner → record engagement but keep follow-up
            // reminders scheduled (user may not have paid yet).
            guard category == "PAY_OPEN" || category == "PAY_DECIDE" else { break }
            GeofenceEventRouter.shared.handleUserOpenedNotification()
            DispatchQueue.main.async {
                GeoManager.shared.payFlowActive = GeofenceEventRouter.shared.isFlowActiveToday()
                GeoManager.shared.openAmp()
            }
            
        default:
            break
        }
        completionHandler()
    }
}

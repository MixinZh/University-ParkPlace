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

// Search box focused on campus core. Region radii/caps live in the deterministic
// shared policy used by both the app adapter and its tests.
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
                .environmentObject(OperationalDiagnostics.shared)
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
            VStack(spacing: 0) {
                Spacer(minLength: 220)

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

                if !geo.notificationDeliveryWarnings.isEmpty {
                    VStack(spacing: 8) {
                        ForEach(geo.notificationDeliveryWarnings, id: \.self) { warning in
                            Text(warning)
                                .multilineTextAlignment(.center)
                        }
                        Button("Review notification settings") { geo.openSettings() }
                            .fontWeight(.semibold)
                    }
                    .font(.footnote)
                    .foregroundColor(Brand.readyGoldText)
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .appGlassPanel(
                        cornerRadius: 12,
                        tint: Brand.gold.opacity(0.28),
                        fallbackFill: Brand.gold.opacity(0.28)
                    )
                    .padding(.top, 16)
                }

                DiagnosticsDisclosureView()
                    .padding(.top, 16)

                Spacer(minLength: 90)
            }
            .padding(.horizontal, 34)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Brand.screenBackground.ignoresSafeArea())
            // 👇 Put them HERE on the OUTERMOST container
            .animation(nil, value: geo.statusText)
            .animation(nil, value: geo.permissionLabel)
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
                geo.handleForegroundRefresh()
            }
        }
    }
}

private struct DiagnosticsDisclosureView: View {
    @EnvironmentObject var diagnostics: OperationalDiagnostics

    private var snapshot: DiagnosticSnapshot { diagnostics.snapshot }

    var body: some View {
        DisclosureGroup("Diagnostics") {
            VStack(alignment: .leading, spacing: 8) {
                Text(
                    "Last observed location: \(snapshot.locationAuthorization.rawValue), precision: \(precisionText)"
                )
                Text(notificationText)
                if snapshot.maximumRegionRadiusMeters > 0 {
                    Text(
                        "Last observed desired regions S/P/D: \(snapshot.desiredRegionCounts.sentinel)/\(snapshot.desiredRegionCounts.persistent)/\(snapshot.desiredRegionCounts.dynamic)"
                    )
                    Text(
                        "Last observed active regions S/P/D: \(snapshot.activeRegionCounts.sentinel)/\(snapshot.activeRegionCounts.persistent)/\(snapshot.activeRegionCounts.dynamic), obsolete: \(snapshot.obsoleteRegionCount), failures: \(snapshot.failedRegionCount)"
                    )
                } else {
                    Text("Region inventory: not observed")
                }
                Text(regionRadiusText)
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text(locationFixText(at: context.date))
                }
                Text("Last observed reminder stage: \(snapshot.currentReminderStage.rawValue)")
                Text(launchText)

                if !snapshot.uncoveredSiteNames.isEmpty {
                    Text("Uncovered seeded lots: \(snapshot.uncoveredSiteNames.joined(separator: ", "))")
                }

                ForEach(DiagnosticEventKind.allCases, id: \.rawValue) { kind in
                    if let event = snapshot.events[kind] {
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            Text("\(kind.rawValue): \(eventDescription(event))")
                            Spacer(minLength: 4)
                            Text(event.date, style: .time)
                        }
                    }
                }

                Button("Send test notification") {
                    diagnostics.sendTestNotification()
                }
                .fontWeight(.semibold)
                .padding(.top, 4)
            }
            .padding(.top, 10)
        }
        .font(.footnote)
        .foregroundColor(Brand.tertiaryText)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .appGlassPanel(
            cornerRadius: 12,
            tint: Brand.blue.opacity(0.08),
            fallbackFill: Brand.blue.opacity(0.08)
        )
    }

    private var precisionText: String {
        switch snapshot.preciseLocationEnabled {
        case true: return "precise"
        case false: return "reduced"
        case nil: return "unknown"
        }
    }

    private var notificationText: String {
        guard let settings = snapshot.notificationSettings else {
            return "Last observed notifications: not observed"
        }
        return "Last observed notifications: \(settings.authorization.rawValue), alert \(settings.alert.rawValue), lock \(settings.lockScreen.rawValue), center \(settings.notificationCenter.rawValue), sound \(settings.sound.rawValue), summary \(settings.scheduledDelivery.rawValue), time-sensitive \(settings.timeSensitive.rawValue)"
    }

    private func locationFixText(at date: Date) -> String {
        guard let event = snapshot.events[.locationAccepted],
              case .locationAccepted(
                let recordedAt,
                let sampleAge,
                let accuracy
              ) = event,
              let currentAge = DiagnosticLocationAgePolicy.estimatedCurrentAge(
                sampleAgeWhenAccepted: sampleAge,
                recordedAt: recordedAt,
                now: date
              ) else {
            return "Last accepted fix: none"
        }
        return "Last accepted fix: estimated current age \(Int(currentAge.rounded())) s, accuracy \(Int(accuracy.rounded())) m"
    }

    private var regionRadiusText: String {
        guard snapshot.maximumRegionRadiusMeters > 0 else {
            return "Last observed effective region radius: not observed"
        }
        return "Last observed effective region radius: \(Int(snapshot.maximumRegionRadiusMeters.rounded())) m"
    }

    private var launchText: String {
        guard snapshot.events[.backgroundLaunch] != nil else {
            return "Last recorded launch: not observed"
        }
        return snapshot.wasBackgroundLocationLaunch
            ? "Last recorded launch: background location wake"
            : "Last recorded launch: foreground"
    }

    private func eventDescription(_ event: DiagnosticEvent) -> String {
        switch event {
        case .regionStart(_, let role),
             .regionEnter(_, let role),
             .regionInside(_, let role),
             .regionExit(_, let role):
            return role.rawValue
        case .regionFailure(_, let role, let reason):
            return "\(role?.rawValue ?? "unknownRole") / \(reason.rawValue)"
        case .locationAccepted(_, let age, let accuracy):
            return "age \(Int(age.rounded())) s / accuracy \(Int(accuracy.rounded())) m"
        case .locationRejected(_, let reason):
            return reason.rawValue
        case .notificationAssessment(_, let result):
            return result.rawValue
        case .notificationSchedule(_, let context, let result):
            return "\(context.rawValue) / \(result.rawValue)"
        case .diagnosticTestSchedule(_, let result):
            return result.rawValue
        case .backgroundLaunch(_, let wasLocationLaunch):
            return wasLocationLaunch ? "location wake" : "foreground"
        case .reminderSuppression(_, let reason):
            return reason.rawValue
        }
    }
}

// Top of class
/// Phase 2.0 adds a longer global throttle + daily cap to block further banners that day.
final class LegacyGeofenceEventRouter {
    static let shared = LegacyGeofenceEventRouter()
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
        var diagnosticStage = DiagnosticReminderStage.none
        gateQueue.sync {
            ensureDayContextLocked()
            cancelAllPendingLocked()
            _flowStage = .completed
            _lastNotifyAt = Date()
            diagnosticStage = diagnosticStageLocked()
        }
        OperationalDiagnostics.shared.updateReminderStage(diagnosticStage)
    }

    func handleUserSnooze(requestID: String?) {
        var diagnosticStage = DiagnosticReminderStage.none
        var suppression: DiagnosticReminderSuppressionReason?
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
                diagnosticStage = diagnosticStageLocked()
                suppression = .staleAction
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
            } else {
                suppression = .staleAction
            }
            // Other states (.none, .completed, .reminded) are ignored:
            //   • .none     — no chain has started yet; nothing to snooze.
            //   • .completed — user already paid; do not un-complete the day.
            //   • .reminded  — daily cap already hit; do not bypass it.
            // These cases used to fall through to the else branch and silently
            // start a fresh 30-min reminder, which let an in-app tap reset
            // both the cap and the paid status.
            diagnosticStage = diagnosticStageLocked()
        }
        OperationalDiagnostics.shared.updateReminderStage(diagnosticStage)
        if let suppression {
            OperationalDiagnostics.shared.recordReminderSuppression(suppression)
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

    private func diagnosticStageLocked() -> DiagnosticReminderStage {
        switch _flowStage {
        case .none: return .none
        case .secondScheduled: return .secondScheduled
        case .finalScheduled, .reminded:
            // Legacy `.reminded` had no reliable delivery callback. Keep it at
            // the still-actionable final stage until the transactional reminder
            // migration removes that obsolete state.
            return .finalScheduled
        case .completed: return .completed
        }
    }

    func currentDiagnosticStage() -> DiagnosticReminderStage {
        gateQueue.sync {
            ensureDayContextLocked()
            return diagnosticStageLocked()
        }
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
    private let gateQueue = DispatchQueue(label: "LegacyGeofenceEventRouter.gate")

    
    // Inside GeofenceEventRouter
    private func scheduleFollowUpsLocked() {
        let id = NotificationHandler.schedule(
            title: "Pay for parking?",
            body: "Mark as paid or get one more reminder.",
            category: "PAY_DECIDE",
            in: 30 * 60,
            completion: { error in
                #if DEBUG
                if error != nil {
                    print("30-min reminder schedule failed")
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
        // Register before publishing the ID into router state. Notification
        // action callbacks may arrive off-main and cancel as soon as the ID is
        // visible; registering later could resurrect an already-canceled T0.
        NotificationHandler.preparePendingSubmission(t0ID)
        var shouldPostT0 = false
        var diagnosticStage = DiagnosticReminderStage.none
        gateQueue.sync {
            if markChainStartedLocked() {
                scheduleFollowUpsLocked()
                _pendingT0ID = t0ID
                shouldPostT0 = true
            }
            diagnosticStage = diagnosticStageLocked()
        }
        OperationalDiagnostics.shared.updateReminderStage(diagnosticStage)
        if shouldPostT0 {
            NotificationHandler.submitPreparedPayNow(
                id: t0ID,
                title: "Entered UC Davis parking",
                body: "Tap to pay for parking."
            )
            DispatchQueue.main.async { GeoManager.shared.payFlowActive = true }
        } else {
            NotificationHandler.discardPendingSubmission(t0ID)
            OperationalDiagnostics.shared.recordReminderSuppression(
                .chainAlreadyActiveOrCapped
            )
        }
    }

    func handleRegionInside(regionID: String) {
        let t0ID = UUID().uuidString
        NotificationHandler.preparePendingSubmission(t0ID)
        var shouldPostT0 = false
        var diagnosticStage = DiagnosticReminderStage.none
        gateQueue.sync {
            if markChainStartedLocked() {
                scheduleFollowUpsLocked()
                _pendingT0ID = t0ID
                shouldPostT0 = true
            }
            diagnosticStage = diagnosticStageLocked()
        }
        OperationalDiagnostics.shared.updateReminderStage(diagnosticStage)
        if shouldPostT0 {
            NotificationHandler.submitPreparedPayNow(
                id: t0ID,
                title: "In UC Davis parking",
                body: "Tap to pay for parking."
            )
            DispatchQueue.main.async { GeoManager.shared.payFlowActive = true }
        } else {
            NotificationHandler.discardPendingSubmission(t0ID)
            OperationalDiagnostics.shared.recordReminderSuppression(
                .chainAlreadyActiveOrCapped
            )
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
        // Initialize the singleton and its CLLocationManager synchronously on
        // the main launch thread before any asynchronous notification callback
        // can become the first accessor.
        let geoManager = GeoManager.shared
        let center = UNUserNotificationCenter.current()
        let launchContext: LocationLaunchContext = launchOptions?[.location] == nil
            ? .foreground
            : .backgroundLocation
        OperationalDiagnostics.shared.recordBackgroundLaunch(
            wasLocationLaunch: launchContext == .backgroundLocation
        )
        center.delegate = notif
        NotificationHandler.registerCategories(center)

        // Configure Firebase once, then start Firestore-dependent services.
        configureOptionalFirebase()
        TicketManager.shared.bootstrapIfNeeded()

        // A Core Location relaunch must be prompt-free. iOS may wake the process
        // without UI, so defer first-time notification authorization until a
        // foreground launch.
        geoManager.checkNotificationAuthorization(context: launchContext)

        // Background location launch: GeoManager.shared.lm already has its
        // delegate set in init(), so it receives pending region callbacks.
        // A second CLLocationManager here would just duplicate them.
        if launchContext == .backgroundLocation {
            geoManager.resumeForBackgroundLocationLaunch()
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
final class GeoManager: NSObject, ObservableObject, CLLocationManagerDelegate, LocationLifecycleActionApplying {
    static let shared = GeoManager() // Make it a singleton
    
    private let lm: CLLocationManager
    @Published var statusText: String = "Requesting location permission…"
    @Published var lots: [Lot] = []
    @Published var needsSettingsHop: Bool = false
    @Published var permissionLabel: String = "Not determined"
    @Published var needsAlwaysUpgrade: Bool = false
    // nil means settings have not been observed yet; it is intentionally not
    // conflated with the real `.notDetermined` authorization state.
    @Published private(set) var notificationDeliveryAssessment: NotificationDeliveryAssessment?
    @Published private(set) var notificationDeliveryWarnings: [String] = []
    @Published var isSearching: Bool = false
    @Published private(set) var coverageUncoveredLotNames: [String] = []
    @Published var payFlowActive: Bool = false   // show in-app controls when a chain is active
    @Published var paidToday: Bool = false

    private let stateLock = NSRecursiveLock()
    private var freshLocationCache = FreshLocationCache()
    private let locationSamplePolicy = LocationSamplePolicy(
        maxAge: 30,
        maxHorizontalAccuracy: 100
    )
    private var _precisionModeActive = false
    private let dynamicSearchGate = DynamicSearchGate()
    private let notificationAuthorizationRequestGate = NotificationAuthorizationRequestGate()
    private let notificationSettingsReader: NotificationSettingsReading = NotificationDeliveryAdapter()
    private let notificationObservationGate = NotificationObservationGate()
    private var pendingLifecycleStateRequestIDs = Set<String>()
    private var desiredRegionDescriptors: [RegionDescriptor] = []
    private var backgroundRecoveryOnly = false
    private var regionMonitoringFailureCount = 0
#if DEBUG
    private var _locationSampleRejectionHook: ((LocationSampleRejection) -> Void)?
#endif
    private var precisionModeActive: Bool {
        get { stateLock.lock(); defer { stateLock.unlock() }; return _precisionModeActive }
        set { stateLock.lock(); defer { stateLock.unlock() }; _precisionModeActive = newValue }
    }
#if DEBUG
    var locationSampleRejectionHook: ((LocationSampleRejection) -> Void)? {
        get { stateLock.lock(); defer { stateLock.unlock() }; return _locationSampleRejectionHook }
        set { stateLock.lock(); defer { stateLock.unlock() }; _locationSampleRejectionHook = newValue }
    }
#endif
    var lastKnownCoordinate: CLLocationCoordinate2D? {
        freshCoordinate(at: Date()).map {
            CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude)
        }
    }

    func freshCoordinate(at date: Date) -> GeoPoint? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return freshLocationCache.coordinate(at: date, policy: locationSamplePolicy)
    }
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
    private let showPrecisionStatusUI = false

    // MARK: - Campus sentinel (always-armed wake region)
    static let campusSentinelID = "campus.sentinel"

    func campusSentinel() -> CLCircularRegion {
        // Cover west-campus lots when the device supports a wider monitored
        // region. Some devices cap this near 1 km, so pinned lot regions below
        // still provide coverage for known missing lots.
        let radius = RegionRadiusPolicy.effectiveSentinelRadius(
            deviceMaximum: lm.maximumRegionMonitoringDistance
        )
        let r = CLCircularRegion(center: campusCenter,
                                 radius: radius,
                                 identifier: Self.campusSentinelID)
        r.notifyOnEntry = true
        r.notifyOnExit = false
        return r
    }

    private let campusGateMeters: CLLocationDistance = 15_000 // 15 km

    private func location(from coordinate: GeoPoint) -> CLLocation {
        CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
    }

    private func acceptLocationSample(
        _ sample: LocationSample,
        now: Date
    ) -> (previousFreshCoordinate: GeoPoint?, rejection: LocationSampleRejection?) {
        stateLock.lock()
        defer { stateLock.unlock() }

        let previous = freshLocationCache.coordinate(at: now, policy: locationSamplePolicy)
        if let rejection = freshLocationCache.accept(sample, now: now, policy: locationSamplePolicy) {
            return (previous, rejection)
        }

        return (previous, nil)
    }

    private func recordRejectedLocationForDebug(_ rejection: LocationSampleRejection) {
#if DEBUG
        locationSampleRejectionHook?(rejection)
#endif
    }

    private func diagnosticRejectionReason(
        _ rejection: LocationSampleRejection
    ) -> DiagnosticLocationRejectionReason {
        switch rejection {
        case .stale: return .stale
        case .futureDated: return .futureDated
        case .invalidAccuracy: return .invalidAccuracy
        case .inaccurate: return .inaccurate
        case .invalidCoordinate: return .invalidCoordinate
        case .invalidTimestamp: return .invalidTimestamp
        case .invalidPolicy: return .invalidPolicy
        }
    }

    private func diagnosticRegionFailureReason(
        _ error: Error
    ) -> DiagnosticRegionFailureReason {
        guard let locationError = error as? CLError else { return .unknown }
        switch locationError.code {
        case .denied, .regionMonitoringDenied:
            return .monitoringDenied
        case .regionMonitoringFailure, .regionMonitoringSetupDelayed:
            return .registrationFailed
        default:
            return .unknown
        }
    }

    private var diagnosticLocationAuthorization: DiagnosticLocationAuthorization {
        switch lm.authorizationStatus {
        case .notDetermined: return .notDetermined
        case .authorizedWhenInUse: return .whenInUse
        case .authorizedAlways: return .always
        case .denied: return .denied
        case .restricted: return .restricted
        @unknown default: return .restricted
        }
    }

    private var diagnosticPreciseLocationEnabled: Bool? {
        switch lm.authorizationStatus {
        case .authorizedWhenInUse, .authorizedAlways:
            return lm.accuracyAuthorization == .fullAccuracy
        default:
            return nil
        }
    }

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

        var site: ParkingSite {
            ParkingSite(
                id: region.identifier,
                name: name,
                coordinate: GeoPoint(
                    latitude: region.center.latitude,
                    longitude: region.center.longitude
                )
            )
        }
    }

    private enum ParkingRegionEventKind {
        case entered
        case inside
    }

    private func setStatus(_ s: String) {
        onMain { if self.statusText != s { self.statusText = s } }
    }

    @discardableResult
    private func publishNotificationDelivery(
        snapshot: NotificationSettingsSnapshot,
        observation: UInt64,
        observedAt: Date
    ) -> NotificationDeliveryAssessment {
        dispatchPrecondition(condition: .onQueue(.main))
        let assessment = NotificationDeliveryPolicy.assess(snapshot)
        guard notificationObservationGate.accepts(observation) else {
            return assessment
        }
        OperationalDiagnostics.shared.recordNotificationAssessment(
            snapshot,
            observedAt: observedAt
        )
        notificationDeliveryAssessment = assessment
        notificationDeliveryWarnings = assessment.limitations.compactMap { limitation in
            switch limitation {
            case .notAuthorized:
                if snapshot.authorization == .notDetermined {
                    return "Notification permission is not granted yet. Open the app to enable parking reminders."
                }
                return "Notifications are denied. Enable notifications in Settings to get parking reminders."
            case .provisionalDelivery:
                return "Notifications are delivered quietly until you enable full alerts in Settings."
            case .noVisibleDestination:
                return "Notifications have no visible destination. Enable Lock Screen, Notification Center, or Banners in Settings."
            case .alertsDisabled:
                return "Notification banners are off. Parking reminders can still appear on the Lock Screen or in Notification Center."
            case .soundDisabled:
                return "Notification sounds are off. Parking reminders will be silent."
            case .scheduledSummary:
                return "Scheduled Summary may delay parking reminders. Disable it for Aggie ParkPlace or enable Time Sensitive notifications."
            case .timeSensitiveDisabled:
                return "Time Sensitive notifications are off. Parking reminders will use ordinary delivery."
            }
        }
        return assessment
    }

    private func preflightParkingRegionEvent(
        _ kind: ParkingRegionEventKind,
        regionID: String
    ) {
        let observation = notificationObservationGate.begin()
        let observedAt = Date()
        notificationSettingsReader.snapshot { [weak self] snapshot in
            guard let self else { return }
            dispatchPrecondition(condition: .onQueue(.main))
            let assessment = self.publishNotificationDelivery(
                snapshot: snapshot,
                observation: observation,
                observedAt: observedAt
            )

            // A visible ordinary alert is still useful even if it cannot
            // interrupt immediately (for example, Scheduled Summary or an
            // alert-style limitation). Only consume the existing reminder
            // chain when iOS can both accept and visibly present it.
            guard assessment.canSchedule, assessment.canPresentVisibly else {
                OperationalDiagnostics.shared.recordReminderSuppression(
                    .notificationSettings
                )
                return
            }

            switch kind {
            case .entered:
                LegacyGeofenceEventRouter.shared.handleRegionEnter(regionID: regionID)
            case .inside:
                LegacyGeofenceEventRouter.shared.handleRegionInside(regionID: regionID)
            }
            self.syncPaidState()
        }
    }

    // Make the initializer private so only the singleton can be created
    private override init() {
        precondition(Thread.isMainThread, "GeoManager must be initialized on the main thread")
        lm = CLLocationManager()
        super.init()
        lm.delegate = self  // Set early so background launches receive events
        cachedMaxRegionRadius = lm.maximumRegionMonitoringDistance
    }
    
    // Small helper to guarantee main-thread updates for @Published state.
    private func onMain(_ work: @escaping () -> Void) {
        if Thread.isMainThread { work() } else { DispatchQueue.main.async(execute: work) }
    }

    private func dynamicRegionID(_ coordinate: CLLocationCoordinate2D) -> String {
        let latitudeE4 = Int((coordinate.latitude * 10_000).rounded())
        let longitudeE4 = Int((coordinate.longitude * 10_000).rounded())
        return "parking.dynamic.\(latitudeE4).\(longitudeE4)"
    }

    private func regionRadius() -> CLLocationDistance {
        RegionRadiusPolicy.effectiveLotRadius(deviceMaximum: cachedMaxRegionRadius)
    }

    private func makeParkingRegion(
        center: CLLocationCoordinate2D,
        identifier: String? = nil
    ) -> CLCircularRegion {
        let region = CLCircularRegion(
            center: center,
            radius: regionRadius(),
            identifier: identifier ?? dynamicRegionID(center)
        )
        region.notifyOnEntry = true
        region.notifyOnExit = true
        return region
    }

    private func persistentCoveragePlan() -> ParkingCoveragePlan {
        ParkingCoveragePlanner.plan(
            sites: UCDavisParkingCatalog.sites,
            radiusMeters: regionRadius(),
            budget: 16
        )
    }

    private func persistentRegionDescriptors(
        plan: ParkingCoveragePlan? = nil
    ) -> [RegionDescriptor] {
        let plan = plan ?? persistentCoveragePlan()
        return plan.anchors.map { site in
            RegionDescriptor(
                id: site.id,
                center: site.coordinate,
                radius: regionRadius(),
                notifyOnEntry: true,
                notifyOnExit: true,
                role: .persistentLot
            )
        }
    }

    private func sentinelDescriptor() -> RegionDescriptor {
        let sentinel = campusSentinel()
        return RegionDescriptor(
            id: sentinel.identifier,
            center: GeoPoint(
                latitude: sentinel.center.latitude,
                longitude: sentinel.center.longitude
            ),
            radius: sentinel.radius,
            notifyOnEntry: sentinel.notifyOnEntry,
            notifyOnExit: sentinel.notifyOnExit,
            role: .sentinel
        )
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
        preflightParkingRegionEvent(.inside, regionID: region.identifier)
        return true
    }

    private func circularRegion(from descriptor: RegionDescriptor) -> CLCircularRegion {
        let region = CLCircularRegion(
            center: CLLocationCoordinate2D(
                latitude: descriptor.center.latitude,
                longitude: descriptor.center.longitude
            ),
            radius: descriptor.radius,
            identifier: descriptor.id
        )
        region.notifyOnEntry = descriptor.notifyOnEntry
        region.notifyOnExit = descriptor.notifyOnExit
        return region
    }

    private func descriptor(from region: CLCircularRegion) -> RegionDescriptor? {
        guard let role = RegionIdentifierClassifier.role(for: region.identifier) else { return nil }
        return RegionDescriptor(
            id: region.identifier,
            center: GeoPoint(
                latitude: region.center.latitude,
                longitude: region.center.longitude
            ),
            radius: region.radius,
            notifyOnEntry: region.notifyOnEntry,
            notifyOnExit: region.notifyOnExit,
            role: role
        )
    }

    private func diagnosticRegionCounts(
        roles: [RegionRole]
    ) -> DiagnosticRegionCounts {
        DiagnosticRegionCounts(
            sentinel: roles.filter { $0 == .sentinel }.count,
            persistent: roles.filter { $0 == .persistentLot }.count,
            dynamic: roles.filter { $0 == .dynamicLot }.count
        )
    }

    private func publishRegionDiagnostics() {
        dispatchPrecondition(condition: .onQueue(.main))
        let activeRoles = lm.monitoredRegions.compactMap { region -> RegionRole? in
            guard let circular = region as? CLCircularRegion,
                  let descriptor = descriptor(from: circular) else { return nil }
            return descriptor.role
        }
        let obsoleteCount = lm.monitoredRegions.count - activeRoles.count
        OperationalDiagnostics.shared.updateRegionSummary(
            desired: diagnosticRegionCounts(
                roles: desiredRegionDescriptors.map(\.role)
            ),
            active: diagnosticRegionCounts(roles: activeRoles),
            obsoleteCount: obsoleteCount,
            failedCount: regionMonitoringFailureCount,
            uncoveredSiteNames: coverageUncoveredLotNames,
            maximumRegionRadiusMeters: RegionRadiusPolicy.maximumEffectiveRadius(
                deviceMaximum: cachedMaxRegionRadius
            )
        )
    }

    @discardableResult
    private func applyRegionReconciliation(
        desired: [RegionDescriptor],
        requestUnchangedState: Bool
    ) -> Set<String> {
        dispatchPrecondition(condition: .onQueue(.main))

        let monitored = Array(lm.monitoredRegions)
        let existingDescriptors = monitored.compactMap { region -> RegionDescriptor? in
            guard let circular = region as? CLCircularRegion else { return nil }
            return descriptor(from: circular)
        }
        let reconciliation = RegionReconciler.reconcile(
            existing: existingDescriptors,
            desired: desired
        )
        let stopIDs = Set(reconciliation.stops)
        desiredRegionDescriptors = desired

        // Stop first so migration from coordinate IDs and mismatched radii can
        // never transiently exceed Core Location's 20-region quota. Unknown and
        // non-circular regions are obsolete too and still consume that quota.
        for region in monitored {
            let isKnownCircular = (region as? CLCircularRegion).flatMap {
                descriptor(from: $0)
            } != nil
            if !isKnownCircular || stopIDs.contains(region.identifier) {
                lm.stopMonitoring(for: region)
            }
        }

        for descriptor in reconciliation.starts {
            lm.startMonitoring(for: circularRegion(from: descriptor))
        }

        publishRegionDiagnostics()

        let unchangedIDs = RegionStateRequestPolicy.unchangedIDs(
            desired: desired,
            reconciliation: reconciliation,
            includeSentinel: true
        )
        if requestUnchangedState {
            let directRequestIDs = RegionStateRequestPolicy.unchangedIDs(
                desired: desired,
                reconciliation: reconciliation,
                includeSentinel: false
            )
            for region in lm.monitoredRegions where directRequestIDs.contains(region.identifier) {
                lm.requestState(for: region)
            }
        }
        return unchangedIDs
    }

    private func desiredPersistentRegions(
        plan: ParkingCoveragePlan? = nil
    ) -> [RegionDescriptor] {
        DesiredRegionSetBuilder.build(
            sentinel: sentinelDescriptor(),
            persistent: persistentRegionDescriptors(plan: plan),
            dynamic: [],
            limit: 20
        )
    }

    @discardableResult
    private func reconcilePersistentRegions(
        requestUnchangedState: Bool
    ) -> Set<String> {
        dispatchPrecondition(condition: .onQueue(.main))
        let plan = persistentCoveragePlan()
        let unchanged = applyRegionReconciliation(
            desired: desiredPersistentRegions(plan: plan),
            requestUnchangedState: requestUnchangedState
        )
        publishCoverageStatus(plan: plan, completeText: "Monitoring all seeded UC Davis lots")
        return unchanged
    }

    private func publishCoverageStatus(
        plan: ParkingCoveragePlan,
        completeText: String
    ) {
        dispatchPrecondition(condition: .onQueue(.main))
        switch plan.status {
        case .complete:
            coverageUncoveredLotNames = []
            setStatus(completeText)
        case .degraded(let names):
            let boundedNames = CoverageDisclosurePolicy.publishedNames(from: names)
            coverageUncoveredLotNames = boundedNames
            let suffix = boundedNames.isEmpty ? "" : " Uncovered: \(boundedNames.joined(separator: ", "))."
            setStatus("Coverage degraded: \(names.count) seeded lots are outside the current region budget.\(suffix)")
        }
        publishRegionDiagnostics()
    }
    
    // ---- Entry point ----
    func bootstrap() {
        let work = {
            self.lm.pausesLocationUpdatesAutomatically = true
            // A SwiftUI scene can be constructed for a background location
            // launch. Resolve the live application state so that appearance is
            // foreground intent only once the process is no longer background.
            let context = self.lifecycleContext(for: .userInterfaceAppeared)
            self.executeLifecycle(context: context)
            self.checkNotificationAuthorization(context: context)
            self.syncPaidState()
        }
        if Thread.isMainThread { work() } else { DispatchQueue.main.async(execute: work) }
    }

    func handleForegroundRefresh() {
        // willEnterForeground is definitive user-visible intent even before
        // UIApplication reports the final active state.
        executeLifecycle(context: .foreground)
        checkNotificationAuthorization(context: .foreground)
        syncPaidState()
    }

    /// Sync UI flags with the persisted flow stage in GeofenceEventRouter.
    /// Keeps the pay controls available for the entire active chain, including
    /// after the user has driven away from the lot — they may still need to
    /// tap "I paid" once they remember they parked. The chain itself caps the
    /// window (final reminder + grace expires it), and `didExitRegion` no
    /// longer relocks while the chain is active.
    func syncPaidState() {
        let router = LegacyGeofenceEventRouter.shared
        let paid = router.isPaidToday()
        let active = router.isFlowActiveToday()
        OperationalDiagnostics.shared.updateReminderStage(
            router.currentDiagnosticStage()
        )

        onMain {
            self.paidToday = paid
            self.payFlowActive = active && !paid
        }
    }

    private func updatePermissionLabel() {
        OperationalDiagnostics.shared.updateLocationAuthorization(
            diagnosticLocationAuthorization,
            preciseLocationEnabled: diagnosticPreciseLocationEnabled
        )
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
            self.dynamicSearchGate.invalidate()
            self.desiredRegionDescriptors.removeAll { !ids.contains($0.id) }
            let toStop = Array(self.lm.monitoredRegions)
                .filter { !ids.contains($0.identifier) }
            for region in toStop { self.lm.stopMonitoring(for: region) }
            self.publishRegionDiagnostics()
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
            let wasActive = self.precisionModeActive
            self.precisionStopWorkItem?.cancel()
            self.precisionStopWorkItem = nil
            self.foregroundFixBurstWorkItem?.cancel()
            self.foregroundFixBurstWorkItem = nil
            self.lm.stopUpdatingLocation()
            self.lm.allowsBackgroundLocationUpdates = false
            self.lm.pausesLocationUpdatesAutomatically = true
            self.lm.desiredAccuracy = kCLLocationAccuracyHundredMeters
            self.lm.distanceFilter = kCLDistanceFilterNone
            self.precisionModeActive = false

            if wasActive && self.showPrecisionStatusUI {
                self.setStatus("Precision mode ended")
            } else if wasActive {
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
        LegacyGeofenceEventRouter.shared.handleUserMarkedPaid()
        onMain {
            self.payFlowActive = false
            self.paidToday = true
            self.stopPrecisionMode()
        }
    }

    // In-app "Remind me later" (same as tapping banner action at T0)
    func remindLaterFromUI() {
        LegacyGeofenceEventRouter.shared.handleUserSnooze(requestID: nil)
        // Derive from router state — `handleUserSnooze` no-ops in
        // .completed / .reminded / .none, in which case the buttons should
        // stay locked.
        onMain { self.payFlowActive = LegacyGeofenceEventRouter.shared.isFlowActiveToday() }
    }

    
    func checkNotificationAuthorization(context requestedContext: LocationLaunchContext) {
        let observation = notificationObservationGate.begin()
        let observedAt = Date()
        notificationSettingsReader.snapshot { [weak self] snapshot in
            guard let self else { return }
            dispatchPrecondition(condition: .onQueue(.main))
            self.publishNotificationDelivery(
                snapshot: snapshot,
                observation: observation,
                observedAt: observedAt
            )

            // A foreground check can complete after the app moved to the
            // background. Re-evaluate before prompting; an explicit
            // background launch remains background even while inactive.
            let currentContext: LocationLaunchContext
            if requestedContext == .backgroundLocation {
                currentContext = .backgroundLocation
            } else {
                currentContext = self.lifecycleContext(for: .userInterfaceAppeared)
            }

            guard snapshot.authorization == .notDetermined,
                  self.notificationAuthorizationRequestGate.beginIfAllowed(
                    context: currentContext
                  ) else { return }

            UNUserNotificationCenter.current().requestAuthorization(
                options: [.alert, .sound, .badge]
            ) { [weak self] _, error in
                guard let self else { return }
                self.notificationAuthorizationRequestGate.finish()
                #if DEBUG
                if error != nil { print("UN authorization request failed") }
                #endif
                // The Boolean only reports the prompt result. Re-read the
                // complete settings object because alert destinations,
                // Scheduled Summary, sound, and Time Sensitive delivery are
                // independently configurable.
                self.refreshNotificationDeliveryAssessment()
            }
        }
    }

    private func refreshNotificationDeliveryAssessment() {
        let observation = notificationObservationGate.begin()
        let observedAt = Date()
        notificationSettingsReader.snapshot { [weak self] snapshot in
            guard let self else { return }
            dispatchPrecondition(condition: .onQueue(.main))
            self.publishNotificationDelivery(
                snapshot: snapshot,
                observation: observation,
                observedAt: observedAt
            )
        }
    }

    // Centralized permission and lifecycle logic. The entire plan executes on
    // main so stop/start ordering and @Published writes are serialized with
    // Core Location delegate delivery.
    func checkAuthorizationAndProceed() {
        executeLifecycle(context: .foreground)
    }

    func resumeForBackgroundLocationLaunch() {
        executeLifecycle(context: .backgroundLocation)
    }

    private func executeLifecycle(context: LocationLaunchContext) {
        let work = {
            self.backgroundRecoveryOnly = context == .backgroundLocation
            self.updatePermissionLabel()
            let plan = LocationLifecyclePlanner.plan(
                context: context,
                authorization: self.lifecycleAuthorization,
                regionMonitoringAvailable: CLLocationManager.isMonitoringAvailable(
                    for: CLCircularRegion.self
                ),
                significantChangesAvailable: CLLocationManager.significantLocationChangeMonitoringAvailable()
            )
            LocationLifecycleExecutor.execute(plan, using: self)
        }
        if Thread.isMainThread { work() } else { DispatchQueue.main.async(execute: work) }
    }

    private func executeLifecycle(event: LocationLifecycleEvent) {
        let work = {
            let context = self.lifecycleContext(for: event)
            self.executeLifecycle(context: context)
        }
        if Thread.isMainThread { work() } else { DispatchQueue.main.async(execute: work) }
    }

    private func lifecycleContext(for event: LocationLifecycleEvent) -> LocationLaunchContext {
        dispatchPrecondition(condition: .onQueue(.main))
        return LocationLaunchContextResolver.resolve(
            event: event,
            backgroundRecoveryOnly: backgroundRecoveryOnly,
            applicationState: lifecycleApplicationState
        )
    }

    private var lifecycleApplicationState: LocationApplicationState {
        switch UIApplication.shared.applicationState {
        case .active: return .active
        case .inactive: return .inactive
        case .background: return .background
        @unknown default: return .background
        }
    }

    private var lifecycleAuthorization: LocationAuthorization {
        switch lm.authorizationStatus {
        case .notDetermined: return .notDetermined
        case .authorizedWhenInUse: return .whenInUse
        case .authorizedAlways: return .always
        case .denied: return .denied
        case .restricted: return .restricted
        @unknown default: return .restricted
        }
    }

    func apply(_ action: LocationLifecycleAction) {
        dispatchPrecondition(condition: .onQueue(.main))
        switch action {
        case .stopSignificantChanges:
            lm.stopMonitoringSignificantLocationChanges()
        case .stopPrecisionMode:
            stopPrecisionMode()
        case .requestWhenInUse:
            needsSettingsHop = false
            setStatus("Requesting permission…")
            lm.requestWhenInUseAuthorization()
        case .requestAlwaysUpgrade:
            needsSettingsHop = false
            maybeRequestAlwaysUpgrade()
        case .startSignificantChanges:
            needsSettingsHop = false
            lm.activityType = .automotiveNavigation
            lm.desiredAccuracy = kCLLocationAccuracyHundredMeters
            lm.startMonitoringSignificantLocationChanges()
        case .reconcilePersistentRegions:
            pendingLifecycleStateRequestIDs = reconcilePersistentRegions(
                requestUnchangedState: false
            )
        case .requestRegionStates:
            let ids = pendingLifecycleStateRequestIDs
            pendingLifecycleStateRequestIDs = []
            for region in lm.monitoredRegions where ids.contains(region.identifier) {
                lm.requestState(for: region)
            }
        case .startForegroundFixBurst:
            lm.requestLocation()
            startForegroundFixBurst(duration: 30)
        case .refreshRegions:
            setStatus("Location ready. Refreshing UC Davis lots…")
            refreshLotsAndRegions(context: .foreground)
        case .reportRegionMonitoringUnavailable:
            regionMonitoringFailureCount = min(20, regionMonitoringFailureCount + 1)
            OperationalDiagnostics.shared.recordRegionFailure(
                role: nil,
                reason: .monitoringUnavailable
            )
            publishRegionDiagnostics()
            setStatus("Region monitoring unavailable on this device.")
        case .stopAllServices:
            dynamicSearchGate.invalidate()
            isSearching = false
            stopPrecisionMode()
            lm.stopMonitoringSignificantLocationChanges()
            stopAllRegions()
            clearData()
            needsSettingsHop = false
            if lifecycleAuthorization == .restricted {
                setStatus("Location access is restricted by device policy.")
            }
        case .offerSettingsRepair:
            needsSettingsHop = true
            setStatus("Location denied. Open Settings to enable Ask Next Time, While Using, or Always.")
        }
    }

    func locationManager(_ manager: CLLocationManager, monitoringDidFailFor region: CLRegion?, withError error: Error) {
        onMain {
            self.regionMonitoringFailureCount = min(
                20,
                self.regionMonitoringFailureCount + 1
            )
            OperationalDiagnostics.shared.recordRegionFailure(
                role: (region as? CLCircularRegion).flatMap {
                    self.descriptor(from: $0)?.role
                },
                reason: self.diagnosticRegionFailureReason(error)
            )
            self.publishRegionDiagnostics()
            self.statusText = "Monitoring failed: \(error.localizedDescription)"
        }
    }

    private func clearData() {
        onMain { self.lots = [] }
    }


    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        executeLifecycle(event: .authorizationChanged)
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let newest = locations.last else { return }

        let now = Date()
        let sample = LocationSample(
            coordinate: GeoPoint(
                latitude: newest.coordinate.latitude,
                longitude: newest.coordinate.longitude
            ),
            timestamp: newest.timestamp,
            horizontalAccuracy: newest.horizontalAccuracy
        )
        let acceptance = acceptLocationSample(sample, now: now)
        if let rejection = acceptance.rejection {
            recordRejectedLocationForDebug(rejection)
            OperationalDiagnostics.shared.recordLocationRejected(
                reason: diagnosticRejectionReason(rejection)
            )
            return
        }

        OperationalDiagnostics.shared.recordLocationAccepted(
            ageSeconds: now.timeIntervalSince(sample.timestamp),
            accuracyMeters: sample.horizontalAccuracy
        )

        guard let currentCoordinate = freshCoordinate(at: now) else { return }
        let currentLocation = location(from: currentCoordinate)
        let isFirstFix = (acceptance.previousFreshCoordinate == nil)
        let movedFar = acceptance.previousFreshCoordinate.map {
            currentLocation.distance(from: location(from: $0)) >= reshuffleThresholdMeters
        } ?? false

        // DynamicSearchGate serializes this read with every completion and
        // far-away invalidation, even if Core Location calls back off-main.
        let currentlySearching = dynamicSearchGate.isSearching
        if !currentlySearching && (isFirstFix || movedFar) {
            let context = LocationLaunchContextResolver.resolve(
                event: .regionCallback,
                backgroundRecoveryOnly: backgroundRecoveryOnly,
                applicationState: lifecycleApplicationState
            )
            refreshLotsAndRegions(context: context)
        }
        let nowInside = freshCoordinate(at: Date()).map {
            activatePayFlowIfAlreadyInsideLot(at: location(from: $0))
        } ?? false
        // If we are near campus and have monitored regions, ramp up temporarily.
        if nearCampus(currentLocation),
           !precisionModeActive,
           nearestRegionDistance(to: currentLocation) < 1000 {          // 1 km is a good threshold
            startPrecisionMode(duration: 90, reason: "near lot")
        }
        // If we already turned precision mode on and this fix is confident
        // enough to confirm we're inside a lot, end precision mode early.
        if precisionModeActive,
           sample.horizontalAccuracy < 25,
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
            OperationalDiagnostics.shared.recordRegionFailure(
                role: nil,
                reason: .locationServicesFailure
            )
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

    func locationManager(
        _ manager: CLLocationManager,
        didStartMonitoringFor region: CLRegion
    ) {
        // New regions are not part of the recovery action's unchanged set.
        // Request their state only after Core Location confirms registration.
        onMain {
            guard let circular = region as? CLCircularRegion,
                  let started = self.descriptor(from: circular) else { return }
            OperationalDiagnostics.shared.recordRegionStart(role: started.role)
            self.publishRegionDiagnostics()
            let active = manager.monitoredRegions.compactMap { activeRegion -> RegionDescriptor? in
                guard let activeCircular = activeRegion as? CLCircularRegion else { return nil }
                return self.descriptor(from: activeCircular)
            }
            guard RegionStateRequestPolicy.shouldRequestStartedRegion(
                started,
                desired: self.desiredRegionDescriptors,
                active: active
            ) else { return }
            manager.requestState(for: region)
        }
    }

    private func handleSentinelPresence(reason: String) {
        onMain {
            let context = LocationLaunchContextResolver.resolve(
                event: .regionCallback,
                backgroundRecoveryOnly: self.backgroundRecoveryOnly,
                applicationState: self.lifecycleApplicationState
            )
            if context == .backgroundLocation {
                self.dynamicSearchGate.invalidate()
                self.isSearching = false
                // Persistent regions were already reconciled before the
                // recovery probe. Reconcile defensively without probing the
                // sentinel again, so its state callback is strictly one-shot.
                self.reconcilePersistentRegions(requestUnchangedState: true)
            } else {
                self.backgroundRecoveryOnly = false
                self.refreshLotsAndRegions(context: .foreground)
                self.startPrecisionMode(duration: 90, reason: reason)
            }
        }
    }

    func locationManager(_ manager: CLLocationManager,
                         didDetermineState state: CLRegionState,
                         for region: CLRegion) {
        guard let c = region as? CLCircularRegion else { return }

        if state == .inside,
           let role = RegionIdentifierClassifier.role(for: c.identifier) {
            OperationalDiagnostics.shared.recordRegionInside(role: role)
        }

        if c.identifier == Self.campusSentinelID, state == .inside {
            handleSentinelPresence(reason: "inside campus sentinel")
            return
        }

        if state == .inside {
            preflightParkingRegionEvent(.inside, regionID: c.identifier)
        }
    }

    func locationManager(_ manager: CLLocationManager, didEnterRegion region: CLRegion) {
        guard let c = region as? CLCircularRegion else { return }
        if let role = RegionIdentifierClassifier.role(for: c.identifier) {
            OperationalDiagnostics.shared.recordRegionEnter(role: role)
        }
        if c.identifier == Self.campusSentinelID {
            handleSentinelPresence(reason: "entered campus sentinel")
            return
        }
        preflightParkingRegionEvent(.entered, regionID: c.identifier)
    }

    // Detect when the user leaves a parking lot
    func locationManager(_ manager: CLLocationManager, didExitRegion region: CLRegion) {
        guard let c = region as? CLCircularRegion else { return }
        if let role = RegionIdentifierClassifier.role(for: c.identifier) {
            OperationalDiagnostics.shared.recordRegionExit(role: role)
        }
        if c.identifier == Self.campusSentinelID { return }
        // Only re-lock if the user hasn't paid AND no follow-up reminders are pending.
        DispatchQueue.main.async {
            if !self.paidToday && !LegacyGeofenceEventRouter.shared.isFlowActiveToday() {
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
            return ParkingCandidate(region: self.makeParkingRegion(center: coord), name: name)
        }
        return candidates.isEmpty ? nil : candidates
    }

    // ---- Existing search API ----
    private func refreshLotsAndRegions(context: LocationLaunchContext) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { self.refreshLotsAndRegions(context: context) }
            return
        }

        guard CLLocationManager.isMonitoringAvailable(for: CLCircularRegion.self) else {
            dynamicSearchGate.invalidate()
            isSearching = false
            setStatus("Region monitoring unavailable on this device.")
            return
        }

        // Defensive: do nothing if not authorized
        let status = lm.authorizationStatus
        guard status == .authorizedWhenInUse || status == .authorizedAlways else {
            needsSettingsHop = status == .denied
            setStatus(needsSettingsHop
                ? "Location denied. Open Settings to enable Ask Next Time, While Using, or Always."
                : "Location permission not granted.")
            lots = []
            return
        }

        if context == .backgroundLocation {
            dynamicSearchGate.invalidate()
            isSearching = false
            reconcilePersistentRegions(requestUnchangedState: true)
            return
        }

        // A far-campus pause is valid only while its supporting fix is fresh.
        if let currentCoordinate = freshCoordinate(at: Date()),
           !nearCampus(location(from: currentCoordinate)) {
            // Invalidate before reconciliation so an outstanding completion
            // cannot re-arm dynamic regions between the check and main apply.
            dynamicSearchGate.invalidate()
            isSearching = false
            lots = []
            let plan = persistentCoveragePlan()
            applyRegionReconciliation(
                desired: desiredPersistentRegions(plan: plan),
                requestUnchangedState: true
            )
            publishCoverageStatus(
                plan: plan,
                completeText: "Paused (too far from campus) — sentinel and persistent lots armed"
            )
            return
        }

        // A manual refresh supersedes an older one; the older generation can no
        // longer mutate status, cache, regions, or the searching flag.
        let generation = dynamicSearchGate.beginSearch()
        guard dynamicSearchGate.accepts(generation) else { return }
        isSearching = true

        let req = MKLocalSearch.Request()
        req.naturalLanguageQuery = "parking"
        req.region = MKCoordinateRegion(center: campusCenter, span: campusSearchSpan)

        MKLocalSearch(request: req).start { [weak self] result, error in
            guard let self = self else { return }
            guard self.dynamicSearchGate.accepts(generation) else { return }

            if let error = error {
                if let cached = self.loadCachedCandidates() {
                    self.finishDynamicSearch(
                        generation: generation,
                        candidates: cached,
                        cacheFreshResults: false,
                        completeText: "Monitoring all lots using cached search results"
                    )
                } else {
                    self.finishDynamicSearch(
                        generation: generation,
                        candidates: [],
                        cacheFreshResults: false,
                        completeText: "Monitoring all seeded lots; search unavailable: \(error.localizedDescription)"
                    )
                }
                return
            }
            guard let items = result?.mapItems, !items.isEmpty else {
                self.finishDynamicSearch(
                    generation: generation,
                    candidates: [],
                    cacheFreshResults: false,
                    completeText: "Monitoring all seeded UC Davis lots"
                )
                return
            }

            // Build candidate regions within campus bounds
            let candidates: [ParkingCandidate] = items.compactMap { item in
                let c = item.placemark.coordinate
                guard campusLatRange.contains(c.latitude),
                      campusLonRange.contains(c.longitude),
                      !self.isExcluded(c) else { return nil }

                let name = item.name ?? "Parking"
                return ParkingCandidate(
                    region: self.makeParkingRegion(center: c),
                    name: name
                )
            }

            self.finishDynamicSearch(
                generation: generation,
                candidates: candidates,
                cacheFreshResults: true,
                completeText: "Monitoring all lots"
            )
        }
    }

    private func finishDynamicSearch(
        generation: Int,
        candidates: [ParkingCandidate],
        cacheFreshResults: Bool,
        completeText: String
    ) {
        onMain {
            guard self.dynamicSearchGate.accepts(generation) else { return }
            let selected = self.selectedDynamicCandidates(candidates)
            if cacheFreshResults {
                guard self.dynamicSearchGate.accepts(generation) else { return }
                self.cacheCandidates(selected)
            }
            guard self.dynamicSearchGate.accepts(generation) else { return }
            self.applyMonitoredRegions(
                selected,
                generation: generation,
                completeText: completeText
            )
            guard self.dynamicSearchGate.completeIfCurrent(generation) else { return }
            self.isSearching = false
        }
    }

    private func selectedDynamicCandidates(
        _ candidates: [ParkingCandidate]
    ) -> [ParkingCandidate] {
        let origin = freshCoordinate(at: Date()) ?? GeoPoint(
            latitude: campusCenter.latitude,
            longitude: campusCenter.longitude
        )
        let persistent = persistentRegionDescriptors()
        return DynamicRegionCandidateSelector.select(
            candidates: candidates.map(\.site),
            origin: origin,
            persistent: persistent,
            limit: 3
        ).map { site in
            let coordinate = CLLocationCoordinate2D(
                latitude: site.coordinate.latitude,
                longitude: site.coordinate.longitude
            )
            return ParkingCandidate(
                region: makeParkingRegion(center: coordinate, identifier: site.id),
                name: site.name
            )
        }
    }

    private func applyMonitoredRegions(
        _ dynamicCandidates: [ParkingCandidate],
        generation: Int,
        completeText: String
    ) {
        dispatchPrecondition(condition: .onQueue(.main))
        guard dynamicSearchGate.accepts(generation) else { return }

        let plan = persistentCoveragePlan()
        let persistent = persistentRegionDescriptors(plan: plan)
        let dynamic = selectedDynamicCandidates(dynamicCandidates).map { candidate in
            RegionDescriptor(
                id: candidate.region.identifier,
                center: candidate.site.coordinate,
                radius: regionRadius(),
                notifyOnEntry: true,
                notifyOnExit: true,
                role: .dynamicLot
            )
        }
        let desired = DesiredRegionSetBuilder.build(
            sentinel: sentinelDescriptor(),
            persistent: persistent,
            dynamic: dynamic,
            limit: 20
        )

        // Generation validation immediately before the main stop/start apply is
        // the last stale-completion barrier.
        guard dynamicSearchGate.accepts(generation) else { return }
        applyRegionReconciliation(desired: desired, requestUnchangedState: true)

        var namesByID: [String: String] = [:]
        for site in UCDavisParkingCatalog.sites { namesByID[site.id] = site.name }
        for candidate in dynamicCandidates { namesByID[candidate.region.identifier] = candidate.name }
        let anchor = freshCoordinate(at: Date()) ?? GeoPoint(
            latitude: campusCenter.latitude,
            longitude: campusCenter.longitude
        )
        lots = desired.filter { $0.role != .sentinel }.map { descriptor in
            Lot(
                id: descriptor.id,
                name: namesByID[descriptor.id] ?? "Parking",
                coordinate: CLLocationCoordinate2D(
                    latitude: descriptor.center.latitude,
                    longitude: descriptor.center.longitude
                ),
                distance: ParkingCoveragePlanner.distanceMeters(
                    from: anchor,
                    to: descriptor.center
                )
            )
        }.sorted {
            if $0.distance != $1.distance { return $0.distance < $1.distance }
            return $0.id < $1.id
        }
        publishCoverageStatus(plan: plan, completeText: completeText)

        // Preserve Task 3 freshness: direct region callbacks remain
        // authoritative, and this manual containment probe uses a fresh fix.
        if let containmentCoordinate = freshCoordinate(at: Date()) {
            let lotRegions = desired.filter { $0.role != .sentinel }.map(circularRegion(from:))
            activatePayFlowIfAlreadyInsideLot(
                at: location(from: containmentCoordinate),
                regions: lotRegions
            )
        }
    }
} // ← close GeoManager

// MARK: - Notifications
final class NotificationHandler: NSObject, UNUserNotificationCenterDelegate {
    private static let notificationCenter = UNUserNotificationCenter.current()
    private static let settingsReader: NotificationSettingsReading = NotificationDeliveryAdapter(
        center: notificationCenter
    )
    private static let submissionCoordinator = NotificationSubmissionCoordinator()

    private enum SchedulingError: LocalizedError {
        case notVisiblyDeliverable

        var errorDescription: String? {
            "Current notification settings cannot accept a visible alert."
        }
    }

    private static func canSubmitVisibleNotification(
        with settings: NotificationSettingsSnapshot
    ) -> Bool {
        let assessment = NotificationDeliveryPolicy.assess(settings)
        return assessment.canSchedule && assessment.canPresentVisibly
    }

    private static func recordScheduleResult(
        context: DiagnosticNotificationContext,
        settings: NotificationSettingsSnapshot,
        addErrorOccurred: Bool,
        attemptedAt: Date
    ) {
        OperationalDiagnostics.shared.recordNotificationSchedule(
            context: context,
            result: DiagnosticScheduleOutcomePolicy.classify(
                settings: settings,
                addErrorOccurred: addErrorOccurred
            ),
            attemptedAt: attemptedAt
        )
    }

    static func configureDelivery(
        for content: UNMutableNotificationContent,
        settings: NotificationSettingsSnapshot,
        preferredSound: UNNotificationSound?
    ) {
        content.sound = settings.sound == .enabled ? preferredSound : nil
        if #available(iOS 15.0, *) {
            content.interruptionLevel = settings.timeSensitive == .enabled
                ? .timeSensitive
                : .active
        }
    }
    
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
    
    static func preparePendingSubmission(_ id: String) {
        submissionCoordinator.register(id)
    }

    static func discardPendingSubmission(_ id: String) {
        submissionCoordinator.discard(id)
    }

    @discardableResult
    static func submitPreparedPayNow(id: String,
                                     title: String,
                                     body: String) -> String {
        let diagnosticAttemptedAt = Date()
        settingsReader.snapshot { settings in
            OperationalDiagnostics.shared.recordNotificationAssessment(
                settings,
                observedAt: diagnosticAttemptedAt
            )
            guard canSubmitVisibleNotification(with: settings) else {
                submissionCoordinator.discard(id)
                recordScheduleResult(
                    context: .arrival,
                    settings: settings,
                    addErrorOccurred: false,
                    attemptedAt: diagnosticAttemptedAt
                )
                OperationalDiagnostics.shared.recordReminderSuppression(
                    .notificationSettings
                )
                #if DEBUG
                print("notifyPayNow skipped: current settings cannot present visibly")
                #endif
                // Durable transaction rollback belongs to the reminder
                // engine; this adapter adds no suppression or alternate
                // persisted chain state here.
                return
            }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.categoryIdentifier = "PAY_DECIDE"
            configureDelivery(for: content, settings: settings, preferredSound: .default)

            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 1, repeats: false)
            let request = UNNotificationRequest(identifier: id, content: content, trigger: trigger)
            submissionCoordinator.submitIfRegistered(id) {
                notificationCenter.add(request) { error in
                    recordScheduleResult(
                        context: .arrival,
                        settings: settings,
                        addErrorOccurred: error != nil,
                        attemptedAt: diagnosticAttemptedAt
                    )
                    if error != nil {
                        OperationalDiagnostics.shared.recordReminderSuppression(
                            .schedulingFailed
                        )
                    }
                    // iOS only returns an error here for malformed requests; a
                    // denied user sees no banner. Region preflight handles an
                    // already-denied state; this second snapshot handles a
                    // settings change while the request is being prepared.
                    #if DEBUG
                    if error != nil {
                        print("notifyPayNow add failed")
                    }
                    #endif
                }
            }
        }
        return id
    }

    static func notifyEnforcementReport(count: Int) {
        guard count > 0 else { return }
        let id = "report.\(UUID().uuidString)"
        let diagnosticAttemptedAt = Date()
        submissionCoordinator.register(id)
        settingsReader.snapshot { settings in
            OperationalDiagnostics.shared.recordNotificationAssessment(
                settings,
                observedAt: diagnosticAttemptedAt
            )
            guard canSubmitVisibleNotification(with: settings) else {
                submissionCoordinator.discard(id)
                recordScheduleResult(
                    context: .enforcement,
                    settings: settings,
                    addErrorOccurred: false,
                    attemptedAt: diagnosticAttemptedAt
                )
                return
            }
            let content = UNMutableNotificationContent()
            content.title = "Enforcement reported nearby"
            content.body = (count == 1)
                ? "A driver reported parking enforcement near campus."
                : "\(count) drivers reported parking enforcement near campus."
            content.categoryIdentifier = "REPORT_ALERT"
            content.threadIdentifier = "enforcement-reports"
            configureDelivery(for: content, settings: settings, preferredSound: .default)

            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 1, repeats: false)
            let request = UNNotificationRequest(
                identifier: id,
                content: content,
                trigger: trigger
            )
            submissionCoordinator.submitIfRegistered(id) {
                notificationCenter.add(request) { error in
                    recordScheduleResult(
                        context: .enforcement,
                        settings: settings,
                        addErrorOccurred: error != nil,
                        attemptedAt: diagnosticAttemptedAt
                    )
                    #if DEBUG
                    if error != nil {
                        print("notifyEnforcementReport add failed")
                    }
                    #endif
                }
            }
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
        let diagnosticAttemptedAt = Date()
        submissionCoordinator.register(id)
        settingsReader.snapshot { settings in
            OperationalDiagnostics.shared.recordNotificationAssessment(
                settings,
                observedAt: diagnosticAttemptedAt
            )
            guard canSubmitVisibleNotification(with: settings) else {
                submissionCoordinator.discard(id)
                recordScheduleResult(
                    context: .reminder,
                    settings: settings,
                    addErrorOccurred: false,
                    attemptedAt: diagnosticAttemptedAt
                )
                OperationalDiagnostics.shared.recordReminderSuppression(
                    .notificationSettings
                )
                completion?(SchedulingError.notVisiblyDeliverable)
                return
            }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.categoryIdentifier = category
            configureDelivery(for: content, settings: settings, preferredSound: sound)

            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: seconds, repeats: false)
            let request = UNNotificationRequest(identifier: id, content: content, trigger: trigger)
            submissionCoordinator.submitIfRegistered(id) {
                notificationCenter.add(request) { error in
                    recordScheduleResult(
                        context: .reminder,
                        settings: settings,
                        addErrorOccurred: error != nil,
                        attemptedAt: diagnosticAttemptedAt
                    )
                    if error != nil {
                        OperationalDiagnostics.shared.recordReminderSuppression(
                            .schedulingFailed
                        )
                    }
                    completion?(error)
                }
            }
        }
        return id
    }
    
    static func cancelPending(_ ids: [String]) {
        submissionCoordinator.cancel(ids) {
            notificationCenter.removePendingNotificationRequests(withIdentifiers: ids)
        }
    }
    
    static func removeDelivered(_ ids: [String]) {
        notificationCenter.removeDeliveredNotifications(withIdentifiers: ids)
    }
    
    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        
        let reqID = response.notification.request.identifier
        if DiagnosticNotificationResponsePolicy.isStateNeutral(identifier: reqID) {
            completionHandler()
            return
        }
        let category = response.notification.request.content.categoryIdentifier
        NotificationHandler.removeDelivered([reqID])
        
        switch response.actionIdentifier {
            
        case "PAY_MARK_PAID":
            LegacyGeofenceEventRouter.shared.handleUserMarkedPaid()
            DispatchQueue.main.async {
                GeoManager.shared.payFlowActive = false
                GeoManager.shared.paidToday = true
            }

        case "PAY_REMIND_LATER":
            // The router compares this ID with the stored 30-minute request ID
            // to distinguish T0 from the second reminder.
            let idToPass = (response.notification.request.content.categoryIdentifier == "PAY_DECIDE") ? reqID : nil
            LegacyGeofenceEventRouter.shared.handleUserSnooze(requestID: idToPass)
            DispatchQueue.main.async {
                GeoManager.shared.payFlowActive = LegacyGeofenceEventRouter.shared.isFlowActiveToday()
            }

        case UNNotificationDefaultActionIdentifier:
            // User tapped the banner → record engagement but keep follow-up
            // reminders scheduled (user may not have paid yet).
            guard category == "PAY_OPEN" || category == "PAY_DECIDE" else { break }
            LegacyGeofenceEventRouter.shared.handleUserOpenedNotification()
            DispatchQueue.main.async {
                GeoManager.shared.payFlowActive = LegacyGeofenceEventRouter.shared.isFlowActiveToday()
                GeoManager.shared.openAmp()
            }
            
        default:
            break
        }
        completionHandler()
    }
}

import Contacts
import CoreLocation
import EventKit
import Photos
import SwiftUI
import UIKit

/// What Phone Access covers.
enum PhoneAccessKind: String, CaseIterable, Identifiable {
    case calendar, reminders, contacts, photos, location
    var id: String { rawValue }
    var title: String {
        switch self {
        case .calendar: AppLocalization.text("Calendar")
        case .reminders: AppLocalization.text("Reminders")
        case .contacts: AppLocalization.text("Contacts")
        case .photos: AppLocalization.text("Photos")
        case .location: AppLocalization.text("Location")
        }
    }
    var symbol: String {
        switch self {
        case .calendar: "calendar"
        case .reminders: "checklist"
        case .contacts: "person.crop.circle"
        case .photos: "photo.on.rectangle"
        case .location: "location"
        }
    }
}

enum PhoneAccessState { case allowed, notAsked, denied }

/// The iPhone's own data Ishoki may use without its screen (PhoneTools): Calendar, Reminders, Contacts,
/// Photos and the location. iOS asks the owner once for each; Settings › Phone Access shows where each
/// stands and asks, or opens iOS Settings for one turned off there.
@MainActor
enum PhoneAccess {
    typealias Kind = PhoneAccessKind
    typealias State = PhoneAccessState

    /// One store per use: a store made before access was given in iOS Settings may not see the data.
    static func eventStore() -> EKEventStore { EKEventStore() }

    /// Kept so iOS's location question stays up until it is answered.
    private static let locationManager = CLLocationManager()

    static func state(_ kind: Kind) -> State {
        switch kind {
        case .calendar: return eventState(EKEventStore.authorizationStatus(for: .event))
        case .reminders: return eventState(EKEventStore.authorizationStatus(for: .reminder))
        case .contacts:
            let status = CNContactStore.authorizationStatus(for: .contacts)
            if status == .authorized || status == .limited { return .allowed }
            return status == .notDetermined ? .notAsked : .denied
        case .photos:
            let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
            if status == .authorized || status == .limited { return .allowed }
            return status == .notDetermined ? .notAsked : .denied
        case .location:
            let status = locationManager.authorizationStatus
            if status == .authorizedAlways || status == .authorizedWhenInUse { return .allowed }
            return status == .notDetermined ? .notAsked : .denied
        }
    }

    /// Full access only: write-only access cannot read what is there.
    private static func eventState(_ status: EKAuthorizationStatus) -> State {
        if status == .fullAccess { return .allowed }
        return status == .notDetermined ? .notAsked : .denied
    }

    /// Asks iOS's question for `kind` (iOS shows it only while Ishoki is on screen).
    static func ask(_ kind: Kind) async {
        switch kind {
        case .calendar: _ = try? await eventStore().requestFullAccessToEvents()
        case .reminders: _ = try? await eventStore().requestFullAccessToReminders()
        case .contacts: _ = try? await CNContactStore().requestAccess(for: .contacts)
        case .photos: _ = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        case .location: locationManager.requestWhenInUseAuthorization()
        }
    }

    /// nil when Ishoki may use `kind`; else what the model tells the owner. Never asked yet and Ishoki
    /// on screen: iOS's question comes up first.
    static func ensure(_ kind: Kind) async -> String? {
        if state(kind) == .notAsked, UIApplication.shared.applicationState == .active {
            await ask(kind)
            // Location's question gives no answer back: wait for the owner to answer it.
            if kind == .location {
                for _ in 0..<60 where state(.location) == .notAsked {
                    try? await Task.sleep(for: .milliseconds(500))
                }
            }
        }
        if state(kind) == .allowed { return nil }
        return notAllowed(kind)
    }

    nonisolated static func notAllowed(_ kind: PhoneAccessKind) -> String {
        let name: String = switch kind {
        case .calendar: "Calendar"
        case .reminders: "Reminders"
        case .contacts: "Contacts"
        case .photos: "Photos"
        case .location: "Location"
        }
        return "Ishoki is not allowed to use \(name) on this iPhone yet. Nothing was read or changed. Ask the owner to allow it in Ishoki › Settings › Phone Access (one tap)."
    }

    /// "3 of 5": how many Ishoki may use.
    static var summary: String {
        let allowed = Kind.allCases.filter { state($0) == .allowed }.count
        return AppLocalization.text(LocalizedStringResource("\(allowed) of \(Kind.allCases.count)"))
    }
}

/// Settings › Phone Access.
struct PhoneAccessView: View {
    @Environment(\.scenePhase) private var phase
    /// Bumped to redraw after an answer or a return from iOS Settings.
    @State private var version = 0

    var body: some View {
        List {
            Section {
                ForEach(PhoneAccess.Kind.allCases) { kind in
                    row(kind)
                }
            } footer: {
                Text("Ishoki uses these itself, through Apple's own access: nothing opens on the screen and nothing is tapped, also in the background and with the iPhone locked. Adding or changing something goes through Approvals.")
            }
            .id(version)
        }
        .navigationTitle(AppLocalization.text("Phone Access"))
        .onChange(of: phase) { _, now in
            if now == .active { version += 1 }
        }
    }

    @ViewBuilder
    private func row(_ kind: PhoneAccess.Kind) -> some View {
        HStack {
            Label(kind.title, systemImage: kind.symbol)
            Spacer()
            switch PhoneAccess.state(kind) {
            case .allowed:
                Text("Allowed").foregroundStyle(.secondary)
            case .notAsked:
                Button("Allow") {
                    Task {
                        await PhoneAccess.ask(kind)
                        version += 1
                    }
                }
            case .denied:
                Button("Open Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                }
            }
        }
        .accessibilityIdentifier("phoneAccess.\(kind.rawValue)")
    }
}

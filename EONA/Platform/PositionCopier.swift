import CoreLocation
import MapKit
import Observation
import UIKit
import EonaCore
import EonaData

/// « Copier ma position » : l'adresse si le point est précis et une rue tout près, sinon les
/// coordonnées. Le point est lu une fois, au tap ; rien n'est écrit après annulation.
@MainActor
@Observable
final class PositionCopier {
    enum Status: Equatable {
        case idle
        case searching
        case copiedAddress
        case copiedCoordinates
        case unavailable
    }

    private(set) var status: Status = .idle
    /// Une hausse par vraie copie : déclenche le retour haptique.
    private(set) var copies = 0

    @ObservationIgnored private var request: MKReverseGeocodingRequest?
    /// Recherche en cours ; un retour ou un délai d'une autre recherche est ignoré.
    @ObservationIgnored private var token: UUID?
    @ObservationIgnored private var timer: Task<Void, Never>?

    private static let maxAgeMs = 15_000
    private static let lookupLimit: Duration = .seconds(5)
    private static let shown: Duration = .seconds(2)

    func copy(from location: LocationState) {
        guard status != .searching else { return }
        timer?.cancel()
        guard let point = Self.freshPoint(location) else {
            show(.unavailable)
            return
        }
        let coordinates = Self.coordinates(point)
        let here = CLLocation(latitude: point.latitude, longitude: point.longitude)
        // Préférence nil : MapKit suit la langue du téléphone.
        guard Self.isPrecise(point), let request = MKReverseGeocodingRequest(location: here) else {
            write(coordinates, as: .copiedCoordinates)
            return
        }
        let token = UUID()
        self.token = token
        self.request = request
        status = .searching
        // Délai posé avant le lancement : un retour immédiat ne l'écrase pas.
        timer = Task { [weak self] in
            try? await Task.sleep(for: Self.lookupLimit)
            guard let self, !Task.isCancelled, self.token == token else { return }
            stopLookup()
            write(coordinates, as: .copiedCoordinates)
        }
        request.getMapItems { [weak self] items, error in
            guard let self, self.token == token else { return }
            stopLookup()
            if error == nil, let address = Self.address(in: items ?? [], near: here) {
                write(address, as: .copiedAddress)
            } else {
                write(coordinates, as: .copiedCoordinates)
            }
        }
    }

    /// Sortie d'écran ou arrière-plan : requête arrêtée, aucune copie différée.
    func cancel() {
        stopLookup()
        timer = nil
        status = .idle
    }

    /// Jeton retiré avant cancel : un retour synchrone ou tardif ne copie plus rien.
    private func stopLookup() {
        token = nil
        request?.cancel()
        request = nil
        timer?.cancel()
    }

    private func write(_ text: String, as result: Status) {
        UIPasteboard.general.string = text
        copies += 1
        show(result)
    }

    private func show(_ result: Status) {
        status = result
        timer?.cancel()
        timer = Task { [weak self] in
            try? await Task.sleep(for: Self.shown)
            guard let self, !Task.isCancelled else { return }
            status = .idle
        }
    }

    /// Autorisé, signal présent, coordonnées valides, daté de 15 s au plus et pas du futur.
    private static func freshPoint(_ location: LocationState) -> LocationSample? {
        guard location.authorization == .granted,
              location.signal != .lost, location.signal != .searching,
              let point = location.location,
              point.latitude.isFinite, point.longitude.isFinite,
              (-90...90).contains(point.latitude), (-180...180).contains(point.longitude)
        else { return nil }
        let age = Int(Date.now.timeIntervalSince1970 * 1000) - point.timeMs
        return (0...maxAgeMs).contains(age) ? point : nil
    }

    private static func isPrecise(_ point: LocationSample) -> Bool {
        guard let accuracy = point.accuracyM else { return false }
        return accuracy > 0 && accuracy <= LocationState.goodAccuracyMeters
    }

    private static func coordinates(_ point: LocationSample) -> String {
        String(format: "%.6f, %.6f", locale: Locale(identifier: "en_US_POSIX"), point.latitude, point.longitude)
    }

    /// Première adresse avec une rue, à 30 m au plus du point ; jamais un simple lieu.
    private static func address(in items: [MKMapItem], near here: CLLocation) -> String? {
        for item in items where item.location.distance(from: here) <= LocationState.goodAccuracyMeters && hasStreet(item) {
            let full = item.addressRepresentations?.fullAddress(includingRegion: true, singleLine: true) ?? item.address?.fullAddress
            if let text = full?.split(whereSeparator: \.isWhitespace).joined(separator: " "), !text.isEmpty {
                return text
            }
        }
        return nil
    }

    /// placemark est déprécié en iOS 26 ; gardé ici pour lire la rue sous forme structurée.
    private static func hasStreet(_ item: MKMapItem) -> Bool {
        item.placemark.thoroughfare?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
    }
}

import SwiftUI
import EonaCore
import EonaData

/// Search, full screen over the HUD in Liquid Glass (the map and the HUD show through, light or
/// dark with the app's theme), like the Android search route: an address (Base Adresse
/// Nationale, as the driver types), a category of services around, home, work, favourite trips
/// and recents. A pick sets the trip's destination (and closes), its simulated start, or a saved
/// address. Ouverte pour une étape : le choix devient une étape du trajet.
struct SearchScreen: View {
    let services: AppServices
    /// Ouverte depuis « Ajouter une étape ».
    let addingStop: Bool
    let onClose: () -> Void

    @State private var query = ""
    @State private var results: [Place] = []
    @State private var loading = false
    @State private var searchFailure: SearchAPI.Failure?
    @State private var searchAttempt = 0
    @State private var target: PickTarget
    @State private var category: PlaceCategory?
    @State private var categoryPlaces: [Place] = []
    @State private var categoryLoading = false
    @State private var categoryFailed = false
    @State private var categoryAttempt = 0

    private static let minQuery = 3
    /// How far the glass reaches past each edge of the screen.
    private static let glassBleed: CGFloat = 40

    init(services: AppServices, addingStop: Bool = false, onClose: @escaping () -> Void) {
        self.services = services
        self.addingStop = addingStop
        self.onClose = onClose
        _target = State(initialValue: addingStop ? .stop : .destination)
    }

    /// Ce que vise la recherche hors départ et adresses enregistrées.
    private var baseTarget: PickTarget {
        addingStop ? .stop : .destination
    }

    /// Destination en cours ou proposée : un résultat peut aussi devenir une étape (« + »).
    private var quickStop: ((Place) -> Void)? {
        let trip = services.activeTrip
        guard target == .destination, trip.destination != nil || trip.proposal != nil, trip.stops.count < ActiveTripStore.maxStops else {
            return nil
        }
        return { place in
            trip.addStop(place)
            onClose()
        }
    }

    var body: some View {
        let start = services.activeTrip.start
        let hasFix = services.location.location != nil
        let fuel = services.preferences.settings.preferredFuel
        // Sans carburant, pas de prix : Plus proche effectif, tri enregistré gardé.
        let nearestOnly = fuel == nil || services.preferences.settings.fuelNearestOnly
        let cashOnly = services.preferences.settings.fuelCashOnly

        VStack(spacing: 0) {
            // Departure and arrival, one above the other: the departure is always in sight,
            // and a tap on it is all it takes to change it.
            HStack(alignment: .top, spacing: EonaSpacing.sm) {
                RouteStopsCard(
                    start: start,
                    query: $query,
                    editingStart: target == .start,
                    arrivalPrompt: target == .start ? baseTarget.prompt : target.prompt,
                    onEditStart: {
                        target = .start
                        query = ""
                        category = nil
                    },
                    onEditArrival: {
                        target = baseTarget
                        query = ""
                    },
                    onResetStart: { services.activeTrip.setStart(nil) },
                    startEditable: !addingStop
                )
                Button("Annuler", action: onClose)
                    .font(.xrLabel)
                    .foregroundStyle(EonaColor.accent)
                    .buttonStyle(.borderless)
                    .frame(height: 46)
            }
            .padding(.horizontal, EonaSpacing.lg)
            .padding(.top, EonaSpacing.sm)
            .padding(.bottom, EonaSpacing.xs)

            CategoryRow(selected: category) { picked in
                // After a failed search, the same category again means "try again".
                if category == picked && categoryFailed {
                    categoryAttempt += 1
                } else {
                    category = category == picked ? nil : picked
                }
                categoryPlaces = []
                categoryLoading = category != nil
                categoryFailed = false
            }

            if category == .fuel {
                FuelSearchFilters(
                    selected: fuel,
                    nearestOnly: nearestOnly,
                    cashOnly: cashOnly,
                    onSelect: { picked in
                        services.preferences.updateSettings { $0.preferredFuel = picked }
                    },
                    onSort: { nearest in
                        guard fuel != nil else { return }
                        services.preferences.updateSettings { $0.fuelNearestOnly = nearest }
                    },
                    onCash: { value in
                        guard value != cashOnly else { return }
                        categoryLoading = true
                        services.preferences.updateSettings { $0.fuelCashOnly = value }
                    }
                )
            }

            content(
                waitingForPosition: start == nil && !hasFix,
                fuel: category == .fuel ? fuel : nil,
                fuelOrder: nearestOnly ? .nearest : .price,
                cashOnly: cashOnly
            )
            .frame(maxHeight: .infinity)
        }
        .background {
            // Taken by taps everywhere, the HUD under it included. The glass is drawn larger
            // than the screen: its rim falls outside, and no edge of the map shows around it.
            GeometryReader { proxy in
                Color.clear
                    .frame(width: proxy.size.width + Self.glassBleed * 2, height: proxy.size.height + Self.glassBleed * 2)
                    .glassEffect(.regular.tint(EonaColor.canvas.opacity(0.35)), in: .rect)
                    .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
            }
            .contentShape(.rect)
            .ignoresSafeArea()
        }
        .task(id: TextSearch(query: query, attempt: searchAttempt, session: services.account.session)) {
            await geocode()
        }
        .task(id: CategorySearch(category: category, startId: start?.id, hasFix: hasFix, attempt: categoryAttempt,
                                 cashOnly: category == .fuel && cashOnly)) {
            await searchCategory(from: start)
        }
    }

    @ViewBuilder
    private func content(waitingForPosition: Bool, fuel: FuelType?, fuelOrder: FuelStationOrder, cashOnly: Bool) -> some View {
        if query.trimmingCharacters(in: .whitespacesAndNewlines).count >= Self.minQuery {
            if loading {
                EonaLoadingState(label: "Recherche…")
            } else if let searchFailure {
                EonaMessageState(
                    icon: .symbol(.warning), title: searchFailure.title,
                    message: searchFailure.message, primaryLabel: "Réessayer",
                    onPrimary: {
                        loading = true
                        searchAttempt += 1
                    }
                )
            } else if results.isEmpty {
                EonaMessageState(icon: .symbol(.search), title: "Aucun résultat", message: "Rien ne correspond à « \(query) ».")
            } else {
                ResultList(results: results, onPick: { pick($0) }, onAddStop: quickStop)
            }
        } else if let category {
            if categoryLoading {
                EonaLoadingState(label: category == .fuel ? nil : waitingForPosition ? "En attente de ta position…" : "Recherche autour de toi…")
            } else if categoryFailed {
                if category == .fuel {
                    VStack(alignment: .leading, spacing: EonaSpacing.sm) {
                        Text("Stations indisponibles").font(.xrBodyStrong)
                        EonaButton(title: "Réessayer", variant: .secondary) {
                            categoryLoading = true
                            categoryAttempt += 1
                        }
                    }
                    .padding(EonaSpacing.lg)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                } else {
                    EonaMessageState(
                        icon: .symbol(.warning), title: "Recherche indisponible",
                        message: "Vérifie ta connexion.", primaryLabel: "Réessayer",
                        onPrimary: { categoryAttempt += 1 }
                    )
                }
            } else if categoryPlaces.isEmpty {
                if category == .fuel {
                    Text("Aucune station")
                        .font(.xrBodyStrong)
                        .foregroundStyle(EonaColor.textSecondary)
                        .padding(EonaSpacing.lg)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                } else {
                    EonaMessageState(icon: .symbol(.search), title: "Rien trouvé", message: "Aucun résultat pour « \(category.label) » dans les environs.")
                }
            } else {
                NearbyList(
                    places: categoryPlaces, category: category, fuel: fuel,
                    fuelOrder: fuelOrder, cashOnly: category == .fuel && cashOnly,
                    onPick: { pick($0) }, onAddStop: quickStop
                )
                .id("\(category.rawValue)-\(fuel?.rawValue ?? "")-\(fuelOrder)-\(cashOnly)")
            }
        } else {
            // One block: the frame given to the content must not stretch the first row.
            VStack(spacing: 0) {
                if target == .start {
                    UseMyPositionRow {
                        services.activeTrip.setStart(nil)
                        target = baseTarget
                        query = ""
                    }
                }
                SavedPlacesList(
                    saved: services.savedPlaces,
                    recents: services.recents,
                    showsRecents: services.preferences.settings.tripSuggestions,
                    start: services.activeTrip.start,
                    onPick: { pick($0) },
                    onSetHome: {
                        target = .home
                        query = ""
                    },
                    onSetWork: {
                        target = .work
                        query = ""
                    },
                    onStartFavorite: { trip in
                        // Étape demandée : arrivée du favori ajoutée, départ inchangé.
                        if addingStop {
                            pick(trip.to)
                            return
                        }
                        services.activeTrip.setStart(trip.from)
                        // Choix d'itinéraire d'abord (Rapide, Éco).
                        services.activeTrip.propose(trip.to)
                        onClose()
                    }
                )
            }
        }
    }

    /// Live search, debounced: the backend merges places and addresses.
    private func geocode() async {
        guard !Task.isCancelled else { return }
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let initial = services.account.session
        searchFailure = nil
        results = []
        guard text.count >= Self.minQuery else {
            loading = false
            return
        }
        loading = true
        do {
            // Court : les suggestions suivent la frappe sans bombarder le serveur.
            try await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled, services.account.session == initial else { return }
            let around = services.location.location.map { GeoPoint(lat: $0.latitude, lon: $0.longitude) }
            let found = try await search(text, around: around, session: initial)
            guard !Task.isCancelled, services.account.session == initial else { return }
            results = found
            loading = false
        } catch {
            guard !Task.isCancelled, !(error is CancellationError), services.account.session == initial else { return }
            searchFailure = (error as? SearchAPI.Failure) ?? .unavailable
            loading = false
        }
    }

    /// Un seul nouvel essai après validation du compte. Un nouveau jeton relance la tâche.
    private func search(_ text: String, around: GeoPoint?, session initial: AccountSession?) async throws -> [Place] {
        let api = SearchAPI(client: services.client)
        do {
            return try await api.search(text, around: around, token: initial?.token)
        } catch SearchAPI.Failure.unauthenticated {
            try Task.checkCancellation()
            guard services.account.session == initial else { throw CancellationError() }
            guard let initial else { throw SearchAPI.Failure.unauthenticated }
            let result = await services.account.reload(ifCurrent: initial)
            try Task.checkCancellation()
            guard services.account.session == initial else { throw CancellationError() }
            switch result {
            case .refreshed:
                return try await api.search(text, around: around, token: initial.token)
            case .expired, .superseded:
                throw CancellationError()
            case .unavailable:
                throw SearchAPI.Failure.unavailable
            }
        }
    }

    /// The nearest places of the chosen category, searched from the trip's start, else from the
    /// driver's position as soon as there is one.
    private func searchCategory(from start: Place?) async {
        guard let category else { return }
        categoryFailed = false
        let origin = start.map { GeoPoint(lat: $0.lat, lon: $0.lon) }
            ?? services.location.location.map { GeoPoint(lat: $0.latitude, lon: $0.longitude) }
        guard let origin else {
            categoryPlaces = []
            categoryLoading = true
            return
        }
        categoryLoading = true
        let api = PlacesAPI(client: services.client)
        let found: [Place]?
        if category == .fuel {
            found = await api.nearFuel(
                lat: origin.lat, lon: origin.lon,
                cashOnly: services.preferences.settings.fuelCashOnly
            )?.places
        } else {
            found = await api.near(category: category, lat: origin.lat, lon: origin.lon)
        }
        guard !Task.isCancelled else { return }
        categoryPlaces = found ?? []
        categoryFailed = found == nil
        categoryLoading = false
    }

    private func pick(_ place: Place) {
        switch target {
        case .destination:
            // "Suggestions de trajets" (Confidentialité): only then is the destination kept.
            if services.preferences.settings.tripSuggestions {
                services.recents.add(place)
            }
            // Choix d'itinéraire d'abord (Rapide, Éco) ; trajet lancé au choix.
            services.activeTrip.propose(place)
            onClose()
        case .stop:
            services.activeTrip.addStop(place)
            onClose()
        case .start:
            services.activeTrip.setStart(place)
            target = baseTarget
            query = ""
            category = nil
        case .home:
            services.savedPlaces.setHome(place)
            target = baseTarget
            query = ""
        case .work:
            services.savedPlaces.setWork(place)
            target = baseTarget
            query = ""
        }
    }
}

private extension SearchAPI.Failure {
    var title: String {
        switch self {
        case .unauthenticated: "Connexion au compte requise"
        case .forbidden: "Recherche non autorisée"
        case .rateLimited: "Trop de recherches"
        case .unavailable: "Recherche indisponible"
        }
    }

    var message: String {
        switch self {
        case .unauthenticated: "Reconnecte-toi à ton compte pour relancer la recherche."
        case .forbidden: "Ton compte ne peut pas effectuer cette recherche. Vérifie son état dans ton compte."
        case .rateLimited: "Attends quelques instants, puis réessaie."
        case .unavailable: "Vérifie ta connexion, puis réessaie."
        }
    }
}

/// What the next pick sets: the trip's destination, a stop, its start, or a saved address.
private enum PickTarget {
    case destination
    case stop
    case start
    case home
    case work

    var prompt: String {
        switch self {
        case .destination: "Où allez-vous ?"
        case .stop: "Ajouter une étape"
        case .start: "Point de départ"
        case .home: "Adresse de la maison"
        case .work: "Adresse du travail"
        }
    }
}

/// What restarts the text search, including a renewed account session.
nonisolated private struct TextSearch: Equatable {
    let query: String
    let attempt: Int
    let session: AccountSession?
}

/// What restarts the nearby search.
nonisolated private struct CategorySearch: Equatable {
    let category: PlaceCategory?
    let startId: String?
    let hasFix: Bool
    let attempt: Int
    let cashOnly: Bool
}

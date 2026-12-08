import SwiftUI
import EonaCore
import EonaData

/// The driving HUD, like the Android DriveScreen: the map; on top the search bar or the next
/// maneuver, the stop button and the menu, then the music banner; at the bottom the alerts, the
/// sound and voice buttons and the dock; the map controls on the right.
struct DriveScreen: View {
    let services: AppServices
    let model: DriveModel
    var onOpenSearch: () -> Void
    /// Recherche ouverte pour une étape du trajet.
    var onAddStop: () -> Void
    var onOpenMenu: () -> Void
    /// A blocked action (account blocked, a guest's limit of the day, a members' feature): the
    /// offers show, saying why.
    var onBlocked: (PaywallReason) -> Void

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var following = true
    @State private var mapCamera = DriveMapCameraControl()
    @State private var reportOpen = false
    @State private var limitReportOpen = false
    @State private var pendingDelete: String?
    @State private var dockOpen = false
    @State private var dockCloseRequest = 0
    @State private var shareOpen = false
    /// A group member's card, opened from their photo (strip or map).
    @State private var card: MemberCardTarget?

    /// Arrêter la navigation pendant un trajet en groupe, c'est quitter le groupe : on demande.
    @State private var confirmStop = false
    /// Which audio bar is open, if any: only one at a time, and it hides its neighbours.
    @State private var audioMenu: AudioMenu?
    @State private var heights = Heights(safe: 700, screen: 800)
    @State private var aboveDockHeight: CGFloat = 0
    @State private var topBarHeight: CGFloat = 0
    /// Hauteur du choix d'itinéraire : la vue d'ensemble des routes reste au-dessus.
    @State private var choiceHeight: CGFloat = 360
    @State private var stopsOpen = false
    @State private var parkingOpen = false
    @State private var positionCopier = PositionCopier()
    /// Repère touché sur la carte : la feuille « Stationnement » s'ouvre sur sa fiche.
    @State private var parkingFocus: String?
    /// « Protection pluie » : écran verrouillé en roulant, contre les gouttes.
    @State private var rainLocked = false

    var body: some View {
        let state = model.state
        let restricted = services.account.account?.isRestricted == true
        let onReportTap: ((String) -> Void)? = services.account.role == .admin ? { pendingDelete = $0 } : nil
        // Day or night ("Thème général", on the window): the map draws like the HUD over it.
        let mapDark = colorScheme == .dark

        ZStack {
            DriveMapView(
                location: state.location,
                content: state.map,
                following: following,
                speedLimitKmh: state.officialLimitKmh,
                dark: mapDark,
                cameraControl: mapCamera,
                onUserGesture: { following = false },
                onReportTap: onReportTap,
                onMemberTap: { card = model.cardTarget(for: $0) },
                group: model.groupMap,
                vehicle: services.preferences.vehicleType,
                preview: RoutePreview(model.routeChoice, bottomInset: choiceHeight + 2 * EonaSpacing.lg),
                places: mapPlaces,
                onPlaceTap: { key in
                    if let id = MapPlace.parkingId(key) {
                        parkingFocus = id
                        parkingOpen = true
                    } else {
                        stopsOpen = true
                    }
                }
            )
            .ignoresSafeArea()

            // Une barre audio ouverte se referme dès qu'on touche ailleurs.
            if audioMenu != nil {
                Color.clear
                    .contentShape(.rect)
                    .ignoresSafeArea()
                    .onTapGesture { withAnimation(AudioBarMotion.spring) { audioMenu = nil } }
            }

            MapCredits()
            topBar(state, restricted: restricted)
            if let choice = model.routeChoice {
                routeChoicePanel(choice)
            } else {
                bottomColumn(state, restricted: restricted, dockOpen: dockOpen)
                if rainLocked {
                    rainLockBadge
                } else {
                    mapControls(restricted: restricted, dockOpen: dockOpen)
                }
            }
            // Verrouillé : aucun geste ne passe, la carte et le HUD restent lisibles.
            if rainLocked {
                Color.clear
                    .contentShape(.rect)
                    .ignoresSafeArea()
                    .highPriorityGesture(DragGesture(minimumDistance: 0))
                    .accessibilityHidden(true)
            }
        }
        .animation(.snappy, value: rainLocked)
        .onChange(of: state.speedKmh) { _, _ in updateRainLock() }
        .onChange(of: state.isSearchingGps) { _, _ in updateRainLock() }
        .onChange(of: services.preferences.settings.rainLock) { _, _ in updateRainLock() }
        .animation(.snappy, value: model.routeChoice == nil)
        // Choix d'itinéraire : vue d'ensemble ; choix fini, la carte suit à nouveau le conducteur.
        .onChange(of: model.routeChoice == nil) { _, closed in
            following = closed
        }
        .onGeometryChange(for: Heights.self) { proxy in
            Heights(safe: proxy.size.height, screen: proxy.size.height + proxy.safeAreaInsets.top + proxy.safeAreaInsets.bottom)
        } action: { heights = $0 }
        .sheet(isPresented: $reportOpen) {
            ReportSheet(role: services.account.role) { draft in
                model.report(draft)
                reportOpen = false
            }
        }
        .sheet(item: $card) { target in
            MemberCardSheet(model: model, target: target) { id in
                card = nil
                model.focusGroup(on: id)
                following = true
            }
            .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $stopsOpen) {
            StopsSheet(trip: services.activeTrip) {
                stopsOpen = false
                addStop()
            }
        }
        .sheet(isPresented: $parkingOpen) {
            ParkingSheet(parking: services.parking, location: services.location, vehicle: parkedVehicle, focus: parkingFocus) {
                parkingOpen = false
            }
        }
        .sheet(isPresented: $shareOpen) {
            TripShareSheet(model: model) { shareOpen = false }
                // The sheet keeps the system's Liquid Glass, like the rest of the HUD's sheets.
                .presentationDetents([.medium, .large])
        }

        .confirmationDialog("Arrêter la navigation ?", isPresented: $confirmStop, titleVisibility: .visible) {
            Button("Arrêter et quitter le groupe", role: .destructive) {
                model.stopNavigation()
            }
            Button("Continuer", role: .cancel) {}
        } message: {
            Text("Tu quitteras aussi le trajet en groupe. Les autres continuent sans toi.")
        }
        .sheet(isPresented: $limitReportOpen) {
            SpeedLimitSheet(currentKmh: model.state.officialLimitKmh) { kmh in
                model.reportSpeedLimit(kmh)
                limitReportOpen = false
            }
        }
        .alert("Supprimer ce signalement ?", isPresented: deleteConfirmation) {
            Button("Annuler", role: .cancel) { pendingDelete = nil }
            Button("Supprimer", role: .destructive) {
                if let id = pendingDelete { model.deleteReport(id) }
                pendingDelete = nil
            }
        } message: {
            Text("Modération admin — action définitive.")
        }
        .task {
            model.start()
            services.music.setForeground(scenePhase == .active)
            services.music.refresh()
        }
        .onDisappear {
            services.music.setForeground(false)
            positionCopier.cancel()
        }
        .onChange(of: scenePhase) { _, phase in
            services.music.setForeground(phase == .active)
            // Back from Réglages or Music: access and the track may have changed meanwhile.
            if phase == .active { services.music.refresh() }
            // Presence: on screen, or left (the last ping outside a trip).
            if phase == .active { model.sceneChanged(active: true) }
            if phase == .background {
                model.sceneChanged(active: false)
                positionCopier.cancel()
            }
        }
    }

    // MARK: Route choice

    /// Rapide, Éco, Perso : au bas de la carte, à la place du dock.
    private func routeChoicePanel(_ choice: RouteChoice) -> some View {
        RouteChoiceCard(
            choice: choice,
            fuel: model.fuelEstimate,
            stops: services.activeTrip.stops,
            canAddStop: services.activeTrip.stops.count < ActiveTripStore.maxStops,
            onAddStop: addStop,
            onEditStops: { stopsOpen = true },
            onSelect: { model.selectRoute($0) },
            onStart: { model.startChosenRoute() },
            onRetry: { model.retryRouteChoice() },
            onClose: { model.cancelRouteChoice() },
            starting: model.startingRoute,
            startError: model.routeStartError
        )
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { choiceHeight = $0 }
        .padding(EonaSpacing.lg)
        .frame(maxHeight: .infinity, alignment: .bottom)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    // MARK: Stops & parking

    /// Étapes numérotées dans l'ordre, puis les véhicules garés.
    private var mapPlaces: [MapPlace] {
        let stops = services.activeTrip.stops.enumerated().map { index, stop in
            MapPlace(key: "stop-\(stop.id)", kind: .stop(index + 1), lat: stop.lat, lon: stop.lon)
        }
        let parked = services.parking.spots.map { spot in
            MapPlace(key: MapPlace.parkingKey(spot.id), kind: .parking(spot.vehicle), lat: spot.lat, lon: spot.lon)
        }
        return stops + parked
    }

    private func addStop() {
        dockCloseRequest += 1
        dockOpen = false
        onAddStop()
    }

    /// « P » : la feuille « Stationnement », sur la liste des repères.
    private func parkTapped() {
        parkingFocus = nil
        parkingOpen = true
    }

    /// Véhicule d'un nouveau repère : celui des réglages, au plus proche.
    private var parkedVehicle: ParkedVehicle {
        switch services.preferences.vehicleType {
        case .motorcycle, .scooter50: .motorcycle
        default: .car
        }
    }

    // MARK: Protection pluie

    /// Verrou à 15 km/h, levé sous 10 : un feu rouge déverrouille, un ralentissement non. GPS perdu :
    /// levé, le conducteur n'est jamais bloqué sans vitesse connue.
    private func updateRainLock() {
        let state = model.state
        let speed = state.speedKmh
        let next = services.preferences.settings.rainLock && !state.isSearchingGps
            && (speed >= Self.rainLockKmh || (rainLocked && speed >= Self.rainUnlockKmh))
        guard next != rainLocked else { return }
        rainLocked = next
        guard next else { return }
        // Feuilles et menus fermés : les gouttes ne touchent rien.
        reportOpen = false
        limitReportOpen = false
        shareOpen = false
        stopsOpen = false
        parkingOpen = false
        card = nil
        audioMenu = nil
        dockCloseRequest += 1
        dockOpen = false
    }

    private static let rainLockKmh = 15
    private static let rainUnlockKmh = 10

    /// À la place des boutons de carte : le cadenas.
    private var rainLockBadge: some View {
        Image(systemName: "lock.fill")
            .font(.system(size: 20, weight: .semibold))
            .foregroundStyle(EonaColor.textSecondary)
            .frame(width: 56, height: 56)
            .glassEffect(.regular, in: .circle)
            .padding(.trailing, EonaSpacing.lg)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
            .accessibilityElement()
            .accessibilityLabel("Écran verrouillé, protection pluie")
            .transition(.scale.combined(with: .opacity))
    }

    // MARK: Top

    private func topBar(_ state: DriveState, restricted: Bool) -> some View {
        VStack(spacing: EonaSpacing.sm) {
            HStack(spacing: EonaSpacing.sm) {
                ZStack {
                    if let guidance = state.guidance {
                        GuidanceBanner(instruction: guidance)
                            .transition(.opacity)
                    } else if state.trip == nil {
                        HudSearchBar {
                            if restricted {
                                onBlocked(.restricted)
                            } else if limits?.tripsLeft() == 0 {
                                onBlocked(.tripLimit)
                            } else {
                                dockCloseRequest += 1
                                dockOpen = false
                                onOpenSearch()
                            }
                        }
                        .transition(.opacity)
                    }
                }
                .frame(maxWidth: .infinity)

                // While navigating, a one-tap stop.
                if state.trip != nil {
                    EonaIconButton(icon: .symbol(.close), label: "Arrêter la navigation", size: 48) {
                        if model.groupLive {
                            confirmStop = true
                        } else {
                            model.stopNavigation()
                        }
                    }
                    .transition(.scale.combined(with: .opacity))
                }
                EonaIconButton(icon: .symbol(.menu), label: "Menu", size: 48, action: onOpenMenu)
            }

            // En route : étapes (« 2 étapes · Boulangerie »), ou « + Étape ».
            if state.trip != nil {
                StopsChip(stops: services.activeTrip.stops) {
                    if services.activeTrip.stops.isEmpty { addStop() } else { stopsOpen = true }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .transition(.opacity)
            }
            if let notice = model.stopNotice {
                HudNoticeBanner(symbol: .check, tint: EonaColor.success, text: notice) { model.acknowledgeStopNotice() }
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            // Under the search bar (or the guidance), in the flow: it never covers either.
            if let notice = model.fasterNotice {
                FasterRouteBanner(notice: notice)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            if let notice = model.groupNotice {
                GroupNoticeBanner(text: notice) { model.acknowledgeGroupNotice() }
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            if model.musicOpen {
                MusicBanner(player: services.music)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            // The others of the group, one chip each: a tap follows them on the map.
            if model.groupLive {
                GroupStrip(
                    model: model,
                    onOverview: {
                        following = false
                        model.showWholeGroup()
                    },
                    onFocus: { id in
                        model.focusGroup(on: id)
                        following = true
                    },
                    onCard: { card = model.cardTarget(for: $0) }
                )
            }
        }
        .padding(.horizontal, EonaSpacing.lg)
        .padding(.vertical, EonaSpacing.md)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { topBarHeight = $0 }
        .frame(maxHeight: .infinity, alignment: .top)
        .animation(.easeInOut(duration: 0.25), value: state.guidance == nil)
        .animation(.easeInOut(duration: 0.25), value: state.trip == nil)
        .animation(.snappy, value: model.musicOpen)
        .animation(.snappy, value: model.fasterNotice)
        .animation(.snappy, value: model.groupNotice)
        .animation(.snappy, value: model.groupLive)
        .animation(.snappy, value: model.stopNotice)
    }

    // MARK: Bottom

    private func bottomColumn(_ state: DriveState, restricted: Bool, dockOpen: Bool) -> some View {
        // A popup only close by: the alert lives farther out for the voice and the beeps, at their
        // own distances. Alerts swiped away stay off the HUD for a while (still live for the voice).
        let shownAlerts = state.alerts.filter {
            $0.distanceMeters <= AlertsAhead.popupDistanceMeters && !model.dismissedAlerts.contains($0.key)
        }
        let showAlerts = !shownAlerts.isEmpty && !restricted
        let hasArrival = model.arrival != nil
        let hasAbove = hasArrival || model.finishedGroup != nil || showAlerts || state.routeError || model.slowdownPrompt != nil || !dockOpen
        let topInset = hasArrival ? topBarHeight : 0
        let expanded = min(
            heights.screen * 0.8,
            heights.safe - topInset - 2 * EonaSpacing.lg - aboveDockHeight - (hasAbove ? EonaSpacing.md : 0)
        )
        return VStack(spacing: 0) {
            VStack(spacing: EonaSpacing.md) {
                if showAlerts {
                    AlertStack(
                        alerts: shownAlerts,
                        onDismiss: { model.dismissAlert($0) },
                        canVote: { canVote($0) },
                        onVote: { alert, confirm in
                            if let id = alert.id { model.vote(id, confirm: confirm) }
                        },
                        // A fixed radar, while the car moves (its course is the vote).
                        canSayNotMyWay: { alert in
                            alert.id != nil && alert.lastReportedLabel == nil && state.speedKmh >= 6
                                && (alert.type == .radarFixed || alert.type == .camera)
                        },
                        onNotMyWay: { model.radarNotMyWay($0) }
                    )
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                if state.routeError {
                    RouteErrorBanner()
                        .transition(.opacity)
                }
                if model.slowdownPrompt != nil {
                    SlowdownPromptCard { model.answerSlowdown($0) }
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                // Le classement attend la fermeture du bilan d'arrivée.
                if let arrival = model.arrival {
                    ArrivalCard(arrival: arrival) { model.dismissArrival() }
                        // Laisse libre la colonne des commandes carte.
                        .padding(.trailing, !dockOpen && !rainLocked ? 56 + EonaSpacing.sm : 0)
                        .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                } else if model.finishedGroup != nil {
                    GroupFinishCard(model: model)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                // Alert sound and voice, reachable without opening the dock, on the left so the
                // report button stays on the right.
                if !dockOpen {
                    // Each audio bar keeps a button's width in the row and grows to the right over
                    // its neighbours, which fade where they stand: nothing slides, nothing jumps.
                    HStack(spacing: EonaSpacing.sm) {
                        alertSoundButton
                            .frame(width: 48, alignment: .leading)
                            .zIndex(audioMenu == .sound ? 1 : 0)
                        voiceButton
                            .frame(width: 48, alignment: .leading)
                            .zIndex(audioMenu == .voice ? 1 : 0)
                            .audioMakesWay(audioMenu == .sound)
                        // Always there, trip or not: a group is joined before leaving home.
                        shareButton.audioMakesWay(audioMenu != nil)
                        if model.inGroup {
                            groupButton.audioMakesWay(audioMenu != nil)
                        }
                        Spacer(minLength: 0)
                    }
                    .animation(AudioBarMotion.spring, value: audioMenu)
                    .transition(.opacity)
                    .layoutPriority(1)
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { aboveDockHeight = $0 }

            if hasAbove {
                Color.clear.frame(height: EonaSpacing.md)
            }

            DriveDock(
                speedKmh: state.speedKmh,
                limitKmh: state.speedLimitKmh,
                status: state.speedStatus,
                searching: state.isSearchingGps,
                trip: state.trip,
                maxHeight: expanded,
                preferences: services.preferences,
                hasPlus: services.account.hasPlus,
                parked: !services.parking.spots.isEmpty,
                onParking: parkTapped,
                copyStatus: positionCopier.status,
                copyCount: positionCopier.copies,
                onCopyPosition: { positionCopier.copy(from: services.location) },
                // A position is needed to report a limit.
                onLimitClick: state.isSearchingGps ? nil : {
                    if restricted { onBlocked(.restricted) } else { limitReportOpen = true }
                },
                closeRequest: dockCloseRequest,
                onOpenChange: { self.dockOpen = $0 }
            )
            .layoutPriority(1)
        }
        .padding(EonaSpacing.lg)
        .padding(.top, topInset)
        .frame(maxHeight: .infinity, alignment: .bottom)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.28), value: model.arrival?.id)
        .animation(.snappy, value: showAlerts)
        .animation(.snappy, value: state.routeError)
        .animation(.snappy, value: model.slowdownPrompt)
        .animation(.easeInOut(duration: 0.2), value: dockOpen)
    }

    /// Only crowd reports, close ahead, and one voice per driver.
    private func canVote(_ alert: RoadAlert) -> Bool {
        guard let id = alert.id else { return false }
        return alert.lastReportedLabel != nil
            && !model.votedReports.contains(id)
            && alert.distanceMeters <= AlertsAhead.voteDistanceMeters
    }

    /// Alert sound: silent, sound, sound and vibration — the three laid side by side.
    private var alertSoundButton: some View {
        let prefs = services.preferences.alerts
        let mode: AlertSoundMode = !prefs.sound ? .silent : (prefs.vibration ? .soundAndBuzz : .sound)
        return AudioOptionBar(
            options: [
                AudioOption(value: AlertSoundMode.silent, icon: .bellOff, label: "Silencieux"),
                AudioOption(value: AlertSoundMode.sound, icon: .bell, label: "Son"),
                AudioOption(value: AlertSoundMode.soundAndBuzz, icon: .bellRinging, label: "Son et vibration"),
            ],
            selected: mode,
            label: "Son des alertes",
            open: Binding(get: { audioMenu == .sound }, set: { audioMenu = $0 ? .sound : nil })
        ) { picked in
            services.preferences.updateAlerts { alerts in
                alerts.sound = picked != .silent
                alerts.vibration = picked == .soundAndBuzz
            }
        }
    }

    /// Spoken guidance and alert announcements, on or off.
    /// "Trajet en groupe", quand il y en a un : le groupe, son code, ce que je partage. Les
    /// autres, eux, sont sur la carte. Le point dit si je partage ma position ou non.
    private var groupButton: some View {
        EonaIconButton(icon: .symbol(.people), label: "Trajet en groupe", size: 48) {
            if services.account.hasPlus { shareOpen = true } else { onBlocked(.groups) }
        }
        .overlay(alignment: .topTrailing) {
            if !services.account.hasPlus {
                Image(systemName: "lock.fill")
                    .font(.caption2)
                    .foregroundStyle(EonaColor.textTertiary)
            } else {
                Circle()
                    .fill(model.groupSharing ? EonaColor.accent : EonaColor.textTertiary)
                    .frame(width: 10, height: 10)
                    .offset(x: 2, y: -2)
            }
        }
    }

    /// "Partager mon trajet", toujours affiché : hors trajet, la feuille s'ouvre sur « En
    /// groupe » pour rejoindre avec un code ; le lien, lui, se crée une fois en route.
    private var shareButton: some View {
        EonaIconButton(icon: .asset(.share), label: "Partager mon trajet", size: 48) {
            shareOpen = true
        }
        .overlay(alignment: .topTrailing) {
            // Un partage en cours se voit d'un coup d'œil.
            if model.tripShare != nil {
                Circle()
                    .fill(EonaColor.accent)
                    .frame(width: 10, height: 10)
                    .offset(x: 2, y: -2)
            }
        }
    }

    private var voiceButton: some View {
        let voice = services.preferences.alerts.voice
        return AudioOptionBar(
            options: [
                AudioOption(value: false, icon: .volumeOff, label: "Voix coupée"),
                AudioOption(value: true, icon: .volumeOn, label: "Voix activée"),
            ],
            selected: voice,
            label: "Annonces vocales",
            open: Binding(get: { audioMenu == .voice }, set: { audioMenu = $0 ? .voice : nil })
        ) { picked in
            services.preferences.updateAlerts { $0.voice = picked }
        }
    }

    /// Which of the two audio bars is open.
    private enum AudioMenu {
        case sound
        case voice
    }

    /// What the alert-sound bar offers, in order.
    private enum AlertSoundMode {
        case silent
        case sound
        case soundAndBuzz
    }

    // MARK: Map controls

    /// Recentrage, musique, vue et signalement : même taille, masqués par le dock ouvert.
    private func mapControls(restricted: Bool, dockOpen: Bool) -> some View {
        ZStack {
            if !dockOpen {
                GlassEffectContainer(spacing: EonaSpacing.sm) {
                    VStack(spacing: EonaSpacing.sm) {
                        if !following || model.groupFocus != nil {
                            EonaIconButton(icon: .symbol(.recenter), label: "Recentrer", size: 56, tint: EonaColor.accent) {
                                model.focusGroup(on: nil)
                                following = true
                            }
                        }
                        // Musique accessible à tous, invité et gratuit compris.
                        EonaIconButton(icon: .symbol(.music), label: model.musicOpen ? "Fermer la musique" : "Musique", size: 56) {
                            model.toggleMusic()
                        }
                        EonaIconButton(
                            text: mapCamera.isTilted ? "2D" : "3D",
                            label: mapCamera.isTilted ? "Vue 2D" : "Vue 3D",
                            size: 56,
                            action: mapCamera.toggleTilt
                        )
                        // The main crowdsourcing action: signal something on the road.
                        // Neutral glass and a grey warning triangle, as drawn in the new asset.
                        EonaIconButton(icon: .symbol(.warning), label: "Signaler", size: 56, tint: EonaColor.textSecondary) {
                            if restricted {
                                onBlocked(.restricted)
                            } else if limits?.reportsLeft() == 0 {
                                onBlocked(.reportLimit)
                            } else {
                                reportOpen = true
                            }
                        }
                    }
                }
                .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .padding(.trailing, EonaSpacing.lg)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
        .animation(.snappy, value: following)
        .animation(.easeInOut(duration: 0.2), value: dockOpen)
    }

    /// A guest's limits of the day; nil for members, who have none.
    private var limits: DailyLimits? {
        services.account.account?.limits
    }

    private var deleteConfirmation: Binding<Bool> {
        Binding(
            get: { pendingDelete != nil },
            set: { if !$0 { pendingDelete = nil } }
        )
    }
}

/// The safe-area height and the full screen height, for the dock's reach.
nonisolated private struct Heights: Equatable, Sendable {
    let safe: CGFloat
    let screen: CGFloat
}

private struct HudSearchBar: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: EonaSpacing.sm) {
                Image(EonaSymbol.search)
                    .font(.system(size: 17, weight: .semibold))
                Text("Où allez-vous ?")
                    .font(.xrBody)
                Spacer(minLength: 0)
            }
            .foregroundStyle(EonaColor.textSecondary)
            .padding(.horizontal, EonaSpacing.lg)
            .frame(height: 48)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .capsule)
    }
}

/// The Plans credits, always on the map but as discreet as can be: a tiny line in the
/// home-indicator strip, opening Apple's legal notice.
private struct MapCredits: View {
    var body: some View {
        Link(destination: LegalScreen.appleData) {
            HStack(spacing: 2) {
                Image(EonaSymbol.appleLogo)
                Text("Plans · Mentions légales")
            }
            .font(.system(size: 8, weight: .medium))
            .foregroundStyle(EonaColor.textSecondary.opacity(0.6))
        }
        .accessibilityLabel("Plans, mentions légales")
        .padding(.leading, EonaSpacing.xl)
        .padding(.bottom, EonaSpacing.xs)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        .ignoresSafeArea(edges: .bottom)
    }
}

/// En route : « 2 étapes · Boulangerie » (la prochaine), ou « + Étape » sans étape.
private struct StopsChip: View {
    let stops: [Place]
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: EonaSpacing.xs) {
                Image(stops.isEmpty ? EonaSymbol.plus : EonaSymbol.mapPin)
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(EonaColor.accent)
                Text(RouteChoiceText.stops(stops.map(\.name)))
                    .font(.xrCaption)
                    .foregroundStyle(stops.isEmpty ? EonaColor.textSecondary : EonaColor.textPrimary)
                    .lineLimit(1)
            }
            .padding(.horizontal, EonaSpacing.md)
            .frame(height: 32)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .capsule)
        .accessibilityLabel(stops.isEmpty ? "Ajouter une étape" : RouteChoiceText.stops(stops.map(\.name)))
    }
}

/// Un mot bref sous la barre du haut : étape atteinte, véhicule garé. Touché : refermé.
private struct HudNoticeBanner: View {
    let symbol: EonaSymbol
    let tint: Color
    let text: String
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: EonaSpacing.sm) {
            Image(symbol)
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(tint)
                .frame(width: 28, height: 28)
                .background(tint.opacity(0.16), in: .circle)
            Text(text)
                .font(.xrLabel)
                .foregroundStyle(EonaColor.textPrimary)
                .lineLimit(2)
            Spacer(minLength: 0)
        }
        .padding(EonaSpacing.md)
        .glassEffect(.regular, in: .rect(cornerRadius: EonaRadius.lg))
        .onTapGesture(perform: onDismiss)
        .accessibilityElement(children: .combine)
    }
}

/// A faster way around the traffic was taken: the time it saves, for a few seconds; or the way
/// around a closed road.
/// A word about the group — cancelled by its host, left on stopping — a few seconds.
private struct GroupNoticeBanner: View {
    let text: String
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: EonaSpacing.sm) {
            Image(systemName: EonaSymbol.people.rawValue)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(EonaColor.accent)
            Text(text)
                .font(.xrLabel)
                .foregroundStyle(EonaColor.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(EonaSpacing.md)
        .glassEffect(.regular, in: .rect(cornerRadius: EonaRadius.lg))
        .onTapGesture(perform: onDismiss)
        .accessibilityElement(children: .combine)
    }
}

private struct FasterRouteBanner: View {
    let notice: FasterRouteNotice

    var body: some View {
        HStack(spacing: EonaSpacing.sm) {
            Image(EonaSymbol.fasterRoute)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(EonaColor.success)
            VStack(alignment: .leading, spacing: 2) {
                Text(notice.closedRoad ? "Route fermée devant" : "Itinéraire plus rapide")
                    .font(.xrLabel)
                    .foregroundStyle(EonaColor.textPrimary)
                Text(subtitle)
                    .font(.xrFootnote)
                    .foregroundStyle(EonaColor.textSecondary)
            }
            Spacer(minLength: 0)
        }
        .padding(EonaSpacing.md)
        .glassEffect(.regular, in: .rect(cornerRadius: EonaRadius.lg))
        .overlay {
            RoundedRectangle(cornerRadius: EonaRadius.lg).strokeBorder(EonaColor.success, lineWidth: 1)
        }
        .accessibilityElement(children: .combine)
    }

    private var subtitle: String {
        if notice.closedRoad { return "Nouvel itinéraire pour la contourner" }
        return notice.gainMinutes > 1 ? "\(notice.gainMinutes) min gagnées avec le trafic" : "1 min gagnée avec le trafic"
    }
}

/// Bilan figé, thème EONA partagé. « Terminé » reste hors du contenu défilant.
private struct ArrivalCard: View {
    let arrival: TripArrival
    let onDismiss: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(alignment: .leading, spacing: EonaSpacing.xl) {
            ViewThatFits(in: .vertical) {
                summary.fixedSize(horizontal: false, vertical: true)
                ScrollView {
                    summary
                }
                .scrollBounceBehavior(.basedOnSize)
            }
            EonaButton(title: "Terminé", fillWidth: true, action: onDismiss)
                .fixedSize(horizontal: false, vertical: true)
                .layoutPriority(1)
        }
        .padding(EonaSpacing.xl)
        .glassEffect(.regular, in: .rect(cornerRadius: EonaRadius.xxl))
        .overlay {
            RoundedRectangle(cornerRadius: EonaRadius.xxl)
                .strokeBorder(EonaColor.border, lineWidth: 0.5)
        }
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: EonaSpacing.xl) {
            VStack(alignment: .leading, spacing: EonaSpacing.sm) {
                HStack(spacing: EonaSpacing.sm) {
                    Image(arrival.arrived ? EonaSymbol.flag : EonaSymbol.navigation)
                        .foregroundStyle(EonaColor.accentControlGradient)
                        .accessibilityHidden(true)
                    Text(arrival.arrived ? "À DESTINATION" : "NAVIGATION ARRÊTÉE")
                        .tracking(1.2)
                        .foregroundStyle(EonaColor.textSecondary)
                }
                .font(.xrCaption)
                Text(arrival.arrived ? arrival.record.toLabel : "Vers \(arrival.record.toLabel)")
                    .font(.xrTitle)
                    .foregroundStyle(EonaColor.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                HStack(spacing: EonaSpacing.xs) {
                    Text(arrival.arrived ? "Arrivée à" : "Fin à")
                    Text(arrival.endedAt, format: .dateTime.hour().minute())
                        .monospacedDigit()
                }
                .font(.xrFootnote)
                .foregroundStyle(EonaColor.textSecondary)
                .accessibilityElement(children: .combine)
            }
            metricsLayout {
                figure("Durée totale", duration)
                figure("Distance parcourue", distance)
            }
            if arrival.record.alertsCount > 0 {
                HStack(alignment: .firstTextBaseline, spacing: EonaSpacing.sm) {
                    Text("Alertes traversées")
                    Spacer(minLength: 0)
                    Text(arrival.record.alertsCount, format: .number)
                        .monospacedDigit()
                }
                .font(.xrFootnote)
                .foregroundStyle(EonaColor.textSecondary)
                .accessibilityElement(children: .combine)
            }
        }
    }

    private var metricsLayout: AnyLayout {
        dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: EonaSpacing.md))
            : AnyLayout(HStackLayout(alignment: .top, spacing: EonaSpacing.xl))
    }

    private func figure(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: EonaSpacing.xs) {
            Text(value)
                .font(.xrTitle.monospacedDigit())
                .foregroundStyle(EonaColor.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Text(label)
                .font(.xrFootnote)
                .foregroundStyle(EonaColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label), \(value)")
    }

    private var duration: String {
        let record = arrival.record
        return record.durationSeconds < 60 ? "\(record.durationSeconds) s" : record.durationLabel
    }

    private var distance: String {
        let record = arrival.record
        return record.distanceMeters < 1000 ? "\(record.distanceMeters) m" : record.distanceLabel
    }
}

/// "Ralentissement du trafic ?": two large answers, readable at a glance; it goes by itself
/// after a few seconds.
private struct SlowdownPromptCard: View {
    let onAnswer: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: EonaSpacing.md) {
            HStack(spacing: EonaSpacing.sm) {
                EonaIconView(icon: .asset(.reportTrafficJam), size: 24)
                    .foregroundStyle(EonaColor.warning)
                Text("Ralentissement du trafic ?")
                    .font(.xrHeadline)
                    .foregroundStyle(EonaColor.textPrimary)
                Spacer(minLength: 0)
            }
            HStack(spacing: EonaSpacing.sm) {
                EonaButton(title: "Non", variant: .secondary, fillWidth: true) { onAnswer(false) }
                EonaButton(title: "Oui", fillWidth: true) { onAnswer(true) }
            }
        }
        .padding(EonaSpacing.md)
        .glassEffect(.regular, in: .rect(cornerRadius: EonaRadius.lg))
    }
}

private struct RouteErrorBanner: View {
    var body: some View {
        HStack(spacing: EonaSpacing.sm) {
            Image(EonaSymbol.warning)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(EonaColor.hazard)
            Text("Itinéraire indisponible — vérifie la connexion et réessaie.")
                .font(.xrSubhead)
                .foregroundStyle(EonaColor.textPrimary)
            Spacer(minLength: 0)
        }
        .padding(EonaSpacing.md)
        .glassEffect(.regular, in: .rect(cornerRadius: EonaRadius.lg))
        .overlay {
            RoundedRectangle(cornerRadius: EonaRadius.lg).strokeBorder(EonaColor.hazard, lineWidth: 1)
        }
    }
}

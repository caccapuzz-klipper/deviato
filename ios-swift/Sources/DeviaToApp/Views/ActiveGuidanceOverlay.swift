#if os(iOS)
import DeviaToCore
import SwiftUI

/// Persistent active guidance overlay:
/// - Stays active until the user explicitly taps `Termina`.
/// - Can be collapsed to a slim pill so the user can freely navigate the whole app.
/// - Clear `‹ Indietro` / `Avanti ›` step controls + clickable horizontal step chips.
/// - Shows palina code, headsign/direction, and live transfer verification.
struct ActiveGuidanceOverlay: View {
    @Environment(AppStore.self) private var store
    let guidance: ActiveGuidanceState

    var body: some View {
        if guidance.isCollapsed {
            collapsedPill
        } else {
            expandedCard
        }
    }

    private var collapsedPill: some View {
        HStack(spacing: 10) {
            if let leg = guidance.currentLeg {
                if leg.type == .transit {
                    LineBadgeView(
                        text: leg.line?.shortName ?? "?",
                        colorHex: leg.line?.colorHex,
                        isMetro: leg.line?.isMetro ?? false,
                        isTram: leg.line?.isTram ?? false,
                        compact: true
                    )
                } else {
                    Image(systemName: "figure.walk")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(DeviaToTheme.brandAccent)
                }
                Text("Tappa \(guidance.currentStepIndex + 1)/\(guidance.option.legs.count) · \(leg.toName)")
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
            }
            Spacer()
            Button {
                withAnimation(.spring(duration: 0.3)) {
                    store.toggleGuidanceCollapse()
                }
            } label: {
                Image(systemName: "chevron.down.circle.fill")
                    .font(.title3)
                    .foregroundStyle(DeviaToTheme.brandAccent)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: Capsule())
        .shadow(color: .black.opacity(0.16), radius: 10, y: 3)
        .contentShape(Capsule())
        .onTapGesture {
            withAnimation(.spring(duration: 0.3)) {
                store.toggleGuidanceCollapse()
            }
        }
    }

    private var expandedCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Header row: step counter, collapse, discreet Termina
            HStack {
                StatusPillView(
                    label: "Guida attiva · \(guidance.currentStepIndex + 1)/\(guidance.option.legs.count)",
                    color: DeviaToTheme.statusLiveGreen,
                    icon: "location.north.fill"
                )
                Spacer()
                Button {
                    withAnimation(.spring(duration: 0.3)) {
                        store.toggleGuidanceCollapse()
                    }
                } label: {
                    Image(systemName: "chevron.up")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(6)
                }
                Button("Termina") {
                    store.stopGuidance()
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Color.secondary.opacity(0.16), in: Capsule())
            }

            // Current step details
            if let leg = guidance.currentLeg {
                HStack(alignment: .top, spacing: 12) {
                    if leg.type == .walk {
                        Image(systemName: "figure.walk")
                            .font(.title2.weight(.bold))
                            .foregroundStyle(DeviaToTheme.brandAccent)
                            .frame(width: 44, height: 44)
                            .background(DeviaToTheme.brandAccent.opacity(0.15), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    } else {
                        LineBadgeView(
                            text: leg.line?.shortName ?? "?",
                            colorHex: leg.line?.colorHex,
                            isMetro: leg.line?.isMetro ?? false,
                            isTram: leg.line?.isTram ?? false,
                            hasDeviation: leg.hasDeviation
                        )
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        if leg.type == .walk {
                            Text("Cammina verso \(leg.toName)")
                                .font(.subheadline.weight(.bold))
                            Text("\(Int(leg.distanceMeters.rounded())) m · circa \(leg.durationMinutes) min")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            let dir = leg.headsign.map { "verso \($0)" } ?? ""
                            Text("\(leg.line?.modeLabel ?? "Linea") \(leg.line?.shortName ?? "") \(dir)")
                                .font(.subheadline.weight(.bold))
                                .lineLimit(2)
                            Text("Sali a \(leg.fromName)\(leg.fromStop?.code.map { " · Palina \($0)" } ?? "")")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text("Scendi a \(leg.toName) (\(leg.stopCount) \(leg.stopCount == 1 ? "fermata" : "fermate"))")
                                .font(.caption)
                                .foregroundStyle(.secondary)

                            if let dep = leg.departureTimeLabel {
                                Text(leg.isMetroStatic ? "Orario programmato: \(dep) (Metro)" : "Passaggio: \(dep)\(leg.isRealtime ? " · Live" : "")")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(leg.isRealtime ? DeviaToTheme.statusLiveGreen : .primary)
                            }
                        }
                    }
                    Spacer(minLength: 0)
                }

                if let check = leg.transferCheck {
                    let color: Color = switch check.status {
                    case .comfortable: DeviaToTheme.statusLiveGreen
                    case .tight: DeviaToTheme.statusTightAmber
                    case .missed: DeviaToTheme.statusAlertRed
                    case .scheduledOnly: .secondary
                    }
                    Label(
                        check.status == .scheduledOnly
                            ? "Metro M1 · solo orario statico GTFS"
                            : "Coincidenza a \(check.transferStop.name): \(check.departureLabel ?? "n/d")\(check.marginMinutes.map { " (+\($0) min)" } ?? "")",
                        systemImage: check.status == .comfortable ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
                    )
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(color)
                }
            }

            // Clickable horizontal step chips
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(Array(guidance.option.legs.enumerated()), id: \.element.id) { idx, leg in
                        let isCurrent = idx == guidance.currentStepIndex
                        Button {
                            store.selectGuidanceStep(idx)
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: leg.type == .walk ? "figure.walk" : (leg.line?.isMetro == true ? "tram.fill.tunnel" : "bus.fill"))
                                    .font(.caption2)
                                Text(leg.type == .walk ? "Piedi" : (leg.line?.shortName ?? "?"))
                                    .font(.caption2.weight(.bold))
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(isCurrent ? DeviaToTheme.brandAccent : Color.secondary.opacity(0.14), in: Capsule())
                            .foregroundStyle(isCurrent ? DeviaToTheme.brandInk : .primary)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            // Prev / Next navigation controls
            HStack(spacing: 10) {
                Button {
                    store.previousGuidanceStep()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left")
                        Text("Indietro")
                    }
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9)
                    .background(Color.secondary.opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(!guidance.canGoBack)
                .opacity(guidance.canGoBack ? 1 : 0.45)

                Button {
                    store.nextGuidanceStep()
                } label: {
                    HStack(spacing: 4) {
                        Text("Avanti")
                        Image(systemName: "chevron.right")
                    }
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(DeviaToTheme.brandInk)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9)
                    .background(DeviaToTheme.brandAccent, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(!guidance.canGoNext)
                .opacity(guidance.canGoNext ? 1 : 0.45)
            }
        }
        .padding(14)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .shadow(color: .black.opacity(0.18), radius: 14, y: 5)
    }
}
#endif

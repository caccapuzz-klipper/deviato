#if os(iOS)
import DeviaToCore
import SwiftUI

/// Persistent active guidance overlay with iOS 26+ Liquid Glass morphing,
/// clipped card bounds (zero overflow), high-contrast labels, horizontal swipe
/// between steps, and `Termina ✓` on the final step.
struct ActiveGuidanceOverlay: View {
    @Environment(AppStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let guidance: ActiveGuidanceState

    @Namespace private var glassNS
    @Namespace private var chipNS
    @GestureState private var dragTranslation: CGSize = .zero
    @State private var stepFeedbackTrigger = 0

    var body: some View {
        guidanceContainer
            .sensoryFeedback(.impact(flexibility: .soft), trigger: stepFeedbackTrigger)
    }

    @ViewBuilder
    private var guidanceContainer: some View {
        #if compiler(>=6.2)
        if #available(iOS 26, *) {
            GlassEffectContainer(spacing: 16) {
                contentBody
            }
        } else {
            contentBody
        }
        #else
        contentBody
        #endif
    }

    @ViewBuilder
    private var contentBody: some View {
        if guidance.isCollapsed {
            collapsedPill
                .modifier(GlassIdentityModifier(id: "guidance", namespace: glassNS))
        } else {
            expandedCard
                .modifier(GlassIdentityModifier(id: "guidance", namespace: glassNS))
        }
    }

    private var collapsedPill: some View {
        HStack(spacing: 10) {
            LivePulseDot(color: DeviaToTheme.statusLiveGreen, size: 6)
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
                        .foregroundStyle(DeviaToTheme.interactiveTint)
                }
                Text("Tappa \(guidance.currentStepIndex + 1)/\(guidance.option.legs.count) · \(leg.toStop?.cleanName ?? leg.toName)")
                    .font(.caption.weight(.semibold))
                    .contentTransition(.numericText())
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            Image(systemName: "chevron.down.circle.fill")
                .font(.title3)
                .foregroundStyle(DeviaToTheme.interactiveTint)
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 44)
        .deviatoGlassCapsule(interactive: true)
        .offset(y: reduceMotion ? 0 : max(0, dragTranslation.height * 0.35))
        .contentShape(Capsule())
        .onTapGesture {
            withAnimation(reduceMotion ? .none : .snappy(duration: 0.28)) {
                store.toggleGuidanceCollapse()
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityHint("Tocca due volte per espandere la guida passo passo")
        .accessibilityAddTraits(.isButton)
        .gesture(
            DragGesture(minimumDistance: 12)
                .updating($dragTranslation) { value, state, _ in
                    state = value.translation
                }
                .onEnded { value in
                    if value.translation.height > 28 {
                        withAnimation(reduceMotion ? .none : .snappy(duration: 0.28)) {
                            store.toggleGuidanceCollapse()
                        }
                    }
                }
        )
    }

    private var expandedCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                StatusPillView(
                    label: "Tappa \(guidance.currentStepIndex + 1) di \(guidance.option.legs.count)",
                    color: DeviaToTheme.statusLiveGreen,
                    pulse: true
                )
                .contentTransition(.numericText())

                Spacer()

                Button {
                    withAnimation(reduceMotion ? .none : .snappy(duration: 0.28)) {
                        store.toggleGuidanceCollapse()
                    }
                } label: {
                    Image(systemName: "chevron.up")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary.opacity(0.8))
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Minimizza guida")
            }

            if let leg = guidance.currentLeg {
                let fromClean = leg.fromStop?.cleanName ?? leg.fromName
                let toClean = leg.toStop?.cleanName ?? leg.toName

                HStack(alignment: .top, spacing: 12) {
                    if leg.type == .walk {
                        Image(systemName: "figure.walk")
                            .font(.title2.weight(.bold))
                            .foregroundStyle(DeviaToTheme.interactiveTint)
                            .frame(width: 44, height: 44)
                            .background(DeviaToTheme.interactiveTint.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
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
                            let remMeters = guidance.snapshot?.stepIndex == guidance.currentStepIndex
                                ? (guidance.snapshot?.remainingWalkMeters ?? leg.distanceMeters)
                                : leg.distanceMeters
                            let remMins = max(1, Int(ceil(remMeters / (GTTConfig.walkingSpeedMetersPerSecond * 60.0))))
                            Text("Cammina verso \(toClean)")
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(.primary)
                                .lineLimit(2)
                            Text("\(Int(remMeters.rounded())) m · circa \(remMins) min")
                                .font(.caption)
                                .foregroundStyle(.primary.opacity(0.82))
                                .contentTransition(.numericText())
                        } else {
                            let dir = leg.headsign.map { "verso \($0)" } ?? ""
                            Text("\(leg.line?.modeLabel ?? "Linea") \(leg.line?.shortName ?? "") \(dir)")
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(.primary)
                                .lineLimit(2)
                            Text("Sali a \(fromClean)\(leg.fromStop?.code.map { " (Palina \($0))" } ?? "")")
                                .font(.caption)
                                .foregroundStyle(.primary.opacity(0.84))
                                .lineLimit(1)
                            Text(leg.stopCount > 0 ? "Scendi a \(toClean) (\(leg.stopCount) \(leg.stopCount == 1 ? "fermata" : "fermate"))" : "Scendi a \(toClean)")
                                .font(.caption)
                                .foregroundStyle(.primary.opacity(0.84))
                                .lineLimit(1)

                            if guidance.snapshot?.stepIndex == guidance.currentStepIndex,
                               let remStops = guidance.snapshot?.remainingStops {
                                let urgent = remStops <= 1
                                let stopsText: String = {
                                    if remStops <= 1 {
                                        return "Scendi alla prossima fermata!"
                                    }
                                    if let next = guidance.snapshot?.nextStopName {
                                        return "Mancano \(remStops) fermate · Prossima: \(next)"
                                    }
                                    return "Mancano \(remStops) fermate"
                                }()
                                HStack(spacing: 5) {
                                    Image(systemName: urgent ? "bell.badge.fill" : "bus.doubledecker.fill")
                                        .font(.caption2.weight(.bold))
                                    Text(stopsText)
                                        .font(.caption.weight(.bold))
                                        .lineLimit(1)
                                }
                                .foregroundStyle(urgent ? DeviaToTheme.statusTightAmber : DeviaToTheme.statusLiveGreen)
                                .contentTransition(.numericText())
                            } else if let dep = leg.departureTimeLabel {
                                Text(leg.isMetroStatic ? "Orario programmato: \(dep) (Metro)" : "Passaggio: \(dep)\(leg.isRealtime ? " · Live" : " · Programmato")")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(leg.isRealtime ? DeviaToTheme.statusLiveGreen : .primary)
                            }
                        }

                        if guidance.snapshot?.isGPSDegraded == true {
                            Text("Segnale GPS ridotto (es. Metro/galleria): usa Avanti/Indietro se serve")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .id(leg.id)
                .transition(.opacity)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 24)
                        .onEnded { value in
                            guard abs(value.translation.width) > abs(value.translation.height) else { return }
                            let anim: Animation? = reduceMotion ? .none : .snappy(duration: 0.24)
                            if value.translation.width < -48 && guidance.canGoNext {
                                withAnimation(anim) {
                                    store.nextGuidanceStep()
                                    stepFeedbackTrigger += 1
                                }
                            } else if value.translation.width > 48 && guidance.canGoBack {
                                withAnimation(anim) {
                                    store.previousGuidanceStep()
                                    stepFeedbackTrigger += 1
                                }
                            }
                        }
                )

                if let check = leg.transferCheck {
                    let color: Color = switch check.status {
                    case .comfortable: DeviaToTheme.statusLiveGreen
                    case .tight: DeviaToTheme.statusTightAmber
                    case .missed: DeviaToTheme.statusAlertRed
                    case .scheduledOnly: DeviaToTheme.routeOutboundBlue
                    }
                    let text: String = {
                        if leg.isMetroStatic {
                            return "Metro \(leg.line?.shortName ?? "M1") · solo orario programmato (senza GPS live)"
                        }
                        if check.status == .scheduledOnly {
                            return "Coincidenza programmata a \(check.transferStop.cleanName)\(check.departureLabel.map { ": \($0)" } ?? "")"
                        }
                        return "Coincidenza a \(check.transferStop.cleanName): \(check.departureLabel ?? "n/d")\(check.marginMinutes.map { " (+\($0) min)" } ?? "")"
                    }()
                    Label(
                        text,
                        systemImage: check.status == .comfortable ? "checkmark.circle.fill" : (check.status == .scheduledOnly ? "clock" : "exclamationmark.triangle.fill")
                    )
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(color)
                    .lineLimit(2)
                }

                if let rerouteReason = guidance.rerouteReason {
                    HStack(spacing: 8) {
                        Image(systemName: "arrow.triangle.branch")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(DeviaToTheme.statusTightAmber)
                        Text(guidance.pendingRerouteOption != nil ? "\(rerouteReason) · Alternativa pronta" : rerouteReason)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Button("Ricalcola") {
                            store.applyPendingRerouteOrRecompute()
                        }
                        .font(.caption.weight(.bold))
                        .foregroundStyle(DeviaToTheme.brandInk)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(DeviaToTheme.brandAccent, in: Capsule())
                        .buttonStyle(.plain)

                        Button {
                            store.dismissRerouteBanner()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Ignora avviso ricalcolo")
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(DeviaToTheme.statusTightAmber.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
            }

            // Clickable horizontal step chips (44 pt touch target height, free from card DragGesture conflict)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(Array(guidance.option.legs.enumerated()), id: \.element.id) { idx, leg in
                        let isCurrent = idx == guidance.currentStepIndex
                        Button {
                            withAnimation(reduceMotion ? .none : .snappy(duration: 0.24)) {
                                store.selectGuidanceStep(idx)
                                stepFeedbackTrigger += 1
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: leg.type == .walk ? "figure.walk" : (leg.line?.isMetro == true ? "tram.fill.tunnel" : "bus.fill"))
                                    .font(.caption2)
                                Text(leg.type == .walk ? "Piedi" : (leg.line?.shortName ?? "?"))
                                    .font(.caption2.weight(.bold))
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background {
                                if isCurrent {
                                    Capsule()
                                        .fill(DeviaToTheme.brandAccent)
                                        .matchedGeometryEffect(id: "activeChip", in: chipNS)
                                } else {
                                    Capsule()
                                        .fill(Color.secondary.opacity(0.18))
                                }
                            }
                            .foregroundStyle(isCurrent ? DeviaToTheme.brandInk : .primary)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Tappa \(idx + 1): \(leg.type == .walk ? "A piedi" : "Linea \(leg.line?.shortName ?? "")")")
                        .accessibilityAddTraits(isCurrent ? .isSelected : [])
                    }
                }
            }

            // Prev / Next (or "Arrivato · Termina" on the final step!)
            HStack(spacing: 10) {
                Button {
                    withAnimation(reduceMotion ? .none : .snappy(duration: 0.24)) {
                        store.previousGuidanceStep()
                        stepFeedbackTrigger += 1
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left")
                        Text("Indietro")
                    }
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background(Color.secondary.opacity(0.18), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(!guidance.canGoBack)
                .opacity(guidance.canGoBack ? 1 : 0.4)

                if guidance.canGoNext {
                    Button {
                        withAnimation(reduceMotion ? .none : .snappy(duration: 0.24)) {
                            store.nextGuidanceStep()
                            stepFeedbackTrigger += 1
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text("Avanti")
                            Image(systemName: "chevron.right")
                        }
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(DeviaToTheme.brandInk)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(DeviaToTheme.brandAccent, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)
                } else {
                    Button {
                        stepFeedbackTrigger += 1
                        withAnimation(reduceMotion ? .none : .smooth(duration: 0.22)) {
                            store.stopGuidance()
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "checkmark.circle.fill")
                            Text("Arrivato · Termina")
                        }
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(DeviaToTheme.brandInk)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(DeviaToTheme.statusLiveFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }

            // Visual grabber cue for swipe-up collapse
            HStack {
                Spacer()
                Capsule()
                    .fill(Color.secondary.opacity(0.4))
                    .frame(width: 36, height: 4)
                    .accessibilityHidden(true)
                Spacer()
            }
            .padding(.top, 2)
        }
        .padding(14)
        .deviatoGlassCard(cornerRadius: 22)
        .offset(y: reduceMotion ? 0 : min(0, dragTranslation.height * 0.28))
        .simultaneousGesture(
            DragGesture(minimumDistance: 20)
                .updating($dragTranslation) { value, state, _ in
                    if abs(value.translation.height) > abs(value.translation.width) {
                        state = value.translation
                    }
                }
                .onEnded { value in
                    if abs(value.translation.height) > abs(value.translation.width) && value.translation.height < -44 {
                        withAnimation(reduceMotion ? .none : .snappy(duration: 0.24)) {
                            store.toggleGuidanceCollapse()
                        }
                    }
                }
        )
    }
}

private struct GlassIdentityModifier: ViewModifier {
    let id: String
    let namespace: Namespace.ID

    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26, *) {
            content
                .glassEffectID(id, in: namespace)
                .glassEffectTransition(.matchedGeometry)
        } else {
            content
        }
        #else
        content
        #endif
    }
}
#endif

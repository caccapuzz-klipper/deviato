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
        if #available(iOS 26, *) {
            GlassEffectContainer(spacing: 16) {
                contentBody
            }
        } else {
            contentBody
        }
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
                        .foregroundStyle(DeviaToTheme.brandAccent)
                }
                Text("Tappa \(guidance.currentStepIndex + 1)/\(guidance.option.legs.count) · \(leg.toStop?.cleanName ?? leg.toName)")
                    .font(.caption.weight(.semibold))
                    .contentTransition(.numericText())
                    .lineLimit(1)
            }
            Spacer()
            Image(systemName: "chevron.down.circle.fill")
                .font(.title3)
                .foregroundStyle(DeviaToTheme.brandAccent)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .deviatoGlassCapsule(interactive: true)
        .offset(y: max(0, dragTranslation.height * 0.35))
        .contentShape(Capsule())
        .onTapGesture {
            withAnimation(.snappy(duration: 0.28)) {
                store.toggleGuidanceCollapse()
            }
        }
        .gesture(
            DragGesture(minimumDistance: 12)
                .updating($dragTranslation) { value, state, _ in
                    state = value.translation
                }
                .onEnded { value in
                    if value.translation.height > 28 {
                        withAnimation(.snappy(duration: 0.28)) {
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
                    withAnimation(.snappy(duration: 0.28)) {
                        store.toggleGuidanceCollapse()
                    }
                } label: {
                    Image(systemName: "chevron.up")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary.opacity(0.75))
                        .padding(6)
                }
                .accessibilityLabel("Minimizza guida")

                Button("Termina") {
                    withAnimation(.smooth(duration: 0.22)) {
                        store.stopGuidance()
                    }
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(.primary.opacity(0.8))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Color.secondary.opacity(0.22), in: Capsule())
            }

            if let leg = guidance.currentLeg {
                let fromClean = leg.fromStop?.cleanName ?? leg.fromName
                let toClean = leg.toStop?.cleanName ?? leg.toName

                HStack(alignment: .top, spacing: 12) {
                    if leg.type == .walk {
                        Image(systemName: "figure.walk")
                            .font(.title2.weight(.bold))
                            .foregroundStyle(DeviaToTheme.brandAccent)
                            .frame(width: 44, height: 44)
                            .background(DeviaToTheme.brandAccent.opacity(0.18), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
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
                            Text("Cammina verso \(toClean)")
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(.primary)
                                .lineLimit(2)
                            Text("\(Int(leg.distanceMeters.rounded())) m · circa \(leg.durationMinutes) min")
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
                            Text("Scendi a \(toClean) (\(leg.stopCount) \(leg.stopCount == 1 ? "fermata" : "fermate"))")
                                .font(.caption)
                                .foregroundStyle(.primary.opacity(0.84))
                                .lineLimit(1)

                            if let dep = leg.departureTimeLabel {
                                Text(leg.isMetroStatic ? "Orario programmato: \(dep) (Metro)" : "Passaggio: \(dep)\(leg.isRealtime ? " · Live" : " · Programmato")")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(leg.isRealtime ? DeviaToTheme.statusLiveGreen : .primary)
                            }
                        }
                    }
                    Spacer(minLength: 0)
                }
                .id(leg.id)
                .transition(reduceMotion ? .opacity : .opacity)

                if let check = leg.transferCheck {
                    let color: Color = switch check.status {
                    case .comfortable: DeviaToTheme.statusLiveGreen
                    case .tight: DeviaToTheme.statusTightAmber
                    case .missed: DeviaToTheme.statusAlertRed
                    case .scheduledOnly: DeviaToTheme.routeOutboundBlue
                    }
                    let text: String = {
                        if leg.isMetroStatic {
                            return "Metro \(leg.line?.shortName ?? "M1") · solo orario programmato GTFS"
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
            }

            // Clickable horizontal step chips
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(Array(guidance.option.legs.enumerated()), id: \.element.id) { idx, leg in
                        let isCurrent = idx == guidance.currentStepIndex
                        Button {
                            withAnimation(.snappy(duration: 0.24)) {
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
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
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
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            // Prev / Next (or "Termina ✓" on the final step!)
            HStack(spacing: 10) {
                Button {
                    withAnimation(.snappy(duration: 0.24)) {
                        store.previousGuidanceStep()
                        stepFeedbackTrigger += 1
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left")
                        Text("Indietro")
                    }
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9)
                    .background(Color.secondary.opacity(0.18), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(!guidance.canGoBack)
                .opacity(guidance.canGoBack ? 1 : 0.4)

                if guidance.canGoNext {
                    Button {
                        withAnimation(.snappy(duration: 0.24)) {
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
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(DeviaToTheme.brandAccent, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    }
                    .buttonStyle(.plain)
                } else {
                    Button {
                        stepFeedbackTrigger += 1
                        withAnimation(.smooth(duration: 0.22)) {
                            store.stopGuidance()
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "checkmark.circle.fill")
                            Text("Termina")
                        }
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(DeviaToTheme.brandInk)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(DeviaToTheme.statusLiveGreen, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(14)
        .background(Color(.systemBackground).opacity(0.88))
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .deviatoGlassCard(cornerRadius: 22)
        .offset(
            x: dragTranslation.width * 0.22,
            y: min(0, dragTranslation.height * 0.28)
        )
        .gesture(
            DragGesture(minimumDistance: 16)
                .updating($dragTranslation) { value, state, _ in
                    state = value.translation
                }
                .onEnded { value in
                    if abs(value.translation.width) > abs(value.translation.height) {
                        if value.translation.width < -50 && guidance.canGoNext {
                            withAnimation(.snappy(duration: 0.24)) {
                                store.nextGuidanceStep()
                                stepFeedbackTrigger += 1
                            }
                        } else if value.translation.width > 50 && guidance.canGoBack {
                            withAnimation(.snappy(duration: 0.24)) {
                                store.previousGuidanceStep()
                                stepFeedbackTrigger += 1
                            }
                        }
                    } else if value.translation.height < -40 {
                        withAnimation(.snappy(duration: 0.26)) {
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
        if #available(iOS 26, *) {
            content
                .glassEffectID(id, in: namespace)
                .glassEffectTransition(.matchedGeometry)
        } else {
            content
        }
    }
}
#endif

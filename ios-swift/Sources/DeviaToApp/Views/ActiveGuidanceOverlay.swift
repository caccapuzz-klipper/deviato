#if os(iOS)
import DeviaToCore
import SwiftUI

/// Persistent active guidance overlay with iOS 26+ Liquid Glass morphing,
/// horizontal swipe gesture between steps (`‹ Indietro` / `Avanti ›`),
/// vertical swipe to collapse/expand, and haptic feedback.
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
                Text("Tappa \(guidance.currentStepIndex + 1)/\(guidance.option.legs.count) · \(leg.toName)")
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
            withAnimation(.snappy(duration: 0.32)) {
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
                        withAnimation(.snappy(duration: 0.32)) {
                            store.toggleGuidanceCollapse()
                        }
                    }
                }
        )
    }

    private var expandedCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Header row: step counter, collapse, discreet Termina
            HStack {
                StatusPillView(
                    label: "Tappa \(guidance.currentStepIndex + 1) di \(guidance.option.legs.count)",
                    color: DeviaToTheme.statusLiveGreen,
                    pulse: true
                )
                .contentTransition(.numericText())

                Spacer()

                Button {
                    withAnimation(.snappy(duration: 0.32)) {
                        store.toggleGuidanceCollapse()
                    }
                } label: {
                    Image(systemName: "chevron.up")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(6)
                }
                .accessibilityLabel("Minimizza guida")

                Button("Termina") {
                    withAnimation(.smooth(duration: 0.25)) {
                        store.stopGuidance()
                    }
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Color.secondary.opacity(0.16), in: Capsule())
            }

            // Current step details (swipe left/right to navigate steps!)
            if let leg = guidance.currentLeg {
                HStack(alignment: .top, spacing: 12) {
                    if leg.type == .walk {
                        Image(systemName: "figure.walk")
                            .font(.title2.weight(.bold))
                            .foregroundStyle(DeviaToTheme.brandAccent)
                            .frame(width: 44, height: 44)
                            .background(DeviaToTheme.brandAccent.opacity(0.16), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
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
                                .contentTransition(.numericText())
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
                .id(leg.id)
                .transition(reduceMotion ? .opacity : .asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity), removal: .opacity))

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

            // Clickable horizontal step chips with matchedGeometryEffect highlight
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(Array(guidance.option.legs.enumerated()), id: \.element.id) { idx, leg in
                        let isCurrent = idx == guidance.currentStepIndex
                        Button {
                            withAnimation(.snappy(duration: 0.28)) {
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
                                        .fill(Color.secondary.opacity(0.14))
                                }
                            }
                            .foregroundStyle(isCurrent ? DeviaToTheme.brandInk : .primary)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            // Prev / Next navigation controls
            HStack(spacing: 10) {
                Button {
                    withAnimation(.snappy(duration: 0.28)) {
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
                    .background(Color.secondary.opacity(0.14), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(!guidance.canGoBack)
                .opacity(guidance.canGoBack ? 1 : 0.42)

                Button {
                    withAnimation(.snappy(duration: 0.28)) {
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
                .disabled(!guidance.canGoNext)
                .opacity(guidance.canGoNext ? 1 : 0.42)
            }
        }
        .padding(14)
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
                            withAnimation(.snappy(duration: 0.28)) {
                                store.nextGuidanceStep()
                                stepFeedbackTrigger += 1
                            }
                        } else if value.translation.width > 50 && guidance.canGoBack {
                            withAnimation(.snappy(duration: 0.28)) {
                                store.previousGuidanceStep()
                                stepFeedbackTrigger += 1
                            }
                        }
                    } else if value.translation.height < -40 {
                        withAnimation(.snappy(duration: 0.3)) {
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

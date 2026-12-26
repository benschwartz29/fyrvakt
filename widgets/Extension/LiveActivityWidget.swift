import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

// The Lock Screen card and Dynamic Island for every Live Activity. All the drawing (layouts, values,
// icons) lives in SharedWidgets/LiveCards.swift so the app can show the same cards while you build one.

extension LACardModel {
    init(_ ctx: ActivityViewContext<InstinctActivityAttributes>) {
        self.init(kind: ctx.attributes.kind, itemId: ctx.attributes.itemId, createdAt: ctx.attributes.startedAt, state: ctx.state, isStale: ctx.isStale)
    }
}

// MARK: - Lock Screen card

private struct LockScreenCard: View {
    @Environment(\.colorScheme) private var scheme
    let ctx: ActivityViewContext<InstinctActivityAttributes>

    var body: some View {
        let model = LACardModel(ctx)
        let look = LALook(model)
        let style = LAResolved(ctx.state)
        let surface = style.surface(look, scheme)
        LACardContent(model: model, scheme: scheme)
            .activityBackgroundTint(surface.color)
            .activitySystemActionForegroundColor(style.ink ?? (surface.scheme == .dark ? .white : .black))
            .widgetURL(look.url)
    }
}

// MARK: - Widget

struct InstinctLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: InstinctActivityAttributes.self) { ctx in
            LockScreenCard(ctx: ctx)
        } dynamicIsland: { ctx in
            let model = LACardModel(ctx)
            let look = LALook(model)
            let s = ctx.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Group {
                        if model.kind == .compass {
                            LACompassDial(arrow: s.arrow, reference: s.reference, tint: look.islandTint, size: 46, arrived: s.arrived == true)
                        } else if model.layout == .ring {
                            LARing(value: s.progress ?? 0, tint: look.islandTint, size: 44, lineWidth: 5, label: s.valueText ?? s.percent)
                        } else {
                            LABadge(look: look, size: 38)
                        }
                    }
                    .padding(.leading, 2)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if model.kind == .compass {
                        VStack(alignment: .trailing, spacing: 2) {
                            Text(s.arrived == true ? "Here" : s.distance.map(LACompass.distance) ?? "…")
                                .font(.system(size: 22, weight: .semibold)).monospacedDigit().foregroundStyle(look.islandTint)
                                .lineLimit(1).minimumScaleFactor(0.6)
                            if s.arrived != true { LACaption(text: "TO GO") }
                        }
                        .padding(.trailing, 2)
                    } else if look.kind != .ride, model.layout != .ring, LAValue.hasValue(model) {
                        VStack(alignment: .trailing, spacing: 2) {
                            LAValue(model: model, look: look, size: .medium)
                            if let c = LAValue.caption(model, look) { LACaption(text: c) }
                        }
                        .padding(.trailing, 2)
                    }
                }
                DynamicIslandExpandedRegion(.center) {
                    VStack(spacing: 2) {
                        if let k = laKicker(model) {
                            Text(k).font(.system(size: 10, weight: .semibold)).tracking(0.7).foregroundStyle(look.islandTint).lineLimit(1)
                        }
                        Text(s.title).font(.system(size: 16, weight: .semibold)).lineLimit(1)
                        if model.kind == .compass {
                            Text(LACompass.words(s.arrow, reference: s.reference, arrived: s.arrived == true))
                                .font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                        } else if look.kind != .ride, let sub = s.subtitle {
                            Text(sub).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 8) {
                        if model.kind == .compass {
                            HStack {
                                Text(LACompass.referenceNote(s.reference)).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                                Spacer(minLength: 6)
                                if s.arrived != true { LACompassStopButton() }
                            }
                        } else {
                        switch model.layout {
                        case .journey:
                            LAJourney(model: model, look: look, compact: true)
                            if let status = s.status, !status.isEmpty, model.style != "status" {
                                Text(status).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                            }
                        case .steps:
                            LASegments(current: s.step ?? 1, total: s.steps ?? 1, tint: look.islandTint, height: 5)
                            if let now = model.stepLabel {
                                Text(now).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary).lineLimit(1)
                            }
                        case .stats:
                            LATiles(metrics: s.metrics ?? [], compact: true)
                        case .standard, .hero, .ring:
                            if look.isAgent, model.layout == .standard, s.style == "progress" { LABar(value: s.progress ?? 0, tint: look.islandTint, height: 7) }
                        }
                        HStack(alignment: .center) {
                            if look.kind == .ride {
                                Text(s.note ?? "Your agent will update this when you open the app.").font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(2)
                            } else if look.isAgent, let note = s.note {
                                Text(note).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(2)
                            } else if !look.isAgent, let sub = s.subtitle {
                                Text(sub).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer(minLength: 6)
                            if look.kind == .deadline { LADoneButton(id: ctx.attributes.itemId, tint: look.tint) }
                        }
                        }
                    }
                    .padding(.top, 2)
                    .padding(.horizontal, 8)
                }
            } compactLeading: {
                if model.kind == .compass {
                    LACompassArrow(arrow: s.arrow, tint: look.islandTint, arrived: s.arrived == true)
                } else {
                    Image(systemName: look.symbol)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(look.islandTint)
                }
            } compactTrailing: {
                LACompactValue(model: model, look: look)
            } minimal: {
                if model.kind == .compass {
                    LACompassArrow(arrow: s.arrow, tint: look.islandTint, size: 13, arrived: s.arrived == true)
                } else if look.isAgent, model.layout == .ring || (model.layout == .standard && s.style == "progress") {
                    LARing(value: s.progress ?? 0, tint: look.islandTint)
                } else {
                    Image(systemName: look.symbol)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(look.islandTint)
                }
            }
            .widgetURL(look.url)
            .keylineTint(look.islandTint)
        }
    }
}

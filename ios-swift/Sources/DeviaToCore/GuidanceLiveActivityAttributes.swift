#if os(iOS) && canImport(ActivityKit)
import ActivityKit
import Foundation

/// Shared Live Activity model between `DeviaToApp` and `DeviatoWidget` (Lock Screen + Dynamic Island).
public struct DeviatoGuidanceAttributes: ActivityAttributes, Sendable {
    public struct ContentState: Codable, Hashable, Sendable {
        public let stepIndex: Int
        public let totalSteps: Int
        public let progress: Double
        public let lineShortName: String
        public let headline: String
        public let subtitle: String
        public let arrivalTimeLabel: String
        public let isWalk: Bool
        public let legColorHex: String

        public init(
            stepIndex: Int,
            totalSteps: Int,
            progress: Double,
            lineShortName: String,
            headline: String,
            subtitle: String,
            arrivalTimeLabel: String,
            isWalk: Bool,
            legColorHex: String
        ) {
            self.stepIndex = stepIndex
            self.totalSteps = totalSteps
            self.progress = progress
            self.lineShortName = lineShortName
            self.headline = headline
            self.subtitle = subtitle
            self.arrivalTimeLabel = arrivalTimeLabel
            self.isWalk = isWalk
            self.legColorHex = legColorHex
        }
    }

    public let destinationName: String
    public let routeSummary: String

    public init(destinationName: String, routeSummary: String) {
        self.destinationName = destinationName
        self.routeSummary = routeSummary
    }
}
#endif

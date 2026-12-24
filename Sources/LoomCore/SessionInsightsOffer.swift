import LoomKit
import MissionKit

// Whether a session's panel offers the Insights tab is the feed's own answer, read for the one
// session: a daemon that says Insights are off has no tab, and nothing about them. Every other
// state of the feed keeps the tab, since a tab that appeared and disappeared as a read came and
// went would move the panel under the reader. The check is the one every Insights surface uses, so the
// two cannot disagree about whether a daemon serves Insights.

extension InspectorTab.Offer {
    /// The offer a feed's phase makes.
    ///
    /// ## Examples
    ///
    /// ```swift
    /// InspectorTab.Offer(.off)     // .absent
    /// InspectorTab.Offer(.loaded)  // .present
    /// ```
    public init(_ phase: InsightsFeed.Phase) {
        switch phase {
        case .off: self = .absent
        case .loaded, .failed: self = .present
        case .closed, .waiting, .empty, .loading: self = .unknown
        }
    }
}

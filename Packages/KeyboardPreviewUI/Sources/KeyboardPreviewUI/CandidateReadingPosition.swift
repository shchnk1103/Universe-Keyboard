import KeyboardCore
import UIKit

/// A presentation validity token, read from existing publication/lifecycle state. Not selection authority.
public struct CandidateReadingSnapshot: Equatable {
    public let generation: Int
    public let publishedRevision: UInt64
    public let liveRevision: UInt64
    public let publishedOrigin: RimeOutputOrigin?
    public let liveOrigin: RimeOutputOrigin?
    public let rawInput: String?
    public let compactView: ObjectIdentifier?

    public init(
        generation: Int, publishedRevision: UInt64, liveRevision: UInt64, publishedOrigin: RimeOutputOrigin?,
        liveOrigin: RimeOutputOrigin?, rawInput: String?, compactView: ObjectIdentifier?
    ) {
        self.generation = generation
        self.publishedRevision = publishedRevision
        self.liveRevision = liveRevision
        self.publishedOrigin = publishedOrigin
        self.liveOrigin = liveOrigin
        self.rawInput = rawInput
        self.compactView = compactView
    }
}

/// One observed cell, not a second candidate list. Index is used only after snapshot + value validation.
public struct CandidateReadingAnchor {
    public let index: Int
    public let item: CandidateItem
    public let visibleFraction: CGFloat
    public let leadingOffset: CGFloat

    public func isValid(in items: [CandidateItem]) -> Bool {
        items.indices.contains(index) && items[index] == item
    }

    @MainActor
    static public func capture(
        in collection: UICollectionView, items: [CandidateItem], horizontal: Bool, occluded: CGRect = .null
    ) -> CandidateReadingAnchor? {
        guard collection.numberOfItems(inSection: 0) == items.count else { return nil }
        let viewport = collection.bounds
        let attributes = (collection.collectionViewLayout.layoutAttributesForElements(in: viewport) ?? [])
            .filter { $0.representedElementCategory == .cell && items.indices.contains($0.indexPath.item) }
            .sorted { $0.indexPath.item < $1.indexPath.item }
        var fallback: CandidateReadingAnchor?
        var largestExtent: CGFloat = 0
        for attribute in attributes {
            let visible = attribute.frame.intersection(viewport)
            guard !visible.isNull, visible.width > 0, visible.height > 0 else { continue }
            let covered = visible.intersection(occluded)
            // Exclude cells entirely under the fixed action; outside portions still belong to candidates.
            if !covered.isNull && covered.width >= visible.width && covered.height >= visible.height { continue }
            let extent = horizontal ? visible.width : visible.height
            let fullExtent = horizontal ? attribute.frame.width : attribute.frame.height
            let anchor = CandidateReadingAnchor(
                index: attribute.indexPath.item, item: items[attribute.indexPath.item],
                visibleFraction: extent / max(1, fullExtent),
                leadingOffset: horizontal ? attribute.frame.minX - viewport.minX : attribute.frame.minY - viewport.minY)
            let threshold = min(
                fullExtent,
                max(
                    KeyboardDesignTokens.ExpandedCandidates.minimumReadableExtent,
                    fullExtent * KeyboardDesignTokens.ExpandedCandidates.minimumReadableFraction))
            if extent >= threshold { return anchor }
            if extent > largestExtent { fallback = anchor; largestExtent = extent }
        }
        // Degenerate/small viewports: keep the most visible real item, never invent an IndexPath.
        return fallback
    }
}

final public class CandidateReadingPosition {
    public var snapshot: CandidateReadingSnapshot
    public var entryAnchor: CandidateReadingAnchor?
    public var compactOffset: CGPoint
    public var userScrolled = false

    public init(snapshot: CandidateReadingSnapshot, anchor: CandidateReadingAnchor?, compactOffset: CGPoint) {
        self.snapshot = snapshot
        entryAnchor = anchor
        self.compactOffset = compactOffset
    }

    public func reset(to snapshot: CandidateReadingSnapshot) {
        self.snapshot = snapshot
        entryAnchor = nil
        compactOffset = .zero
        userScrolled = false
    }
}

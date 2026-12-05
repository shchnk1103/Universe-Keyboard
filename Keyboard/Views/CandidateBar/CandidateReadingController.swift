import KeyboardCore
import KeyboardPreviewUI
import UIKit

extension KeyboardViewController {
    var currentCandidateReadingSnapshot: CandidateReadingSnapshot {
        CandidateReadingSnapshot(
            generation: candidateSnapshotGeneration, publishedRevision: candidateSnapshotCompositionRevision,
            liveRevision: controller.state.compositionRevision, publishedOrigin: candidateSnapshotOrigin,
            liveOrigin: controller.state.lastRimeOutput?.candidateOrigin, rawInput: candidateSnapshotRawInput,
            compactView: candidateCollectionView.map(ObjectIdentifier.init))
    }

    func restoreCompactReadingPosition(from panel: ExpandedCandidatePanelContainerView) {
        guard let compact = candidateCollectionView else { return }
        // The active vertical scroll is ending with this view; do not leave paging in a dragging state.
        if let expanded = expandedCandidateCollectionView {
            expanded.setContentOffset(expanded.contentOffset, animated: false)
        }
        isCandidateScrollInteracting = false
        // Expanded paging updates only its active view. Rebind the same published list before positioning.
        compact.reloadData()
        compact.layoutIfNeeded()
        guard let position = panel.readingPosition,
            position.snapshot == currentCandidateReadingSnapshot,
            !shouldBlockT9RecoveryPresentation
        else { compact.setContentOffset(.zero, animated: false); return }
        let items = presentedCandidates
        if !position.userScrolled, position.entryAnchor?.isValid(in: items) == true {
            let maxX = max(0, compact.contentSize.width - compact.bounds.width)
            compact.setContentOffset(CGPoint(x: min(maxX, max(0, position.compactOffset.x)), y: 0), animated: false)
            return
        }
        guard position.userScrolled, let expanded = expandedCandidateCollectionView,
            let anchor = CandidateReadingAnchor.capture(
                in: expanded, items: items, horizontal: false, occluded: panel.actionFrame(in: expanded)),
            anchor.isValid(in: items),
            let attributes = compact.layoutAttributesForItem(at: IndexPath(item: anchor.index, section: 0))
        else { compact.setContentOffset(.zero, animated: false); return }
        let maxX = max(0, compact.contentSize.width - compact.bounds.width)
        compact.setContentOffset(CGPoint(x: min(maxX, max(0, attributes.frame.minX)), y: 0), animated: false)
    }
}

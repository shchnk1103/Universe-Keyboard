import KeyboardCore
import KeyboardPreviewUI
import UIKit

extension KeyboardViewController {
    /// Outcome of restoring compact reading position around expand-panel dismiss.
    struct CompactReadingRestoreResult: Equatable {
        /// `reloadData`/`layoutIfNeeded` ran in this call.
        var didReloadSynchronously: Bool
        /// Caller must re-run with `reloadIfNeeded: true` after the dismiss animation.
        var needsDeferredReload: Bool
    }

    var currentCandidateReadingSnapshot: CandidateReadingSnapshot {
        CandidateReadingSnapshot(
            generation: candidateSnapshotGeneration, publishedRevision: candidateSnapshotCompositionRevision,
            liveRevision: controller.state.compositionRevision, publishedOrigin: candidateSnapshotOrigin,
            liveOrigin: controller.state.lastRimeOutput?.candidateOrigin, rawInput: candidateSnapshotRawInput,
            compactView: candidateCollectionView.map(ObjectIdentifier.init))
    }

    /// Restores compact scroll position after the expanded panel closes.
    ///
    /// When `reloadIfNeeded` is false (dismiss-start), never runs synchronous
    /// `reloadData`/`layoutIfNeeded`. If the reading snapshot still matches and the
    /// compact bar already shows the same `presentedCandidates`, only restores
    /// `contentOffset`. Otherwise returns `needsDeferredReload` so the caller can
    /// finish after `animateReveal` completes.
    @discardableResult
    func restoreCompactReadingPosition(
        from panel: ExpandedCandidatePanelContainerView,
        reloadIfNeeded: Bool = true
    ) -> CompactReadingRestoreResult {
        guard let compact = candidateCollectionView else {
            return CompactReadingRestoreResult(didReloadSynchronously: false, needsDeferredReload: false)
        }
        // The active vertical scroll is ending with this view; do not leave paging in a dragging state.
        if let expanded = expandedCandidateCollectionView {
            expanded.setContentOffset(expanded.contentOffset, animated: false)
        }
        isCandidateScrollInteracting = false

        let canSkipReload = canSkipCompactReload(for: panel, compact: compact)
        if !canSkipReload {
            if !reloadIfNeeded {
                return CompactReadingRestoreResult(didReloadSynchronously: false, needsDeferredReload: true)
            }
            // Expanded paging updates only its active view. Rebind the same published list before positioning.
            compact.reloadData()
            compact.layoutIfNeeded()
            applyCompactReadingOffset(from: panel, to: compact)
            return CompactReadingRestoreResult(didReloadSynchronously: true, needsDeferredReload: false)
        }

        applyCompactReadingOffset(from: panel, to: compact)
        return CompactReadingRestoreResult(didReloadSynchronously: false, needsDeferredReload: false)
    }

    private func canSkipCompactReload(
        for panel: ExpandedCandidatePanelContainerView,
        compact: UICollectionView
    ) -> Bool {
        guard let position = panel.readingPosition,
            position.snapshot == currentCandidateReadingSnapshot,
            !shouldBlockT9RecoveryPresentation
        else { return false }
        guard compact.numberOfSections >= 1 else { return false }
        return compact.numberOfItems(inSection: 0) == presentedCandidates.count
    }

    private func applyCompactReadingOffset(
        from panel: ExpandedCandidatePanelContainerView,
        to compact: UICollectionView
    ) {
        guard let position = panel.readingPosition,
            position.snapshot == currentCandidateReadingSnapshot,
            !shouldBlockT9RecoveryPresentation
        else {
            compact.setContentOffset(.zero, animated: false)
            return
        }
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
        else {
            compact.setContentOffset(.zero, animated: false)
            return
        }
        let maxX = max(0, compact.contentSize.width - compact.bounds.width)
        compact.setContentOffset(CGPoint(x: min(maxX, max(0, attributes.frame.minX)), y: 0), animated: false)
    }
}

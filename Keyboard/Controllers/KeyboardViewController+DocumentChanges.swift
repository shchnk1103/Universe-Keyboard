import KeyboardCore
import UIKit

extension KeyboardViewController {
    func synchronizeAfterTextChange() {
        // `UIInputViewController` may deliver `textDidChange` before `viewDidLoad`,
        // especially when the controller supplies a custom `UIInputView`. At that
        // point the KeyboardCore controller does not exist yet. Bootstrap reads the
        // current keyboard type and capitalization context, so this early callback
        // can be safely ignored instead of forcing view loading from an XPC callback.
        guard isViewLoaded, controller != nil else {
            #if DEBUG
                Logger.shared.debug(
                    "textDidChange ignored before keyboard bootstrap",
                    category: .general
                )
            #endif
            return
        }

        let proxy = textDocumentProxy
        let identifier: UUID?
        #if DEBUG
            identifier =
                commitTraceTestForceUnavailable
                ? nil : (commitTraceTestDocumentIdentifier ?? KeyboardReadDocumentIdentifier(proxy))
        #else
            identifier = KeyboardReadDocumentIdentifier(proxy)
        #endif
        synchronizeKeyboardHeightAdjustment(
            before: proxy.documentContextBeforeInput, after: proxy.documentContextAfterInput,
            documentIdentifier: identifier)
        let observation = documentIdentityTracker.observe(identifier)
        observePasteDocumentIdentity(observation)
        // An unavailable sample cannot establish a new baseline or authorize a
        // rebind. Keep the last valid identity for the next host callback.
        guard observation != .unavailable else {
            commitTrace.didChange(sampling: false)
            return
        }
        let documentDidChange = observation == .changed
        if documentDidChange { commitTrace.close(.documentChanged) }
        commitTrace.didChange()
        var effects: KeyboardEffect = []

        if documentDidChange {
            // UIKit already points at the new document. Unbind before clearing
            // composition so the old marked text is never cleared in the new host.
            controller.textClient = nil
            effects.formUnion(controller.abandonCompositionForVisibilityChange())
            // m1: 文档切换无法证明新字段仍是同一地址类字段；丢弃临时快照（fail-safe，
            // 已生效模式不变）。若宿主随后仍回调同类型 addressLike，同类型回调不会重置。
            controller.clearAddressLikeSessionSnapshot()
        }

        // Rebind on each host callback in case UIKit has supplied a new proxy.
        // Rebinding must preserve the same content-free diagnostic gates as Bootstrap.
        controller.textClient = traceClient(
            UITextDocumentProxyAdapter(
                proxy: proxy,
                diagnosticsJournal: diagnosticsJournal,
                diagnosticContext: { [weak self] in
                    self?.wakeDiagnosticContext ?? .disabled
                }
            ))
        controller.documentContextBeforeInput = { [weak self] in
            // ADR 0007: read-only context for spacing decisions. Never logged.
            self?.textDocumentProxy.documentContextBeforeInput
        }
        controller.documentContextAfterInput = { [weak self] in
            // Unified right-neighbor read point for the English candidate
            // autospace contract (arch Minor m1). Read-only; never logged.
            self?.textDocumentProxy.documentContextAfterInput
        }
        effects.formUnion(
            controller.handle(
                .keyboardTypeChanged(KeyboardType.from(uiKeyboardType: proxy.keyboardType))
            ))
        if !documentDidChange, !controller.isPerformingOwnedHostMutation {
            effects.formUnion(controller.noteExternalDocumentChange())
        }
        effects.formUnion(
            controller.applyAutoCapitalization(contextBeforeInput: proxy.documentContextBeforeInput)
        )

        // UIKit may report document changes before the visible keyboard hierarchy is installed.
        guard isKeyboardUIInstalled else { return }

        let preview =
            KeyboardPreviewMarker.parse(
                before: proxy.documentContextBeforeInput, after: proxy.documentContextAfterInput
            )?.mode == .stylePreview
        if preview != isStylePreview {
            isStylePreview = preview
            reloadKeyboard()
        }
        rootStack.isUserInteractionEnabled = !preview

        nextKeyboardButton?.setTitleColor(proxy.keyboardAppearance == .dark ? .white : .black, for: [])
        updateReturnKeyAppearance()

        guard !effects.isEmpty else { return }
        syncUI(with: effects)
    }

    func releaseRecoverableResourcesAfterMemoryWarning() {
        Logger.shared.warning("didReceiveMemoryWarning: releasing caches", category: .general)
        keyTouchDownTimes.removeAll()
        keyPressFeedbackEmittedButtonIDs.removeAll()
        candidateCellSizeCache.removeAll()

        if isCandidateExpanded {
            isCandidateExpanded = false
            dismissExpandedCandidatePanel(animated: false)
        }
    }
}

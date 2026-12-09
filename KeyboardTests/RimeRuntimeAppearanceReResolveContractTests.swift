import XCTest

/// BUG-106 Fix B: appearance must re-resolve pending RIME dirs before activation
/// so a Main App deploy can replace the fake engine without process eviction.
final class RimeRuntimeAppearanceReResolveContractTests: XCTestCase {
    private func sourceFile(_ relativePath: String) throws -> String {
        let testsDirectory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let projectRoot = testsDirectory.deletingLastPathComponent()
        return try String(
            contentsOf: projectRoot.appendingPathComponent(relativePath),
            encoding: .utf8
        )
    }

    private func rangeOfFunction(_ signature: String, in source: String) throws -> Range<String.Index> {
        guard let start = source.range(of: signature)?.lowerBound else {
            throw NSError(
                domain: "RimeRuntimeAppearanceReResolveContractTests",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "missing \(signature)"]
            )
        }
        var depth = 0
        var index = start
        var seenBody = false
        while index < source.endIndex {
            let ch = source[index]
            if ch == "{" {
                depth += 1
                seenBody = true
            } else if ch == "}" {
                depth -= 1
                if seenBody, depth == 0 {
                    return start..<source.index(after: index)
                }
            }
            index = source.index(after: index)
        }
        throw NSError(
            domain: "RimeRuntimeAppearanceReResolveContractTests",
            code: 2,
            userInfo: [NSLocalizedDescriptionKey: "unclosed \(signature)"]
        )
    }

    func testActivatePathReResolvesBeforeGuardingPendingDirectories() throws {
        let source = try sourceFile(
            "Keyboard/Controllers/KeyboardViewController+Bootstrap.swift"
        )
        let activateRange = try rangeOfFunction(
            "func activateRimeRuntimeAfterKeyboardPresentation()",
            in: source
        )
        let body = String(source[activateRange])
        XCTAssertTrue(
            body.contains("reResolveRimeRuntimeAvailabilityIfNeeded()"),
            "appearance activation must re-resolve when pending dirs are still nil"
        )
        let reResolveIndex = body.range(of: "reResolveRimeRuntimeAvailabilityIfNeeded()")!
        let guardIndex = body.range(
            of: "guard !hasActivatedVisibleRimeRuntime, pendingRimeRuntimeDirectories != nil"
        )!
        XCTAssertLessThan(
            reResolveIndex.lowerBound,
            guardIndex.lowerBound,
            "re-resolve must run before the pending-directories activation guard"
        )
    }

    func testReResolveUsesSharedHelperAndNeverCallsInstall() throws {
        let source = try sourceFile(
            "Keyboard/Controllers/KeyboardViewController+Bootstrap.swift"
        )
        let reResolveRange = try rangeOfFunction(
            "private func reResolveRimeRuntimeAvailabilityIfNeeded()",
            in: source
        )
        let body = String(source[reResolveRange])
        XCTAssertTrue(body.contains("RimeRuntimeAppearanceReResolve.resolvePendingDirectories("))
        XCTAssertTrue(body.contains("pendingRimeRuntimeDirectories == nil"))
        XCTAssertTrue(body.contains("hasActivatedVisibleRimeRuntime"))
        XCTAssertFalse(
            body.contains(".install("),
            "Extension re-resolve must never call the builtin installer"
        )
    }
}

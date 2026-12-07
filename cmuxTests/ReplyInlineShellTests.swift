import AppKit
import Combine
import CmuxTerminal
import GhosttyKit
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// `cm-136.1` Scenario 6's wiring, proven by driving a real `GhosttyNSView` in
/// a real window with the world outside it faked (`ReplyInlineEnvironment`).
///
/// Each test fails when its piece of wiring is cut: the release check not
/// calling the decision, the mount, the monitor's install and removal, the
/// sidebar observer, Reply's target. The pure decisions themselves are
/// `ReplyInlineTriggerTests`, `ReplyInlineDismissTests` and friends.
@MainActor
@Suite("Reply inline shell", .serialized)
struct ReplyInlineShellTests {
    /// The fake world: selection facts in, recorded effects out.
    @MainActor
    final class World: ReplyInlinePasteTarget {
        var settingEnabled = true
        var hasSelection = true
        var isAgentPane = true
        var selection = ReplyInlineSelectionGeometry(
            text: "hello world", topLeftX: 100, baselineY: 100, offsetStart: 400, distanceToBottomRight: 20
        )
        var columns = 80
        var pollInterval: TimeInterval = 3600
        /// Where the button sends the passage (`cm-136.7`); a test sets it.
        var destination: ReplyInlineDestination = .prompt

        var monitorsInstalled = 0
        var monitorsRemoved = 0
        var monitorHandler: ((NSEvent) -> NSEvent?)?
        var destinationObservers = 0
        var destinationCancelled = 0
        var destinationOnChange: (() -> Void)?
        var settingObservers = 0
        var settingCancelled = 0
        var settingOnChange: (() -> Void)?
        var pastes: [(events: [TextBoxSubmit.DispatchEvent], panel: UUID)] = []
        /// Requests the fake Reply panel was handed, in order.
        var openedReplies: [(request: TerminalReplyRequest, window: NSWindow, pane: NSView?)] = []
        var replySeq = 0
        var logs: [String] = []
        /// `cm-136.10`: read selection facts and the grid off the real surface (the
        /// production closures), keeping `settingEnabled` and `isAgentPane` fake.
        var readsTheRealSurface = false
        /// `cm-136.10`: a fake `selectSpan` that fails, so the hook's own clear is the one seen.
        var selectSpanFails = false
        var selectSpanCalls = 0
        var clearSelectionCalls = 0
        var spanMetricsCalls = 0
        var mouseCapturedCalls = 0

        nonisolated func send(_ events: [TextBoxSubmit.DispatchEvent], toPanel id: UUID) -> Bool {
            MainActor.assumeIsolated {
                pastes.append((events, id))
                return true
            }
        }

        var environment: ReplyInlineEnvironment {
            ReplyInlineEnvironment(
                settingEnabled: { self.settingEnabled },
                isAgentPane: { _ in self.isAgentPane },
                hasSelection: { surface in
                    self.readsTheRealSurface ? ReplyInlineEnvironment.production.hasSelection(surface) : self.hasSelection
                },
                readSelection: { view, surface in
                    if self.readsTheRealSurface { return ReplyInlineEnvironment.production.readSelection(view, surface) }
                    return self.hasSelection ? self.selection : nil
                },
                grid: { surface in
                    if self.readsTheRealSurface { return ReplyInlineEnvironment.production.grid(surface) }
                    return ReplyInlineGridGeometry(columns: self.columns, cellHeight: 17, paddingTop: 4)
                },
                mouseCaptured: { surface in
                    self.mouseCapturedCalls += 1
                    return self.readsTheRealSurface ? ReplyInlineEnvironment.production.mouseCaptured(surface) : false
                },
                spanMetrics: { surface in
                    self.spanMetricsCalls += 1
                    return self.readsTheRealSurface ? ReplyInlineEnvironment.production.spanMetrics(surface) : nil
                },
                selectSpan: { surface, start, end in
                    self.selectSpanCalls += 1
                    if self.selectSpanFails { return false }
                    return self.readsTheRealSurface
                        ? ReplyInlineEnvironment.production.selectSpan(surface, start, end)
                        : false
                },
                clearSelection: { surface in
                    self.clearSelectionCalls += 1
                    if self.readsTheRealSurface { ReplyInlineEnvironment.production.clearSelection(surface) }
                },
                destination: { _, _ in self.destination },
                observeDestination: { _, _, onChange in
                    self.destinationObservers += 1
                    self.destinationOnChange = onChange
                    return AnyCancellable { self.destinationCancelled += 1 }
                },
                observeSetting: { onChange in
                    self.settingObservers += 1
                    self.settingOnChange = onChange
                    return AnyCancellable { self.settingCancelled += 1 }
                },
                installMonitor: { handler in
                    self.monitorsInstalled += 1
                    self.monitorHandler = handler
                    return NSObject()
                },
                removeMonitor: { _ in
                    self.monitorsRemoved += 1
                    self.monitorHandler = nil
                },
                pasteTarget: self,
                openReply: { request, window, pane in
                    self.openedReplies.append((request, window, pane))
                },
                nextReplySeq: {
                    self.replySeq += 1
                    return self.replySeq
                },
                log: { self.logs.append($0) },
                selectionPollInterval: self.pollInterval
            )
        }
    }

    struct Rig {
        let surface: TerminalSurface
        let hosted: GhosttySurfaceScrollView
        let window: NSWindow
        let terminal: GhosttyNSView
        let world: World
        var controller: ReplyInlineToolbarController { hosted.replyInline }
    }

    private func makeRig(width: CGFloat = 360, height: CGFloat = 240, installWorld: Bool = true) async throws -> Rig {
        let surface = TerminalSurface(
            tabId: UUID(),
            context: GHOSTTY_SURFACE_CONTEXT_SPLIT,
            configTemplate: nil,
            workingDirectory: nil,
            ioMode: .manualMirror,
            manualInputHandler: { _ in }
        )
        await Self.startAndWaitForLiveSurface(surface)
        let native = try #require(surface.surface)
        // Claude Code captures the mouse; that is also what lets a press reach the
        // terminal in a pane that wasn't focused (the policy forwards a captured click).
        let sequence = "\u{1B}[?1000h\u{1B}[?1006h"
        sequence.withCString { ghostty_surface_process_output(native, $0, UInt(sequence.utf8.count)) }
        let hosted = surface.hostedView
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: width, height: height),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        let content = try #require(window.contentView)
        hosted.frame = content.bounds
        hosted.autoresizingMask = [.width, .height]
        content.addSubview(hosted)
        window.makeKeyAndOrderFront(nil)
        window.displayIfNeeded()
        content.layoutSubtreeIfNeeded()
        hosted.layoutSubtreeIfNeeded()

        let world = World()
        // The fake world goes on the pane, so a release can show before the controller exists.
        hosted.replyInlineEnvironmentForNewController = world.environment
        // A test of the very first statement of the hook must not make the pane's controller.
        if installWorld { hosted.replyInline.environment = world.environment }
        return Rig(surface: surface, hosted: hosted, window: window, terminal: hosted.surfaceView, world: world)
    }

    private static func startAndWaitForLiveSurface(_ surface: TerminalSurface) async {
        guard !surface.hasLiveSurface else { return }
        let previous = surface.onRuntimeReady
        defer { surface.onRuntimeReady = previous }
        let readiness = AsyncStream<Void> { continuation in
            surface.onRuntimeReady = {
                previous?()
                continuation.yield()
                continuation.finish()
            }
        }
        surface.requestInputDemandSurfaceStartIfNeeded()
        for await _ in readiness { break }
    }

    private func finish(_ rig: Rig) {
        rig.hosted.replyInline.hide(reason: .pane)
        // Detach the pane before freeing its surface, so no layer display
        // reaches a renderer that is already gone.
        rig.hosted.removeFromSuperview()
        rig.window.orderOut(nil)
        rig.surface.releaseSurfaceForTesting()
    }

    private func mouse(
        _ type: NSEvent.EventType, at point: NSPoint, window: NSWindow,
        flags: NSEvent.ModifierFlags = [], clickCount: Int = 1
    ) -> NSEvent {
        guard let event = NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: flags,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 0, clickCount: clickCount, pressure: 1.0
        ) else { preconditionFailure("Failed to create \(type) event") }
        return event
    }

    private func key(window: NSWindow) -> NSEvent {
        guard let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, characters: "a", charactersIgnoringModifiers: "a", isARepeat: false, keyCode: 0
        ) else { preconditionFailure("Failed to create key event") }
        return event
    }

    /// Press and release in the terminal, the way a double-click selects a word.
    private func release(
        _ rig: Rig, clickCount: Int = 2, press: NSEvent.ModifierFlags = [], release: NSEvent.ModifierFlags = []
    ) {
        let point = rig.terminal.convert(NSPoint(x: 24, y: 24), to: nil)
        rig.terminal.mouseDown(with: mouse(.leftMouseDown, at: point, window: rig.window, flags: press, clickCount: clickCount))
        rig.terminal.mouseUp(with: mouse(.leftMouseUp, at: point, window: rig.window, flags: release, clickCount: clickCount))
    }

    private func click(_ toolbar: ReplyInlineToolbarView, window: NSWindow) {
        let point = toolbar.convert(NSPoint(x: toolbar.bounds.midX, y: toolbar.bounds.midY), to: nil)
        toolbar.mouseDown(with: mouse(.leftMouseDown, at: point, window: window))
        toolbar.mouseUp(with: mouse(.leftMouseUp, at: point, window: window))
    }

    // MARK: the release check calls the decision, and the mount follows

    @Test("A double-click in an agent pane mounts the toolbar inside the pane")
    func releaseMountsTheToolbar() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        release(rig)
        let shown = try #require(rig.controller.shown)
        #expect(shown.view.superview === rig.hosted)
        #expect(rig.hosted.bounds.contains(shown.view.frame), "toolbar must be held inside the pane")
        #expect(rig.world.logs.contains { $0.hasPrefix("shown ") })
    }

    @Test("The passage carries the pane's own id and the text taken at release")
    func passageCarriesThePaneAndTheText() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        release(rig)
        let shown = try #require(rig.controller.shown)
        #expect(shown.passage.sourcePanelID == rig.surface.id)
        #expect(shown.passage.rawText == "hello world")
        #expect(shown.passage.wrapColumns == 80)
    }

    @Test("A ⇧-click that extends the selection mounts it; the press's flags reach the decision")
    func shiftClickMounts() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        release(rig, clickCount: 1, press: [.shift], release: [.shift])
        #expect(rig.controller.shown != nil)
    }

    @Test("A drag mounts it")
    func dragMounts() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        let down = rig.terminal.convert(NSPoint(x: 24, y: 24), to: nil)
        let up = rig.terminal.convert(NSPoint(x: 120, y: 24), to: nil)
        rig.terminal.mouseDown(with: mouse(.leftMouseDown, at: down, window: rig.window, flags: [.shift]))
        rig.terminal.mouseDragged(with: mouse(.leftMouseDragged, at: up, window: rig.window, flags: [.shift]))
        rig.terminal.mouseUp(with: mouse(.leftMouseUp, at: up, window: rig.window, flags: [.shift]))
        #expect(rig.controller.shown != nil)
    }

    @Test("A drag with no ⇧ mounts it: the drag itself reaches the decision")
    func plainDragMounts() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        let down = rig.terminal.convert(NSPoint(x: 24, y: 24), to: nil)
        let up = rig.terminal.convert(NSPoint(x: 120, y: 24), to: nil)
        rig.terminal.mouseDown(with: mouse(.leftMouseDown, at: down, window: rig.window))
        rig.terminal.mouseDragged(with: mouse(.leftMouseDragged, at: up, window: rig.window))
        rig.terminal.mouseUp(with: mouse(.leftMouseUp, at: up, window: rig.window))
        #expect(rig.controller.shown != nil)
    }

    @Test("A single click that changes nothing mounts nothing")
    func plainClickMountsNothing() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        release(rig, clickCount: 1)
        #expect(rig.controller.shown == nil)
        #expect(rig.world.monitorsInstalled == 0)
    }

    @Test("A release with ⌘⇧ held is #cm-89's: no toolbar")
    func commandShiftMountsNothing() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        release(rig, press: [.command, .shift], release: [.command, .shift])
        #expect(rig.controller.shown == nil)
    }

    @Test("A release with ⌘⇧ held does not even make the pane's Reply controller")
    func commandShiftTouchesNothing() async throws {
        let rig = try await makeRig(installWorld: false)
        defer { finish(rig) }
        #expect(rig.hosted.replyInlineIfCreated == nil)
        release(rig, press: [.command, .shift], release: [.command, .shift])
        #expect(rig.hosted.replyInlineIfCreated == nil)
    }

    @Test("A plain release that shows makes the pane's controller (the control for the test above)")
    func releaseThatShowsMakesTheController() async throws {
        let rig = try await makeRig(installWorld: false)
        defer { finish(rig) }
        release(rig)
        #expect(rig.controller.shown != nil)
        #expect(rig.hosted.replyInlineIfCreated != nil)
    }

    @Test("A plain release with no selection makes no controller")
    func plainReleaseWithoutSelectionMakesNoController() async throws {
        let rig = try await makeRig(installWorld: false)
        defer { finish(rig) }
        rig.world.hasSelection = false
        release(rig)
        #expect(rig.hosted.replyInlineIfCreated == nil)
    }

    @Test("A pane with no live agent mounts nothing, and says why")
    func notAnAgentPane() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        rig.world.isAgentPane = false
        release(rig)
        #expect(rig.controller.shown == nil)
        #expect(rig.world.logs.contains { $0.hasPrefix("ignore reason=notAgentPane") })
    }

    @Test("No selection mounts nothing")
    func noSelection() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        rig.world.hasSelection = false
        release(rig)
        #expect(rig.controller.shown == nil)
    }

    @Test("A pane narrower than the toolbar mounts nothing")
    func narrowPane() async throws {
        let rig = try await makeRig(width: 50)
        defer { finish(rig) }
        // cmux-rbf: changed on purpose (#cm-142.1): upstream's password-input badge (#14867) keeps its label in required
        // constraints about 142 pt wide, even while hidden, and the pane's autoresizing constraints pass that minimum to
        // the window, so a 50-pt window opens at 142. Take the hidden badge out and shrink the window again; the subject
        // here is the Reply toolbar's rule on the pane's real width.
        rig.hosted.passwordInputIndicatorView.removeFromSuperview()
        rig.window.setContentSize(NSSize(width: 50, height: 240))
        rig.window.contentView?.layoutSubtreeIfNeeded()
        rig.hosted.layoutSubtreeIfNeeded()
        // cmux-rbf (#cm-142.1): name the fixture when the pane did not stay narrow (the merge's u11 red showed a toolbar).
        try #require(
            rig.hosted.sessionContentFrame.width < ReplyInlinePlacement.toolbarSize.width,
            "fixture: the pane is \(rig.hosted.sessionContentFrame.width) pt wide (window content \(rig.window.contentView?.bounds.width ?? -1)), not narrower than the toolbar"
        )
        release(rig)
        #expect(rig.controller.shown == nil)
        #expect(rig.world.monitorsInstalled == 0)
        #expect(rig.world.clearSelectionCalls == 0, "the user's own selection stays (cm-136.10)")
    }

    @Test("A second selection replaces the first: one toolbar, one monitor")
    func secondSelectionReplaces() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        release(rig)
        release(rig)
        let toolbars = rig.hosted.subviews.compactMap { $0 as? ReplyInlineToolbarView }
        #expect(toolbars.count == 1)
        #expect(rig.world.monitorsInstalled - rig.world.monitorsRemoved == 1)
        // The controller's own defence: a show over a showing toolbar hides it as `.newSelection`.
        #expect(rig.world.logs.contains("dismissed reason=newSelection"))
    }

    // MARK: Reply

    @Test("Reply pastes the quote and a newline into the source pane, once, and goes")
    func replyPastesIntoTheSourcePane() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        release(rig)
        let toolbar = try #require(rig.controller.shown?.view)
        click(toolbar, window: rig.window)
        #expect(rig.world.pastes.count == 1)
        #expect(rig.world.pastes.first?.panel == rig.surface.id)
        #expect(rig.world.pastes.first?.events == [.pasteText("> \"hello world\"\n")])
        #expect(rig.controller.shown == nil)
        #expect(toolbar.superview == nil)
        #expect(rig.world.logs.contains { $0.hasPrefix("reply ") && $0.contains("source=terminal") && $0.contains("fence=0") })
    }

    // Reads the system pasteboard: another app copying during the run can fail this test.
    @Test("Reply never writes the pasteboard (Q8)")
    func replyLeavesThePasteboardAlone() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        release(rig)
        let toolbar = try #require(rig.controller.shown?.view)
        let before = NSPasteboard.general.changeCount
        click(toolbar, window: rig.window)
        #expect(rig.world.pastes.count == 1, "the click did reply")
        #expect(NSPasteboard.general.changeCount == before)
    }

    @Test("If the agent has gone by the click, Reply pastes nothing and says why")
    func agentGoneAtClick() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        release(rig)
        let toolbar = try #require(rig.controller.shown?.view)
        rig.world.isAgentPane = false
        click(toolbar, window: rig.window)
        #expect(rig.world.pastes.isEmpty)
        #expect(rig.controller.shown == nil)
        #expect(rig.world.logs.contains("dismissed reason=agentGone"))
        #expect(!rig.world.logs.contains { $0.hasPrefix("reply ") })
    }

    @Test("Reply sends the text taken at release, whatever the screen shows by the click")
    func replyUsesTheTextFromRelease() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        release(rig)
        rig.world.selection = ReplyInlineSelectionGeometry(
            text: "something the agent just wrote", topLeftX: 100, baselineY: 100, offsetStart: 400, distanceToBottomRight: 20
        )
        let toolbar = try #require(rig.controller.shown?.view)
        click(toolbar, window: rig.window)
        #expect(rig.world.pastes.first?.events == [.pasteText("> \"hello world\"\n")])
    }

    @Test("A passage with line breaks is cleaned, then fenced")
    func replyFencesLineBreaks() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        rig.world.selection = ReplyInlineSelectionGeometry(
            text: "⏺ first line\n\n  second paragraph", topLeftX: 100, baselineY: 100, offsetStart: 400, distanceToBottomRight: 40
        )
        release(rig)
        let toolbar = try #require(rig.controller.shown?.view)
        click(toolbar, window: rig.window)
        #expect(rig.world.pastes.first?.events == [.pasteText("```\nfirst line\n\nsecond paragraph\n```\n")])
        #expect(rig.world.logs.contains { $0.hasPrefix("reply ") && $0.contains("fence=1") })
    }

    @Test("A selection that is only a marker glyph pastes nothing")
    func markerOnlyPastesNothing() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        rig.world.selection = ReplyInlineSelectionGeometry(
            text: "⏺ ", topLeftX: 100, baselineY: 100, offsetStart: 400, distanceToBottomRight: 2
        )
        release(rig)
        let toolbar = try #require(rig.controller.shown?.view)
        click(toolbar, window: rig.window)
        #expect(rig.world.pastes.isEmpty)
        #expect(rig.controller.shown == nil)
    }

    @Test("Releasing the press outside the button cancels it")
    func pressReleasedOutsideCancels() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        release(rig)
        let toolbar = try #require(rig.controller.shown?.view)
        let inside = toolbar.convert(NSPoint(x: toolbar.bounds.midX, y: toolbar.bounds.midY), to: nil)
        let outside = toolbar.convert(NSPoint(x: -40, y: -40), to: nil)
        toolbar.mouseDown(with: mouse(.leftMouseDown, at: inside, window: rig.window))
        toolbar.mouseDragged(with: mouse(.leftMouseDragged, at: outside, window: rig.window))
        toolbar.mouseUp(with: mouse(.leftMouseUp, at: outside, window: rig.window))
        #expect(rig.world.pastes.isEmpty)
        #expect(rig.controller.shown != nil)
    }

    @Test("A press that ends outside the button, with no drag in between, does not reply")
    func pressEndingOutsideWithoutDragCancels() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        release(rig)
        let toolbar = try #require(rig.controller.shown?.view)
        let inside = toolbar.convert(NSPoint(x: toolbar.bounds.midX, y: toolbar.bounds.midY), to: nil)
        let outside = toolbar.convert(NSPoint(x: -40, y: -40), to: nil)
        toolbar.mouseDown(with: mouse(.leftMouseDown, at: inside, window: rig.window))
        toolbar.mouseUp(with: mouse(.leftMouseUp, at: outside, window: rig.window))
        #expect(rig.world.pastes.isEmpty)
        #expect(rig.controller.shown != nil)
    }

    @Test("Clicking Reply leaves the keyboard with the terminal")
    func keyboardStaysInTheTerminal() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        _ = rig.window.makeFirstResponder(rig.terminal)
        release(rig)
        let toolbar = try #require(rig.controller.shown?.view)
        #expect(!toolbar.acceptsFirstResponder)
        click(toolbar, window: rig.window)
        #expect(rig.window.firstResponder === rig.terminal)
    }

    @Test("The toolbar is a labelled button")
    func toolbarIsALabelledButton() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        release(rig)
        let toolbar = try #require(rig.controller.shown?.view)
        #expect(toolbar.accessibilityRole() == .button)
        #expect(!(toolbar.accessibilityLabel() ?? "").isEmpty)
        #expect(toolbar.accessibilityTitle() == "Reply")
    }

    // MARK: dismissal: the monitor, the observers, and "only while shown"

    @Test("The monitor, the destination observer and the compare exist only while shown")
    func watchingOnlyWhileShown() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        #expect(!rig.controller.isWatching)
        #expect(rig.world.monitorsInstalled == 0)
        release(rig)
        #expect(rig.controller.isWatching)
        #expect(rig.world.monitorsInstalled == 1 && rig.world.destinationObservers == 1)
        let timer = try #require(rig.controller.selectionTimerForTesting)
        #expect(timer.isValid)
        rig.controller.hide(reason: .click)
        #expect(!rig.controller.isWatching)
        #expect(rig.world.monitorsRemoved == 1 && rig.world.destinationCancelled == 1)
        #expect(!timer.isValid, "the selection compare's timer must not outlive the toolbar")
    }

    @Test("A key anywhere in the window hides it, and the key still goes on")
    func keyHides() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        release(rig)
        let event = key(window: rig.window)
        let handler = try #require(rig.world.monitorHandler)
        #expect(handler(event) === event)
        #expect(rig.controller.shown == nil)
        #expect(rig.world.logs.contains("dismissed reason=key"))
        #expect(rig.world.monitorsRemoved == 1)
    }

    @Test("A click elsewhere hides it; a click on the toolbar does not")
    func clickElsewhereHides() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        release(rig)
        let toolbar = try #require(rig.controller.shown?.view)
        let handler = try #require(rig.world.monitorHandler)

        let onToolbar = toolbar.convert(NSPoint(x: toolbar.bounds.midX, y: toolbar.bounds.midY), to: nil)
        _ = handler(mouse(.leftMouseDown, at: onToolbar, window: rig.window))
        #expect(rig.controller.shown != nil, "a press on the toolbar is Reply, not a dismissal")

        let elsewhere = NSPoint(x: 5, y: 5)
        _ = handler(mouse(.leftMouseDown, at: elsewhere, window: rig.window))
        #expect(rig.controller.shown == nil)
        #expect(rig.world.logs.contains("dismissed reason=click"))
    }

    @Test("Another window's events do not hide it")
    func otherWindowEventsAreIgnored() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        let other = NSWindow(
            contentRect: NSRect(x: 400, y: 400, width: 200, height: 200),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        other.orderFront(nil)
        defer { other.orderOut(nil) }
        release(rig)
        let handler = try #require(rig.world.monitorHandler)
        _ = handler(key(window: other))
        _ = handler(mouse(.leftMouseDown, at: NSPoint(x: 5, y: 5), window: other))
        #expect(rig.controller.shown != nil)
    }

    @Test("A destination change that flips the label hides it; one that doesn't, leaves it")
    func destinationObserver() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        release(rig)
        let onChange = try #require(rig.world.destinationOnChange)
        onChange()
        #expect(rig.controller.shown != nil, "width or focus changes leave the answer as it was")
        rig.world.destination = .replyPanel
        onChange()
        #expect(rig.controller.shown == nil)
        #expect(rig.world.logs.contains("dismissed reason=destination"))
        #expect(rig.world.pastes.isEmpty)
    }

    @Test("Once hidden, a destination change or a new selection text records nothing more")
    func nothingHappensAfterHide() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        release(rig)
        let onChange = try #require(rig.world.destinationOnChange)
        rig.controller.hide(reason: .click)
        let logsAfterHide = rig.world.logs
        rig.world.destination = .replyPanel
        onChange()
        rig.world.selection = ReplyInlineSelectionGeometry(
            text: "different words", topLeftX: 100, baselineY: 100, offsetStart: 400, distanceToBottomRight: 20
        )
        rig.controller.checkSelection()
        #expect(rig.world.logs == logsAfterHide, "no second dismiss, no check, no log line")
        #expect(rig.controller.shown == nil)
    }

    @Test("A toolbar shown with Add to reply stays until that answer flips")
    func destinationAlreadyReplyPanel() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        rig.world.destination = .replyPanel
        release(rig)
        let onChange = try #require(rig.world.destinationOnChange)
        onChange()
        #expect(rig.controller.shown != nil, "the label was read with the destination Reply panel; nothing changed")
        rig.world.destination = .prompt
        onChange()
        #expect(rig.controller.shown == nil)
        #expect(rig.world.logs.contains("dismissed reason=destination"))
    }

    @Test("The selection compare hides it when the selection is cleared, moved or changed")
    func selectionCompare() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }

        release(rig)
        rig.controller.checkSelection()
        #expect(rig.controller.shown != nil, "an unchanged selection keeps it")

        rig.world.hasSelection = false
        rig.controller.checkSelection()
        #expect(rig.controller.shown == nil, "cleared")

        rig.world.hasSelection = true
        release(rig)
        rig.world.selection = ReplyInlineSelectionGeometry(
            text: "hello world", topLeftX: 100, baselineY: 100, offsetStart: 500, distanceToBottomRight: 20
        )
        rig.controller.checkSelection()
        #expect(rig.controller.shown == nil, "moved")
        #expect(rig.world.logs.filter { $0 == "dismissed reason=selectionChanged" }.count == 2)
    }

    @Test("The text changing under a selection that stays on the same cells hides it (Q4, measured 2026-11-09)")
    func sameCellsNewTextHides() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        release(rig)
        rig.world.selection = ReplyInlineSelectionGeometry(
            text: "the agent redrew this row", topLeftX: 100, baselineY: 100, offsetStart: 400, distanceToBottomRight: 20
        )
        rig.controller.checkSelection()
        #expect(rig.controller.shown == nil)
        #expect(rig.world.logs.contains("dismissed reason=selectionChanged"))
    }

    @Test("The compare runs on its own timer while shown, with no event to prompt it")
    func timerRunsTheCompare() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        rig.world.pollInterval = 0.02
        rig.hosted.replyInline.environment = rig.world.environment
        release(rig)
        rig.world.selection = ReplyInlineSelectionGeometry(
            text: "the agent redrew this row", topLeftX: 100, baselineY: 100, offsetStart: 400, distanceToBottomRight: 20
        )
        // A bounded wait: up to 100 × 20 ms for the timer to hide the toolbar.
        var waits = 0
        while rig.controller.shown != nil, waits < 100 {
            try await Task.sleep(for: .milliseconds(20))
            waits += 1
        }
        #expect(rig.controller.shown == nil)
        #expect(rig.world.logs.contains("dismissed reason=selectionChanged"))
    }

    @Test("The pane leaving its window hides it")
    func paneLeavingHides() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        release(rig)
        #expect(rig.controller.shown != nil)
        rig.hosted.removeFromSuperview()
        #expect(rig.controller.shown == nil)
        #expect(rig.world.logs.contains("dismissed reason=pane"))
        #expect(rig.world.monitorsRemoved == 1)
    }

    // MARK: the setting: off takes a showing toolbar away, and is watched only while one shows

    @Test("Turning the setting off while the toolbar shows dismisses it")
    func settingOffWhileShownDismisses() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        release(rig)
        #expect(rig.controller.shown != nil)
        rig.world.settingEnabled = false
        let onChange = try #require(rig.world.settingOnChange)
        onChange()
        #expect(rig.controller.shown == nil)
        #expect(rig.world.logs.contains("dismissed reason=setting"))
    }

    @Test("The setting still on, with the toolbar showing, keeps it")
    func settingStillOnKeepsTheToolbar() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        release(rig)
        let onChange = try #require(rig.world.settingOnChange)
        onChange()
        #expect(rig.controller.shown != nil)
        #expect(!rig.world.logs.contains { $0.hasPrefix("dismissed") })
    }

    @Test("The setting observer exists only while a toolbar shows")
    func settingObserverOnlyWhileShown() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        #expect(rig.world.settingObservers == 0)
        release(rig)
        #expect(rig.world.settingObservers == 1)
        rig.controller.hide(reason: .click)
        #expect(rig.world.settingCancelled == 1)
    }

    @Test("Setting off, a release mounts nothing; setting back on, the next release mounts it")
    func settingOffThenOnShowsAgain() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        // A regression guard for the gate, which predates round 2: it was green before the
        // production read and the observer existed. Its red does not count.
        rig.world.settingEnabled = false
        release(rig)
        #expect(rig.controller.shown == nil)
        #expect(rig.hosted.subviews.allSatisfy { !($0 is ReplyInlineToolbarView) }, "no toolbar mounted in the pane")
        rig.world.settingEnabled = true
        release(rig)
        #expect(rig.controller.shown != nil)
        #expect(rig.hosted.subviews.contains { $0 is ReplyInlineToolbarView }, "the next release mounts it")
    }

    // MARK: Add to reply (cm-136.7): the label, the click, and the destination

    @Test("With the panel on this agent's newest reply, the button reads Add to reply")
    func addToReplyLabelWhenPanelOnThisAgent() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        rig.world.destination = .replyPanel
        release(rig)
        let toolbar = try #require(rig.controller.shown?.view)
        #expect(toolbar.accessibilityTitle() == "Add to reply")
        #expect(toolbar.accessibilityLabel() == "Add the selected text to the reply in the Reply panel")
    }

    @Test("Otherwise the button reads Reply")
    func replyLabelOtherwise() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        release(rig)
        let toolbar = try #require(rig.controller.shown?.view)
        #expect(toolbar.accessibilityTitle() == "Reply")
        #expect(toolbar.accessibilityLabel() == "Reply to the selected text")
    }

    /// The wiring rule: this test must fail when the `openReply` call in
    /// `replyClicked` is cut, which is what the cut proof checks.
    @Test("Add to reply hands the cleaned passage to the panel once, as an add, and pastes nothing")
    func addClickOpensReplyWithAddIntent() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        rig.world.destination = .replyPanel
        rig.world.selection = ReplyInlineSelectionGeometry(
            text: "⏺ first line\n\n  second paragraph", topLeftX: 100, baselineY: 100, offsetStart: 400, distanceToBottomRight: 40
        )
        release(rig)
        let toolbar = try #require(rig.controller.shown?.view)
        click(toolbar, window: rig.window)
        #expect(rig.world.openedReplies.count == 1)
        let opened = try #require(rig.world.openedReplies.first)
        #expect(opened.request == TerminalReplyRequest(
            seq: 1, text: "first line\n\nsecond paragraph", isMultiRow: true, sourcePanelID: rig.surface.id, intent: .add
        ))
        #expect(opened.window === rig.window)
        // The view handed over is the one the keyboard comes off: the terminal
        // the user selected in sits inside it (`TerminalReplyOpener.holdsKeyboard`).
        #expect(TerminalReplyOpener.holdsKeyboard(rig.terminal, pane: opened.pane))
        #expect(rig.world.pastes.isEmpty)
        #expect(rig.controller.shown == nil)
    }

    @Test("Add to reply sends nothing when the destination changed before the click")
    func addClickSendsNothingWhenDestinationChanged() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        rig.world.destination = .replyPanel
        release(rig)
        let toolbar = try #require(rig.controller.shown?.view)
        // The change lands without its observer firing, so the click must re-read it.
        rig.world.destination = .prompt
        click(toolbar, window: rig.window)
        #expect(rig.world.openedReplies.isEmpty)
        #expect(rig.world.pastes.isEmpty)
        #expect(rig.world.logs.contains("dismissed reason=destination"))
        #expect(rig.controller.shown == nil)
    }

    @Test("Reply, with the destination on the prompt, pastes as it always did and opens no panel")
    func replyClickUnchangedForPrompt() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        release(rig)
        let toolbar = try #require(rig.controller.shown?.view)
        click(toolbar, window: rig.window)
        #expect(rig.world.pastes.count == 1)
        #expect(rig.world.openedReplies.isEmpty)
    }

    @Test("A destination change while shown takes the toolbar away, in both directions")
    func destinationChangeWhileShownDismisses() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        release(rig)
        let onChange = try #require(rig.world.destinationOnChange)
        rig.world.destination = .replyPanel
        onChange()
        #expect(rig.controller.shown == nil)
        #expect(rig.world.logs.contains("dismissed reason=destination"))

        // Back the other way: shown on Add to reply, then the destination goes to the prompt.
        rig.world.destination = .replyPanel
        release(rig)
        let changedBack = try #require(rig.world.destinationOnChange)
        #expect(rig.controller.shown != nil)
        rig.world.destination = .prompt
        changedBack()
        #expect(rig.controller.shown == nil)
        #expect(rig.world.logs.contains("dismissed reason=destination"))
    }

    // MARK: `⇧` joins a drag (cm-136.10, Scenario 46)

    /// The alternate screen with the mouse captured, as Claude Code's full-screen mode runs, and
    /// three known lines on viewport rows 1 to 3. Row 1's column 6 is the `b` of `bravo`; row 2's
    /// column 4 is the `a` of `delta`. `captureMouse: false` gives the mouse back to Ghostty,
    /// undoing the capture `makeRig` turns on.
    private func enterFullScreenWithText(_ rig: Rig, captureMouse: Bool = true) throws -> ghostty_surface_t {
        let native = try #require(rig.surface.surface)
        let sequence = "\u{1B}[?1049h"
            + (captureMouse ? "\u{1B}[?1002h\u{1B}[?1006h" : "\u{1B}[?1000l\u{1B}[?1006l")
            + "\u{1B}[2;1Halpha bravo charlie\u{1B}[3;1Hdelta echo foxtrot\u{1B}[4;1Hgolf hotel india"
        sequence.withCString { ghostty_surface_process_output(native, $0, UInt(sequence.utf8.count)) }
        rig.world.readsTheRealSurface = true
        return native
    }

    /// The window point at the middle of a cell. Built from the grid's own numbers and the view's
    /// own height, not from `ReplyInlineShiftJoin`, so a flipped Y or a swapped axis shows.
    private func centerOfCell(_ rig: Rig, native: ghostty_surface_t, column: Int, row: Int) throws -> NSPoint {
        var metrics = ghostty_surface_grid_metrics_s()
        try #require(ghostty_surface_grid_metrics(native, &metrics), "fixture: the surface has no grid")
        let surfaceX = metrics.padding_left + (Double(column) + 0.5) * metrics.cell_width
        let surfaceY = metrics.padding_top + (Double(row) + 0.5) * metrics.cell_height
        let local = NSPoint(x: surfaceX, y: rig.terminal.bounds.height - surfaceY)
        return rig.terminal.convert(local, to: nil)
    }

    /// A real press, drag and release between two cells, in Tom's order: the drag carries the
    /// press's flags, and `⇧` joins only once the pointer has stopped, at the release.
    /// `beforeRelease` runs between the drag and the release.
    private func dragBetweenCells(
        _ rig: Rig, native: ghostty_surface_t,
        from: (column: Int, row: Int), to: (column: Int, row: Int),
        press: NSEvent.ModifierFlags = [], release: NSEvent.ModifierFlags = [.shift],
        beforeRelease: () -> Void = {}
    ) throws {
        let down = try centerOfCell(rig, native: native, column: from.column, row: from.row)
        let up = try centerOfCell(rig, native: native, column: to.column, row: to.row)
        rig.terminal.mouseDown(with: mouse(.leftMouseDown, at: down, window: rig.window, flags: press))
        rig.terminal.mouseDragged(with: mouse(.leftMouseDragged, at: up, window: rig.window, flags: press))
        beforeRelease()
        rig.terminal.mouseUp(with: mouse(.leftMouseUp, at: up, window: rig.window, flags: release))
    }

    @Test("A plain drag with ⇧ pressed before the let-go selects its whole span and shows the toolbar")
    func shiftJoinedDragSelectsTheSpan() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        let native = try enterFullScreenWithText(rig)
        try #require(!ghostty_surface_has_selection(native), "fixture: nothing is selected before the drag")
        try dragBetweenCells(rig, native: native, from: (6, 1), to: (4, 2))
        let shown = try #require(rig.controller.shown)
        #expect(shown.passage.rawText == "bravo charlie\ndelta")
        #expect(ghostty_surface_has_selection(native))
        #expect(rig.world.logs.contains("shiftJoin selected=1 start=6,1 end=4,2"))
        #expect(rig.world.selectSpanCalls == 1)
        #expect(rig.world.clearSelectionCalls == 0)
        #expect(rig.world.spanMetricsCalls == 1, "one read of the grid serves both cells")
        #expect(rig.world.mouseCapturedCalls == 1, "the hook asks the surface whether the program has the mouse")
    }

    @Test("The same drag made backwards reads the same words")
    func shiftJoinedDragBackwards() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        let native = try enterFullScreenWithText(rig)
        try dragBetweenCells(rig, native: native, from: (4, 2), to: (6, 1))
        let shown = try #require(rig.controller.shown)
        #expect(shown.passage.rawText == "bravo charlie\ndelta")
        #expect(rig.world.logs.contains("shiftJoin selected=1 start=4,2 end=6,1"))
    }

    @Test("A drag with ⇧ from the press is today's: Ghostty selects it, and no span is tried")
    func shiftFromThePressIsUnchanged() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        let native = try enterFullScreenWithText(rig)
        try dragBetweenCells(rig, native: native, from: (6, 1), to: (4, 2), press: [.shift])
        #expect(rig.controller.shown != nil)
        #expect(rig.world.selectSpanCalls == 0)
        #expect(!rig.world.logs.contains { $0.hasPrefix("shiftJoin") })
    }

    @Test("With the setting off, the span is not selected")
    func shiftJoinWithSettingOff() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        let native = try enterFullScreenWithText(rig)
        rig.world.settingEnabled = false
        try dragBetweenCells(rig, native: native, from: (6, 1), to: (4, 2))
        #expect(!ghostty_surface_has_selection(native))
        #expect(rig.controller.shown == nil)
        #expect(rig.world.selectSpanCalls == 0)
        #expect(rig.world.clearSelectionCalls == 0)
    }

    @Test("In a pane with no live agent, the span is not selected")
    func shiftJoinInANonAgentPane() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        let native = try enterFullScreenWithText(rig)
        rig.world.isAgentPane = false
        try dragBetweenCells(rig, native: native, from: (6, 1), to: (4, 2))
        #expect(!ghostty_surface_has_selection(native))
        #expect(rig.controller.shown == nil)
        #expect(rig.world.selectSpanCalls == 0)
        #expect(rig.world.clearSelectionCalls == 0)
    }

    @Test("⇧ let go before the mouse: nothing is selected, no toolbar")
    func shiftLetGoBeforeTheMouse() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        let native = try enterFullScreenWithText(rig)
        try dragBetweenCells(rig, native: native, from: (6, 1), to: (4, 2), release: [])
        #expect(!ghostty_surface_has_selection(native))
        #expect(rig.controller.shown == nil)
        #expect(rig.world.selectSpanCalls == 0)
        #expect(rig.world.clearSelectionCalls == 0)
    }

    @Test("⌘⇧ at the let-go is #cm-89's: nothing is selected, no toolbar")
    func commandShiftAtTheLetGo() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        let native = try enterFullScreenWithText(rig)
        try dragBetweenCells(rig, native: native, from: (6, 1), to: (4, 2), release: [.command, .shift])
        #expect(!ghostty_surface_has_selection(native))
        #expect(rig.controller.shown == nil)
        #expect(rig.world.selectSpanCalls == 0)
        #expect(rig.world.clearSelectionCalls == 0)
    }

    @Test("A span over blank cells leaves no selection and no toolbar")
    func shiftJoinedBlankSpan() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        let native = try enterFullScreenWithText(rig)
        try dragBetweenCells(rig, native: native, from: (1, 6), to: (5, 7))
        #expect(rig.world.selectSpanCalls == 1, "the span was tried")
        #expect(rig.controller.shown == nil)
        #expect(rig.world.clearSelectionCalls == 1, "the decision ignored it, so the hook cleared it")
        #expect(!ghostty_surface_has_selection(native))
    }

    @Test("A refused span is cleared, and no toolbar shows")
    func shiftJoinedSpanRefused() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        let native = try enterFullScreenWithText(rig)
        rig.world.selectSpanFails = true
        try dragBetweenCells(rig, native: native, from: (6, 1), to: (4, 2))
        #expect(rig.world.selectSpanCalls == 1, "the span was tried")
        #expect(rig.world.clearSelectionCalls == 1)
        #expect(rig.controller.shown == nil)
        #expect(!ghostty_surface_has_selection(native))
    }

    /// `⌥`, not `⌘`: a `⌘`-drag here leaves a selection before the release even with the mouse
    /// captured (2026-12-06), and a selection refuses the span before the press flags are read.
    @Test("⌥ held at the press: no span is tried, though ⇧ is held at the let-go")
    func optionAtThePress() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        let native = try enterFullScreenWithText(rig)
        var selectedBeforeRelease = true
        try dragBetweenCells(rig, native: native, from: (6, 1), to: (4, 2), press: [.option]) {
            selectedBeforeRelease = ghostty_surface_has_selection(native)
        }
        try #require(!selectedBeforeRelease, "fixture: the program kept the ⌥ drag, so only the press flags refuse")
        #expect(rig.world.selectSpanCalls == 0)
        #expect(!ghostty_surface_has_selection(native))
        #expect(rig.controller.shown == nil)
    }

    @Test("A ⇧-drag in a pane with no live agent keeps Ghostty's own selection")
    func shiftDragInANonAgentPaneKeepsItsSelection() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        let native = try enterFullScreenWithText(rig)
        rig.world.isAgentPane = false
        try dragBetweenCells(rig, native: native, from: (6, 1), to: (4, 2), press: [.shift])
        #expect(rig.controller.shown == nil)
        #expect(ghostty_surface_has_selection(native), "the user's own selection stays")
        #expect(rig.world.clearSelectionCalls == 0)
    }

    /// The rule's refusal on `false` is `ReplyInlineShiftJoinTests`', and the hook's read is the
    /// `mouseCapturedCalls` check above. A real drag with the mouse not captured can't test the chain
    /// whole: the rule stops before the capture read (`mouseCapturedCalls` 0, 2026-12-06).
    @Test("The production capture read follows the program's mouse mode")
    func productionMouseCapturedFollowsTheMouseMode() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        let native = try enterFullScreenWithText(rig, captureMouse: false)
        let mouseCaptured = ReplyInlineEnvironment.production.mouseCaptured
        #expect(!mouseCaptured(native), "the alternate screen alone leaves the mouse with Ghostty")
        let capture = "\u{1B}[?1002h\u{1B}[?1006h"
        capture.withCString { ghostty_surface_process_output(native, $0, UInt(capture.utf8.count)) }
        #expect(mouseCaptured(native), "control: the program asked for the mouse")
    }

    @Test("A pane narrower than the toolbar: the span is cleared again, so no highlight is left")
    func shiftJoinInANarrowPane() async throws {
        let rig = try await makeRig(width: 50)
        defer { finish(rig) }
        // The same narrowing as `narrowPane`, and for the same reason.
        rig.hosted.passwordInputIndicatorView.removeFromSuperview()
        rig.window.setContentSize(NSSize(width: 50, height: 240))
        rig.window.contentView?.layoutSubtreeIfNeeded()
        rig.hosted.layoutSubtreeIfNeeded()
        try #require(
            rig.hosted.sessionContentFrame.width < ReplyInlinePlacement.toolbarSize.width,
            "fixture: the pane is \(rig.hosted.sessionContentFrame.width) pt wide, not narrower than the toolbar"
        )
        let native = try enterFullScreenWithText(rig)
        try dragBetweenCells(rig, native: native, from: (0, 1), to: (3, 1))
        #expect(rig.world.logs.contains("shiftJoin selected=1 start=0,1 end=3,1"))
        #expect(rig.controller.shown == nil)
        #expect(rig.world.clearSelectionCalls == 1)
        #expect(!ghostty_surface_has_selection(native))
    }

    @Test("Ghostty refuses a cell off the grid: selectSpan says false and leaves the clear to the hook")
    func productionSelectSpanRefusesACellOffTheGrid() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        let native = try enterFullScreenWithText(rig)
        let selectSpan = ReplyInlineEnvironment.production.selectSpan
        #expect(!selectSpan(native, (UInt16.max, 1), (4, 2)), "the first cell is off the grid")
        #expect(!ghostty_surface_has_selection(native))
        #expect(!selectSpan(native, (6, 1), (UInt16.max, 2)), "the second cell is off the grid")
        #expect(ghostty_surface_has_selection(native), "the first cell stays selected until the hook clears it")
        #expect(selectSpan(native, (6, 1), (4, 2)), "control: both cells on the grid")
    }
}

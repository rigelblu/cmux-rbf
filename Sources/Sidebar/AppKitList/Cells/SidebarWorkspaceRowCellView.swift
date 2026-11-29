import AppKit
import CmuxAppKitSupportUI
import Combine
import CmuxFoundation
import CmuxSidebar
import CmuxWorkspaces
import SwiftUI

/// Pure-AppKit workspace row cell: renders every TabItemView slot without
/// SwiftUI hosting. Subviews are created once (dynamic slots use view pools),
/// content applies in configure, and geometry resolves in one manual
/// layout pass shared with height measurement.
@MainActor
final class SidebarWorkspaceRowTableCellView: NSTableCellView {
    static let reuseIdentifier = NSUserInterfaceItemIdentifier("SidebarWorkspaceRowTableCellView")

    // Chrome
    private let backgroundView = NSView()
    private let railView = NSView()
    /// Explicit trailing-corner mask for the Accent Strip. `cornerRadius` +
    /// `maskedCorners` did not round the trailing corners here (the strip
    /// rendered fully square on its trailing edge), so the shape is stated as
    /// a path instead of relying on partial corner masking. Reused across
    /// layout passes rather than reallocated per row.
    private let railMaskLayer = CAShapeLayer()
    private let topDropIndicator = SidebarReorderIndicatorView()
    private let bottomDropIndicator = SidebarReorderIndicatorView()
    private let hintPill = SidebarShortcutHintPillView()
    /// Hosts every content subview so the Done-status dim composites like the
    /// legacy row's `.opacity(0.6)` on the content VStack — the selection
    /// background, rail, drop indicators, and hint pill stay full-strength.
    private let contentContainer = SidebarRowContentContainerView()
    // Title line
    private let leadingBadge = SidebarRowUnreadBadgeView()
    private var markSpinner: GPUSpinnerNSView?
    private var handImageView: NSImageView? // (#cm-109.3)
    private var monitoringImageView: NSImageView? // (#cm-128.3)
    private var handOutlineView: WaitingHandOutlineView? // (#cm-109.7)
    private var cacheMarkView: NSImageView? // (cm-128.21)
    private var cacheMarkOutlineView: WaitingHandOutlineView? // (cm-128.21)
    private var errorTriangleView: NSImageView? // (cm-128.5)
    private var errorTriangleOutlineView: WaitingHandOutlineView? // (cm-128.5)
    /// The quiet "Idle" word on the line under the title: in the cell itself with the marks, so outside the Done dim. (cm-128.9)
    private let idleWordLabel = SidebarRowTextView(lines: 1)
    private let pinImageView = NSImageView()
    private let muteImageView = NSImageView()
    private let mediaAudioView = NSImageView()
    private let mediaMicView = NSImageView()
    private let mediaCameraView = NSImageView()
    private let statusGlyphButton = SidebarRowTaskStatusGlyphButton()
    /// `sidebar.compactAgentStatus` leading status glyph.
    private let compactStatusGlyphView = SidebarCompactStatusGlyphImageView()
    private let titleView = SidebarRowTextView(lines: 1)
    private let cloudImageView = NSImageView()
    private let trailingBadge = SidebarRowUnreadBadgeView()
    private var trailingSpinner: GPUSpinnerNSView?
    /// The trailing marks as they show with no close button: the title reserves their width, so hover does not move it. (#cm-128.1)
    private var restingTrailingMarks: (outer: SidebarWorkspaceSlotResolution.SlotContent, inner: SidebarWorkspaceSlotResolution.SlotContent) = (.none, .none)
    private let closeButton = SidebarHeaderGlyphButton()
    // Detail slots
    private let descriptionView = SidebarRowTextView(lines: 12)
    private let subtitleView = SidebarRowTextView(lines: 2)
    private let remoteTargetView = SidebarRowTextView(lines: 1)
    private let remoteStatusView = SidebarRowTextView(lines: 1)
    private let remoteReconnectButton = NSButton()
    private var metadataRows: [SidebarRowIconTextLine] = []
    private let metadataToggleButton = SidebarRowLinkButton()
    private var markdownBlocks: [SidebarRowTextView] = []
    private let markdownToggleButton = SidebarRowLinkButton()
    private let logLine = SidebarRowIconTextLine()
    private let progressView = SidebarRowProgressView()
    private let branchIconView = NSImageView()
    private var branchLines: [SidebarRowIconTextLine] = []
    private var pullRequestRows: [SidebarRowPullRequestLine] = []
    private var portButtons: [SidebarRowLinkButton] = []
    private let checklistSection = SidebarRowChecklistSection()
    /// Presents the legacy SwiftUI `SidebarWorkspaceStatusPopover` from the
    /// manual status glyph (min width 200, max height 400, below the glyph).
    private let statusPopoverPresenter = SidebarRowSwiftUIPopoverPresenter()
    private var lastStatusPopoverModel: SidebarWorkspaceStatusPopoverModel?

    private var model: SidebarWorkspaceRowModel?
    private var actions: SidebarAppKitRowActions?
    private var isPointerHovering = false
    private var contextMenuVisible = false
    private var contextMenuDidOpen: (() -> Void)?
    private var contextMenuDidClose: (() -> Void)?
    /// Active inline-rename session; the title is display-only when nil.
    private var renameSession: SidebarRowInlineRenameSession?
    var isEditing: Bool { renameSession != nil }
    private var pumpCancellables: [AnyCancellable] = []
    private weak var pumpWorkspace: Workspace?
    private var pumpRebuild: (@MainActor () -> Void)?
    private var isPresentationActive = true

#if DEBUG
    /// Test seam: observes every full model application (configure, pump,
    /// optimistic press/deselect, hover enforcement).
    var applyModelProbeForTesting: ((SidebarWorkspaceRowModel) -> Void)?
#endif
    /// Per-row churn pump: mirrors TabItemView's onReceive subscriptions so
    /// metadata/branch/PR updates repaint just this cell without any
    /// container re-render; installation also replays the current model.
    func installPump(
        workspace: Workspace,
        rebuild: @escaping @MainActor () -> Void
    ) {
        pumpRebuild = rebuild
        guard pumpWorkspace !== workspace else { return }
        pumpCancellables.removeAll()
        pumpWorkspace = workspace
        workspace.sidebarImmediateObservationPublisher
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                MainActor.assumeIsolated { self?.pumpRebuild?() }
            }
            .store(in: &pumpCancellables)
        workspace.sidebarObservationPublisher
            .dropFirst()
            .debounce(for: .milliseconds(40), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in
                MainActor.assumeIsolated { self?.pumpRebuild?() }
            }
            .store(in: &pumpCancellables)
        rebuild()
    }

    /// Measurement/apply entry used by the pump path.
    func applyRebuiltModel(_ model: SidebarWorkspaceRowModel) {
        guard self.model != model else { return }
        self.model = model
        applyModel(paintedModel(model))
        needsLayout = true
    }

    /// Selection flags painted ahead of the authoritative apply. Hover and
    /// pump repaints layer it over the stored model; before this they
    /// repainted the stored model, so moving the pointer off a just-clicked
    /// row snapped its highlight off until the selection render landed.
    /// Cleared only by restoreStoredModelPaint (authoritative apply or the
    /// preview bailout), a different workspace, or reuse.
    private var optimisticSelection: (isActive: Bool, isMultiSelected: Bool)?

    private func paintedModel(_ model: SidebarWorkspaceRowModel) -> SidebarWorkspaceRowModel {
        guard let optimisticSelection else { return model }
        var painted = model
        painted.isActive = optimisticSelection.isActive
        painted.isMultiSelected = optimisticSelection.isMultiSelected
        return painted
    }

    private func paintOptimisticSelection(isActive: Bool, isMultiSelected: Bool) {
        guard let model else { return }
        optimisticSelection = (isActive, isMultiSelected)
        applyModel(paintedModel(model))
        needsLayout = true
    }

    var currentModelForMeasurement: SidebarWorkspaceRowModel? { model }

    /// Paints the FULL selected treatment instantly on press by applying a
    /// selection-flipped copy of the model — every selection-derived color
    /// (background, title, secondary text, notification preview, badges)
    /// flips with the highlight instead of trailing in with the terminal
    /// swap. The stored model stays authoritative; the next configure()
    /// reconciles (or reverts if the selection did not land).
    func showOptimisticSelectionHighlight() {
        guard let model else { return }
        let painted = paintedModel(model)
        guard !painted.isActive else { return }
        paintOptimisticSelection(isActive: true, isMultiSelected: false)
    }

    /// Counterpart for the row selection is LEAVING: applies the full
    /// deselected treatment instantly so old and new selection never show
    /// together while the authoritative render sits behind the terminal-view
    /// swap. configure() reconciles right after.
    func showOptimisticDeselection() {
        // Checks the painted state, not the stored model: a row that is only
        // optimistically highlighted (rapid clicks) must peel too.
        guard let model else { return }
        let painted = paintedModel(model)
        guard painted.isActive || painted.isMultiSelected else { return }
        paintOptimisticSelection(isActive: false, isMultiSelected: false)
    }

    /// Modifier-click preview: a cmd/shift press JOINS the multi-selection,
    /// so it paints the dim multi-select tint — painting the full active
    /// treatment made every cmd-click flash bright blue and then settle
    /// dim once the authoritative state landed.
    func showOptimisticMultiSelection() {
        guard let model else { return }
        let painted = paintedModel(model)
        guard !painted.isActive, !painted.isMultiSelected else { return }
        paintOptimisticSelection(isActive: false, isMultiSelected: true)
    }

    /// Restores the stored (authoritative) model's paint, undoing any
    /// optimistic treatment. Used by the preview bailout when no
    /// authoritative apply arrives to reconcile.
    func restoreStoredModelPaint() {
        optimisticSelection = nil
        guard let model else { return }
        applyModel(model)
        needsLayout = true
    }

#if DEBUG
    var hasOptimisticSelectionForTesting: Bool { optimisticSelection != nil }
#endif

    /// True when a press at this view should not repaint selection (the
    /// close button closes without selecting; the status glyph and checklist
    /// controls act without activating the row,
    /// exactly like their legacy SwiftUI Buttons).
    func selectionPreviewShouldIgnore(_ hitView: NSView) -> Bool {
        for control in [closeButton, statusGlyphButton, checklistSection] {
            if hitView === control || hitView.isDescendant(of: control) {
                return true
            }
        }
        return false
    }

    private func applyBackgroundStyle(_ style: SidebarWorkspaceRowBackgroundStyle) {
        backgroundView.layer?.backgroundColor = (style.color ?? .clear)
            .withAlphaComponent((style.color == nil ? 0 : style.opacity) * ((style.color?.alphaComponent) ?? 1)).cgColor
    }

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        identifier = Self.reuseIdentifier
        wantsLayer = true
        layer?.masksToBounds = false

        backgroundView.wantsLayer = true
        backgroundView.layer?.cornerRadius = 6
        backgroundView.layer?.cornerCurve = .continuous
        backgroundView.layer?.borderWidth = 0
        // The strip runs flush and full-height on the row's leading edge, so it
        // must be clipped by the row's rounded corners rather than overhanging
        // them. Hosting the rail inside the background makes that clip come from
        // the same corner geometry the fill uses.
        backgroundView.layer?.masksToBounds = true
        addSubview(backgroundView)
        railView.wantsLayer = true
        backgroundView.addSubview(railView)
        addSubview(contentContainer)

        for view in [pinImageView, muteImageView, cloudImageView, mediaAudioView, mediaMicView, mediaCameraView] {
            view.imageScaling = .scaleProportionallyDown
            contentContainer.addSubview(view)
        }
        // The glyph view sets its own scaling mode, shared with the SwiftUI list.
        contentContainer.addSubview(compactStatusGlyphView)
        statusGlyphButton.isHidden = true
        statusGlyphButton.onClick = { [weak self] in self?.toggleStatusPopover() }
        contentContainer.addSubview(statusGlyphButton)
        addSubview(leadingBadge)
        idleWordLabel.isHidden = true // (cm-128.9)
        addSubview(idleWordLabel) // (cm-128.9)
        contentContainer.addSubview(titleView)
        cloudImageView.setAccessibilityIdentifier("sidebarCloudBadge")
        cloudImageView.setAccessibilityElement(false)
        addSubview(trailingBadge)
        closeButton.onClick = { [weak self] in self?.actions?.commands.closeWorkspace() }
        closeButton.setAccessibilityRole(.button)
        closeButton.setAccessibilityIdentifier("sidebarWorkspaceCloseButton")
        closeButton.setAccessibilityElement(false)
        closeButton.concealImmediately()
        contentContainer.addSubview(closeButton)

        contentContainer.addSubview(descriptionView)
        descriptionView.onOpenLink = { [weak self] url in
            guard let self else { return }
            self.actions?.commands.updateSelection()
            self.actions?.onOpenWorkspaceDescriptionURL(url)
        }
        contentContainer.addSubview(subtitleView)
        contentContainer.addSubview(remoteTargetView)
        contentContainer.addSubview(remoteStatusView)
        remoteReconnectButton.isBordered = false
        remoteReconnectButton.imagePosition = .imageLeading
        remoteReconnectButton.target = self
        remoteReconnectButton.action = #selector(didClickReconnect)
        contentContainer.addSubview(remoteReconnectButton)
        contentContainer.addSubview(metadataToggleButton)
        contentContainer.addSubview(markdownToggleButton)
        contentContainer.addSubview(logLine)
        contentContainer.addSubview(progressView)
        branchIconView.imageScaling = .scaleProportionallyDown
        contentContainer.addSubview(branchIconView)
        contentContainer.addSubview(checklistSection)
        statusPopoverPresenter.minWidth = 200
        statusPopoverPresenter.maxHeight = SidebarWorkspaceStatusPopover.uncappedMaxHeight

        topDropIndicator.wantsLayer = true
        bottomDropIndicator.wantsLayer = true
        addSubview(topDropIndicator)
        addSubview(bottomDropIndicator)
        addSubview(hintPill)

    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        for action in retirePresentation() {
            action()
        }
        model = nil
        optimisticSelection = nil
        // The recycled cell may have been the hovered row (often the one just
        // closed). Snap its close button hidden so it cannot fade out on
        // whichever row AppKit hands this cell to next.
        isPointerHovering = false
        closeButton.setAccessibilityElement(false)
        closeButton.concealImmediately()
        hintPill.resetForReuse()
    }

    func setPresentationActive(_ isActive: Bool) {
        isPresentationActive = isActive
        markSpinner?.isPresentationActive = isActive
        trailingSpinner?.isPresentationActive = isActive
        compactStatusGlyphView.isPresentationActive = isActive
    }

    func suspendPresentation(commitEdits: Bool = false) {
        for action in detachPresentation(commitEdits: commitEdits) {
            action()
        }
    }

    func detachPresentation(commitEdits: Bool = false) -> [@MainActor () -> Void] {
        var postUpdateActions: [@MainActor () -> Void] = []
        if let session = renameSession {
            // Resolve before teardown so field-editor end-editing can no
            // longer re-enter commit; the write itself stays deferred past
            // the table mutation.
            let title = session.resolveForSuspension()
            if commitEdits, let title, let commitRename = actions?.commitRename {
                postUpdateActions.append { commitRename(title) }
            }
            removeInlineRenameSession()
        }
        if let checklistAction = checklistSection.detachPresentation(commitEdits: commitEdits) {
            postUpdateActions.append(checklistAction)
        }
        if statusPopoverPresenter.isShown {
            statusPopoverPresenter.close()
        }
        lastStatusPopoverModel = nil
        actions = nil
        contextMenuDidOpen = nil
        contextMenuDidClose = nil
        contextMenuVisible = false
        pumpCancellables.removeAll()
        pumpWorkspace = nil
        pumpRebuild = nil
        setPresentationActive(false)
        return postUpdateActions
    }

    /// Ends the row's semantic lifetime and releases link proxies before reuse.
    func retirePresentation(commitEdits: Bool = false) -> [@MainActor () -> Void] {
        invalidateLinkAccessibility()
        return detachPresentation(commitEdits: commitEdits)
    }

    func configurePresentation(model: SidebarWorkspaceRowModel) {
        let previous = self.model
        suspendPresentation()
        guard previous != model else { return }
        if previous?.workspaceId != model.workspaceId {
            optimisticSelection = nil
            invalidateLinkAccessibility()
        }
        self.model = model
        applyModel(paintedModel(model))
        needsLayout = true
    }

    override func setFrameSize(_ newSize: NSSize) {
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        if changed {
            needsLayout = true
        }
    }

    // MARK: Configure

    func configure(
        model: SidebarWorkspaceRowModel,
        actions: SidebarAppKitRowActions,
        isPointerHovering: Bool,
        contextMenuDidOpen: @escaping () -> Void,
        contextMenuDidClose: @escaping () -> Void
    ) {
        let requiresFullApply = self.actions == nil
        let previous = self.model
        self.actions = actions
        self.contextMenuDidOpen = contextMenuDidOpen
        self.contextMenuDidClose = contextMenuDidClose
        let hoverChanged = self.isPointerHovering != isPointerHovering
        self.isPointerHovering = isPointerHovering
        if previous?.workspaceId != model.workspaceId {
            optimisticSelection = nil
            invalidateLinkAccessibility()
            cancelInlineRename()
            if statusPopoverPresenter.isShown {
                statusPopoverPresenter.close()
            }
            lastStatusPopoverModel = nil
        }
        guard requiresFullApply || previous != model || hoverChanged else { return }
        self.model = model
        applyModel(paintedModel(model))
        needsLayout = true
    }

    /// Invalidates the only text views that vend row-owned web-link proxies.
    private func invalidateLinkAccessibility() {
        descriptionView.invalidateLinkAccessibility()
        for view in markdownBlocks {
            view.invalidateLinkAccessibility()
        }
    }

    private func palette(_ model: SidebarWorkspaceRowModel) -> SidebarRowPalette {
        SidebarRowPalette(
            model: model,
            isHovered: isPointerHovering,
            isEditing: isEditing
        )
    }

    private func applyModel(_ model: SidebarWorkspaceRowModel) {
#if DEBUG
        applyModelProbeForTesting?(model)
#endif
        // Legacy parity: the SwiftUI sidebar never animates content or color
        // changes; layer-backed subviews here otherwise pick up implicit
        // 0.25s actions on backgroundColor/frame (rails and text visibly
        // crossfaded during resizes and selection).
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let palette = palette(model)
        let snapshot = model.snapshot
        let settings = model.settings

        // Chrome
        applyBackgroundStyle(palette.visual.backgroundStyle)
        backgroundView.layer?.borderWidth = 0
        let railColor = palette.visual.stripColor
        railView.isHidden = railColor == nil
        if let railColor {
            railView.layer?.backgroundColor = railColor
                .withAlphaComponent(SidebarWorkspaceRowVisualPalette.accentStripOpacity)
                .cgColor
        }

        // Title line
        cloudImageView.configureSidebarWorkspaceAccessory(
            symbol: snapshot.remoteWorkspaceBadgeSymbol, label: model.settings.showsCloudDeviceIcons && !model.settings.hidesAllDetails ? snapshot.remoteWorkspaceBadgeLabel : nil,
            pointSize: model.scaled(10), tint: palette.secondary(0.7), weight: .regular
        )
        pinImageView.configureSidebarWorkspaceAccessory(
            symbol: "pin.fill", label: snapshot.isPinned
                ? String(localized: "sidebar.pinnedWorkspaceProtected.tooltip", defaultValue: "Pinned workspace — protected from Close") : nil,
            pointSize: model.scaled(9), tint: palette.secondary(0.8)
        )
        muteImageView.configureSidebarWorkspaceAccessory(
            symbol: "bell.slash.fill", label: snapshot.isMuted
                ? String(localized: "sidebar.mutedWorkspace.tooltip", defaultValue: "Notifications muted for this workspace") : nil,
            pointSize: model.scaled(9), tint: palette.secondary(0.8)
        )
        let media = snapshot.mediaActivity
        mediaAudioView.isHidden = !media.isPlayingAudio
        if media.isPlayingAudio {
            mediaAudioView.image = RenderableSystemSymbol.configuredAppKitImage(
                systemName: "speaker.wave.2.fill", pointSize: model.scaled(9), weight: .semibold
            )
            mediaAudioView.contentTintColor = palette.secondary(0.8)
            mediaAudioView.toolTip = String(localized: "sidebar.mediaActivity.audio.tooltip", defaultValue: "Playing audio in a background browser")
        }
        mediaMicView.isHidden = !media.isUsingMicrophone
        if media.isUsingMicrophone {
            mediaMicView.image = RenderableSystemSymbol.configuredAppKitImage(
                systemName: "mic.fill", pointSize: model.scaled(9), weight: nil
            )
            mediaMicView.contentTintColor = .systemOrange
        }
        mediaCameraView.isHidden = !media.isUsingCamera
        if media.isUsingCamera {
            mediaCameraView.image = RenderableSystemSymbol.configuredAppKitImage(
                systemName: "video.fill", pointSize: model.scaled(9), weight: nil
            )
            mediaCameraView.contentTintColor = .systemGreen
        }

        let indicator = SidebarWorkspaceManualTaskStatusIndicatorModel( // (#cm-110.13)
            featureEnabled: model.todoControlsEnabled, // (#cm-110.13)
            taskStatus: snapshot.taskStatus, // (#cm-110.13)
            hasManualOverride: snapshot.hasManualTaskStatus, // (#cm-110.13)
            isHidden: snapshot.taskStatusInput.isHidden // (#cm-110.13)
        ) // (#cm-110.13)
        let showsStatusGlyph = indicator.showsIndicator // (#cm-110.13)
        statusGlyphButton.isHidden = !showsStatusGlyph
        if showsStatusGlyph { // (#cm-110.13)
            let menuModel = snapshot.statusMenuModel(controlsEnabled: model.todoControlsEnabled) // (#cm-110.13)
            // (#cm-109.3) His entry for the status shown: the picker's checked entry row, as the glyph's name is.
            let checkedEntry = WorkspaceStatusPresentation.checkedEntry(in: menuModel?.picker) // (#cm-110.13)
            let rowBackground = Self.rowContrastBackground(model: model, palette: palette) // (#cm-109.7)
            statusGlyphButton.configure(
                model: .init(
                    status: snapshot.taskStatus ?? .todo, // (#cm-110.13)
                    hasOverride: !indicator.isNone, // (#cm-110.13)
                    usesMonochrome: model.isActive,
                    fontScale: model.indicatorScale, // (cm-128.16)
                    colorScheme: palette.colorScheme,
                    name: indicator.isNone ? WorkspaceStatusPresentation.noneTitle : WorkspaceStatusPresentation.checkedName(in: menuModel?.picker), // (#cm-110.13)
                    icon: checkedEntry?.icon, // (#cm-109.3)
                    colorHex: checkedEntry.flatMap { menuModel?.colorHexes[$0.id] }, // (#cm-109.3) // (#cm-110.13)
                    contrastBackground: rowBackground, // (#cm-109.7)
                    drawnAlpha: SidebarWorkspaceRowVisualPalette.contentAlpha(taskStatus: snapshot.taskStatus), // (#cm-109.7) // (#cm-110.13)
                    isNone: indicator.isNone, // (#cm-110.13)
                    accent: palette.accent,
                    differentiateWithoutColor: model.displayAccessibility.differentiateWithoutColor
                ),
                monochromeColor: palette.secondary(0.8),
                neutralColor: palette.secondary(0.8)
            )
        }
        reconcileStatusPopover(model: model, showsAnchor: showsStatusGlyph)
        configureCompactStatusGlyph(model: model, palette: palette)

        // Compact status rows are one line, so title wrapping does not undo it.
        let titleLineLimit = settings.wrapsWorkspaceTitles && snapshot.compactStatusGlyph == nil ? 8 : 1
        titleView.maximumNumberOfLines = titleLineLimit
        titleView.lineBreakMode = titleLineLimit == 1 ? .byTruncatingTail : .byWordWrapping
        let boundedTitle = snapshot.displayTitle.sidebarBoundedDisplayString(
            maxDisplayedLines: titleLineLimit,
            maxDisplayedCharacters: 2048
        )
#if DEBUG
        if titleView.stringValue != boundedTitle {
            cmuxDebugLog(
                "sidebar.row.titlePaint workspace=\(model.workspaceId.uuidString.prefix(8)) " +
                "title=\"\(boundedTitle.prefix(40))\""
            )
        }
#endif
        titleView.stringValue = boundedTitle
        titleView.font = .systemFont(ofSize: model.scaled(12.5), weight: .semibold)
        titleView.textColor = palette.primaryText
        titleView.alphaValue = snapshot.isMuted ? 0.6 : 1

        // Badges / spinner / close
        // Compact status draws running and unread as its one glyph instead.
        let compacts = snapshot.compactStatusGlyph != nil
        let showsSpinner = !compacts && model.showsAgentActivity && snapshot.activeCodingAgentCount > 0
        let badgeVisible = !compacts && model.unreadCount > 0
        configureStatusSlot(
            model: model,
            palette: palette,
            badgeVisible: badgeVisible,
            spinnerVisible: showsSpinner
        )
        closeButton.glyphImage = RenderableSystemSymbol.configuredAppKitImage(
            systemName: "xmark", pointSize: model.scaled(9), weight: .medium
        )
        closeButton.contentTintColor = palette.secondary(0.7)
        let closeButtonTooltip = snapshot.isPinned
            ? String(localized: "sidebar.pinnedWorkspaceProtected.tooltip", defaultValue: "Pinned workspace — protected from Close")
            : String(localized: "sidebar.closeWorkspace.tooltip", defaultValue: "Close workspace")
        closeButton.toolTip = closeButtonTooltip
        closeButton.setAccessibilityLabel(closeButtonTooltip)
        updateCloseVisibility()

        // Description / subtitle
        let description = snapshot.customDescription
        descriptionView.isHidden = description == nil
        if let description {
            let display = description.sidebarBoundedDisplayString(maxDisplayedLines: 12, maxDisplayedCharacters: 4096)
            let customDescriptionColor = settings.workspaceDescriptionColorHex.flatMap(NSColor.init(hex:))
            let descriptionColor = customDescriptionColor ?? palette.secondary(0.84, inactiveOpacity: 0.95)
            if let rendered = SidebarMarkdownRenderer(markdown: display).workspaceDescription {
                descriptionView.configureAttributedText(
                    rendered,
                    font: .systemFont(ofSize: model.scaled(10.5)),
                    color: descriptionColor,
                    linkColor: customDescriptionColor ?? palette.linkText
                )
            } else {
                descriptionView.configurePlainText(
                    display,
                    font: .systemFont(ofSize: model.scaled(10.5)),
                    color: descriptionColor
                )
            }
        }

        let conversationSubtitle: String? = {
            guard !settings.hidesAllDetails, settings.iMessageModeEnabled else { return nil }
            let trimmed = snapshot.latestConversationMessage?.trimmingCharacters(in: .whitespacesAndNewlines)
            return (trimmed?.isEmpty == false) ? trimmed : nil
        }()
        // Compact status rows are one line; the notification leads the glyph's tooltip instead.
        let effectiveSubtitle = snapshot.compactStatusGlyph != nil
            ? nil
            : model.latestNotificationText ?? conversationSubtitle
        let subtitleLineLimit = model.latestNotificationText == nil ? 2 : settings.notificationMessageLineLimit
        subtitleView.isHidden = effectiveSubtitle == nil
        if let effectiveSubtitle {
            subtitleView.maximumNumberOfLines = subtitleLineLimit
            let display = effectiveSubtitle.sidebarBoundedDisplayString(
                maxDisplayedLines: subtitleLineLimit,
                maxDisplayedCharacters: 4096
            )
            subtitleView.stringValue = model.latestNotificationText == nil
                ? display
                : SidebarMarkdownRenderer(markdown: display).plainText
            subtitleView.font = .systemFont(ofSize: model.scaled(10))
            subtitleView.textColor = palette.secondary(0.8)
        }

        // Remote
        let showsRemote = !settings.hidesAllDetails && settings.showsSSH && snapshot.remoteWorkspaceSidebarText != nil
        remoteTargetView.isHidden = !showsRemote
        remoteStatusView.isHidden = !showsRemote
        remoteReconnectButton.isHidden = !(showsRemote && snapshot.showsRemoteReconnectAffordance)
        if showsRemote {
            remoteTargetView.stringValue = snapshot.remoteWorkspaceSidebarText ?? ""
            remoteTargetView.font = .monospacedSystemFont(ofSize: model.scaled(10), weight: .regular)
            remoteTargetView.textColor = palette.secondary(0.8)
            remoteTargetView.lineBreakMode = .byTruncatingMiddle
            remoteTargetView.toolTip = snapshot.remoteStateHelpText
            remoteStatusView.stringValue = snapshot.remoteConnectionStatusText
            remoteStatusView.font = .systemFont(ofSize: model.scaled(9), weight: .medium)
            remoteStatusView.textColor = palette.secondary(0.58)
            if !remoteReconnectButton.isHidden {
                remoteReconnectButton.attributedTitle = NSAttributedString(
                    string: String(localized: "sidebar.remote.reconnect.button", defaultValue: "Reconnect"),
                    attributes: [
                        .font: NSFont.systemFont(ofSize: model.scaled(9), weight: .semibold),
                        .foregroundColor: palette.secondary(0.9),
                    ]
                )
                remoteReconnectButton.toolTip = String(localized: "sidebar.remote.reconnect.help", defaultValue: "Reconnect to the remote host")
            }
        }

        configureMetadata(model: model, palette: palette)
        configureLogAndProgress(model: model, palette: palette)
        configureBranchDirectory(model: model, palette: palette)
        configurePullRequestsAndPorts(model: model, palette: palette)
        if let actions {
            checklistSection.configure(model: model, palette: palette, actions: actions)
        }

        // Hint pill + indicators + dim/drag
        hintPill.configure(
            text: model.shortcutHintText,
            fontSize: model.scaled(9),
            emphasis: model.isActive ? 1.0 : 0.9,
            colorScheme: palette.colorScheme,
            representedIdentity: model.workspaceId
        )
        topDropIndicator.accentColor = palette.accent
        bottomDropIndicator.accentColor = palette.accent
        topDropIndicator.layer?.backgroundColor = palette.accentColor.cgColor
        bottomDropIndicator.layer?.backgroundColor = palette.accentColor.cgColor
        topDropIndicator.isHidden = !model.topDropIndicatorVisible
        bottomDropIndicator.isHidden = !model.bottomDropIndicatorVisible
        alphaValue = model.isBeingDragged ? 0.6 : 1
        // Done rows read as settled (legacy parity): dim the row CONTENT to
        // ~60% — never the selection background, rail, or drop chrome.
        // Deliberately reads `taskStatus` (gated on `statusHidden`), unlike the strip
        // suppression which reads `attentionTaskStatus` (ungated). Do not unify them.
        // The decision lives in the palette so both renderers share it and a test
        // can reach it — this container is private.
        contentContainer.alphaValue = SidebarWorkspaceRowVisualPalette
            .contentAlpha(taskStatus: snapshot.taskStatus)

        setAccessibilityIdentifier("sidebarWorkspace.\(model.workspaceId.uuidString)")
        setAccessibilityLabel(snapshot.accessibilityLabel(
            index: model.index, workspaceCount: model.accessibilityWorkspaceCount
        ))
        setAccessibilityValue(SidebarNestedAccessibility.value(depth: SidebarNestedAccessibility.workspaceRowDepth(depth: model.depth, isGrouped: model.isGrouped))) // (#cm-106)
        setAccessibilityDisclosureLevel(SidebarNestedAccessibility.disclosureLevel(forDepth: model.depth))
    }

    /// Live drop-line painting during native reorder drags. The controller
    /// owns the indicator for the drag's lifetime (the model's flags stay
    /// false, so no SwiftUI rows rebuild runs per gap change) and moves it
    /// with two direct view mutations instead of a full-list apply.
    func paintControllerDropIndicator(top: Bool, bottom: Bool, level: Int? = nil) {
        let colorScheme = model.map { $0.colorSchemeIsDark ? ColorScheme.dark : .light }
            ?? SidebarAppearanceColorResolver().currentColorScheme()
        let accent = (model?.settings.accentColor ?? CmuxAccentColor()).nsColor(for: colorScheme)
        topDropIndicator.layer?.backgroundColor = accent.cgColor
        bottomDropIndicator.layer?.backgroundColor = accent.cgColor
        topDropIndicator.isHidden = !top
        bottomDropIndicator.isHidden = !bottom
        // The line is indented to the level the drop lands at; a window with no nested group passes none (#cm-106).
        if dropLineLevel != level {
            dropLineLevel = level
            applyDropLineInset()
        }
    }

    /// How many groups hold the rows the drop lands among, while a reorder drag paints this row; nil draws the line
    /// full width, as before nested groups (#cm-106).
    private var dropLineLevel: Int?

    private func dropLineLeadingInset(width: CGFloat) -> CGFloat {
        dropLineLevel.map { SidebarNestedIndent.points(levels: $0, availableWidth: width) } ?? 0
    }

    private func applyDropLineInset() {
        let leading = SidebarReorderIndicatorView.horizontalInset + dropLineLeadingInset(width: bounds.width)
        for line in [topDropIndicator, bottomDropIndicator] {
            line.frame = NSRect(
                x: bounds.minX + leading, y: line.frame.minY,
                width: max(0, bounds.width - leading - SidebarReorderIndicatorView.horizontalInset),
                height: SidebarReorderIndicatorView.thickness
            )
        }
    }

#if DEBUG
    var dropIndicatorPaintForTesting: (top: Bool, bottom: Bool) {
        (!topDropIndicator.isHidden, !bottomDropIndicator.isHidden)
    }

    /// The laid-out frames of the two drop lines, in the cell's coordinates.
    var dropIndicatorFramesForTesting: (top: NSRect, bottom: NSRect) {
        (topDropIndicator.frame, bottomDropIndicator.frame)
    }

    /// Where the row's background is laid out, in the cell's own coordinates: the row's indent shows as its x (#cm-106).
    var backgroundFrameForTesting: NSRect { backgroundView.frame }

    /// Where the row's title is laid out, in the cell's own coordinates: the content's indent shows as its x (#cm-106).
    var titleFrameForTesting: NSRect { titleView.frame }
    var titleViewForTesting: NSTextField { titleView } // (cm-128.16)
    var statusGlyphButtonForTesting: NSView { statusGlyphButton } // (#cm-109.3)
    var statusGlyphModelForTesting: SidebarRowTaskStatusGlyphButton.Model? { statusGlyphButton.currentModelForTesting } // (#cm-109.7)
    var currentModelForTesting: SidebarWorkspaceRowModel? { model } // (#cm-110.13)
    var statusPopoverModelForTesting: SidebarWorkspaceStatusPopoverModel? { statusPopoverModel() } // (#cm-110.13)
    var statusPopoverForTesting: SidebarWorkspaceStatusPopover? { // (#cm-110.13)
        statusPopoverModel().map { statusPopoverView($0) } // (#cm-110.13)
    } // (#cm-110.13)
    var isStatusPopoverShownForTesting: Bool { statusPopoverPresenter.isShown } // (#cm-110.13)
    var statusPopoverPresenterForTesting: SidebarRowSwiftUIPopoverPresenter { statusPopoverPresenter }
    func toggleStatusPopoverForTesting() { toggleStatusPopover() }
    var handForTesting: NSImageView? { handImageView } // (#cm-109.3)
    var handOutlineForTesting: NSView? { handOutlineView } // (#cm-109.7)
    var cacheMarkForTesting: NSImageView? { cacheMarkView } // (cm-128.21)
    var cacheMarkOutlineForTesting: WaitingHandOutlineView? { cacheMarkOutlineView } // (cm-128.21)
    var errorTriangleForTesting: NSImageView? { errorTriangleView } // (cm-128.5)
    var errorTriangleOutlineForTesting: NSView? { errorTriangleOutlineView } // (cm-128.5)
    var markSpinnerForTesting: GPUSpinnerNSView? { markSpinner } // (#cm-109.3)
    var trailingSpinnerForTesting: GPUSpinnerNSView? { trailingSpinner } // (#cm-109.3)
    var leadingBadgeForTesting: SidebarRowUnreadBadgeView { leadingBadge } // (#cm-109.3)
    var trailingBadgeForTesting: SidebarRowUnreadBadgeView { trailingBadge } // (#cm-109.3)
    var monitoringImageViewForTesting: NSImageView? { monitoringImageView } // (cm-128.16)
    var idleWordForTesting: SidebarRowTextView { idleWordLabel } // (cm-128.9)
    var closeButtonForTesting: SidebarHeaderGlyphButton { closeButton } // (cm-128.16)
    var pinImageViewForTesting: NSImageView { pinImageView } // (cm-128.16)
    var pullRequestLinesForTesting: [SidebarRowPullRequestLine] { pullRequestRows } // (cm-128.16)
    var progressBarForTesting: SidebarRowProgressView { progressView } // (cm-128.16)
    var contentAlphaForTesting: CGFloat { contentContainer.alphaValue } // (cm-128.16)

    var closeButtonPaintForTesting: (isHidden: Bool, alpha: CGFloat) {
        (closeButton.isHidden, closeButton.alphaValue)
    }
#endif

    private func configureStatusSlot(
        model: SidebarWorkspaceRowModel,
        palette: SidebarRowPalette,
        badgeVisible: Bool,
        spinnerVisible: Bool
    ) {
        let badgeFill = palette.visual.badgeFillColor
        let badgeText = palette.visual.badgeTextColor
        let shownCount = badgeVisible ? model.unreadCount : 0 // (#cm-109.3, #cm-128.4, #cm-142.1)
        let shownMark = model.markedUnread && (badgeVisible || model.unreadCount == 0) // (#cm-109.3, #cm-128.4, #cm-142.1)
        let markColor: NSColor
        if shownCount == 0 && shownMark { // (#cm-109.3, #cm-128.4, #cm-142.1)
            markColor = palette.visual.unreadMarkColor(sidebarStandIn:
                model.contrastBackgroundHex.flatMap { NSColor(hex: $0) }
                    ?? SidebarAppearanceColorResolver().resolvedColor(.windowBackgroundColor, for: palette.colorScheme))
        } else {
            markColor = .clear
        }
        let badgeFont = NSFont.systemFont(ofSize: model.scaled(9), weight: .semibold)

        let slotResolution = SidebarWorkspaceSlotResolution.resolve( // (#cm-109.3)
            showsHand: model.snapshot.showsRaisedHand, // (#cm-109.3)
            showsSpinner: spinnerVisible, // (#cm-109.3)
            unreadCount: shownCount, markedUnread: shownMark, // (#cm-109.3, #cm-128.4, #cm-142.1)
            loadingSpinnerPosition: model.settings.loadingSpinnerPosition, // (#cm-109.3)
            notificationBadgePosition: model.settings.notificationBadgePosition, // (#cm-109.3)
            showsCloseButton: showsCloseNow // (#cm-109.3)
        ) // (#cm-109.3)

        let leadingBadgeVisible = slotResolution.leading == .badge // (#cm-109.3)
        let trailingBadgeVisible = slotResolution.trailing == .badge // (#cm-109.3)
        let markSpinnerVisible = slotResolution.markSpinner // (#cm-128.1)
        let trailingSpinnerVisible = slotResolution.trailing == .spinner || slotResolution.trailingInner == .spinner // (#cm-128.1)
        let restingResolution = showsCloseNow ? SidebarWorkspaceSlotResolution.resolve( // (#cm-128.1)
            showsHand: slotResolution.showsHand, showsSpinner: spinnerVisible, unreadCount: shownCount, markedUnread: shownMark, // (#cm-128.1) (#cm-109.3, #cm-128.4, #cm-142.1)
            loadingSpinnerPosition: model.settings.loadingSpinnerPosition, // (#cm-128.1)
            notificationBadgePosition: model.settings.notificationBadgePosition, showsCloseButton: false // (#cm-128.1)
        ) : slotResolution // (#cm-128.1)
        restingTrailingMarks = (restingResolution.trailing, restingResolution.trailingInner) // (#cm-128.1)
        leadingBadge.isHidden = !leadingBadgeVisible // (#cm-109.3)
        trailingBadge.isHidden = !trailingBadgeVisible // (#cm-109.3)
        let badgeAlpha = shownCount == 0 && shownMark ? 1 : SidebarWorkspaceRowVisualPalette.contentAlpha(taskStatus: model.snapshot.taskStatus) // (#cm-109.3, #cm-128.4, #cm-142.1)
        leadingBadge.alphaValue = badgeAlpha
        trailingBadge.alphaValue = badgeAlpha
        if !leadingBadge.isHidden {
            leadingBadge.configure(count: shownCount, markedUnread: shownMark, markColor: markColor, markDiameter: SidebarWorkspaceSlotResolution.unreadMarkDiameter(fontScale: model.indicatorScale), fillColor: badgeFill, textColor: badgeText, font: badgeFont) // (cm-128.16) (#cm-109.3, #cm-128.4, #cm-142.1)
        }
        if !trailingBadge.isHidden {
            trailingBadge.configure(count: shownCount, markedUnread: shownMark, markColor: markColor, markDiameter: SidebarWorkspaceSlotResolution.unreadMarkDiameter(fontScale: model.indicatorScale), fillColor: badgeFill, textColor: badgeText, font: badgeFont) // (cm-128.16) (#cm-109.3, #cm-128.4, #cm-142.1)
        }

        let spinnerColor = palette.visual.agentActivityColor() // (#cm-128.3)
        markSpinner = Self.updateSpinner(
            existing: markSpinner,
            visible: markSpinnerVisible,
            color: spinnerColor,
            colorScheme: palette.colorScheme,
            presentationActive: isPresentationActive,
            in: self // (#cm-128.3) outside the Done content dim; both hosts use the row's origin.
        )
        trailingSpinner = Self.updateSpinner(
            existing: trailingSpinner,
            visible: trailingSpinnerVisible && !showsCloseNow,
            color: spinnerColor,
            colorScheme: palette.colorScheme,
            presentationActive: isPresentationActive,
            in: self // (#cm-128.3)
        )
        // cm-128.6: the one builder names the agents; the loaders' line comes last.
        let tooltip = SidebarAgentMarkTooltip.text(.running, in: model.snapshot.agentLists)
        for spinner in [markSpinner, trailingSpinner] {
            spinner?.toolTip = tooltip
            // cm-128.6: a plain NSView is no accessibility element, so VoiceOver would skip the label. Same role as the hand and
            // the triangle, which are NSImageViews.
            spinner?.setAccessibilityElement(true)
            spinner?.setAccessibilityRole(.image)
            spinner?.setAccessibilityLabel(tooltip)
        }

        monitoringImageView = Self.updateAgentMark(
            existing: monitoringImageView,
            visible: model.showsAgentActivity && model.snapshot.monitoringAgentCount > 0,
            color: palette.semantic(spinnerColor),
            tooltip: SidebarAgentMarkTooltip.text(.monitoring, in: model.snapshot.agentLists), // (cm-128.6)
            symbolName: "waveform.path.ecg",
            pointSize: max(10, 12 * model.indicatorScale), // (cm-128.16)
            weight: SidebarWorkspaceMonitoringWaveform.symbolWeight,
            in: self // (#cm-128.3)
        )

        let handVisible = slotResolution.showsHand // (#cm-109.3)
        let waitingTooltip = handVisible ? SidebarAgentMarkTooltip.text(.waiting, in: model.snapshot.agentLists) : "" // (#cm-109.3) cm-128.6: the builder
        let handYellow = waitingHandYellow(for: palette.colorScheme) // (#cm-109.7)
        let handOutlined = Self.rowContrastBackground(model: model, palette: palette) // (#cm-109.7)
            .map { handNeedsOutline(yellow: handYellow, on: $0, drawnAt: 1) } ?? false // (#cm-109.7) cm-128.5: no agent mark dims, so full strength
        // cm-128.5 (Tom, grill Q34): the hand and the triangle sit in the cell itself, outside the Done dim, as the spinner and
        // the waveform do.
        let spinnerSide = max(10, 12 * model.indicatorScale) // (cm-128.16)
        let hand = Self.updateAgentMark( // (#cm-109.3)
            existing: handImageView, // (#cm-109.3)
            visible: handVisible, // (#cm-109.3)
            color: handYellow, // (#cm-109.7)
            tooltip: waitingTooltip, // (#cm-109.3)
            pointSize: 13 * spinnerSide / 12, // (cm-128.16)
            weight: .regular, // (cm-128.16)
            in: self // (#cm-109.3)
        ) // (#cm-109.3)
        handImageView = hand // (#cm-109.7)
        handOutlineView = Self.updateHandOutline( // (#cm-109.7)
            existing: handOutlineView, // (#cm-109.7)
            hand: hand, // (#cm-109.7)
            visible: handVisible && handOutlined, // (#cm-109.7)
            in: self // (#cm-109.7)
        ) // (#cm-109.7)
        // cm-128.21: the cache mark, after the hand and before the triangle, at the triangle's size, outside the Done dim. The glyph
        // is monochrome in every state: the empty chamber is a cutout, so orange and red differ by where it is. Cold takes the spinner's colour.
        let cacheState = model.cacheMarkState
        // Light and unselected, the system colour with the hand's outline where it misses 3:1; the selected row, the design ink and a
        // 1-pt outline; Dark, the solved design ink bare (`SidebarAgentCacheMark.rowDrawing`).
        let cacheFill = model.contrastBackgroundHex.flatMap { NSColor(hex: $0) }
            ?? SidebarAppearanceColorResolver().resolvedColor(.windowBackgroundColor, for: palette.colorScheme)
        let cacheDrawing = cacheState.flatMap {
            SidebarAgentCacheMark.rowDrawing($0, colorScheme: palette.colorScheme, palette: palette.visual, sidebarStandIn: cacheFill)
        }
        let cacheMark = Self.updateAgentMark(
            existing: cacheMarkView,
            visible: cacheState != nil,
            color: cacheDrawing?.fill ?? palette.semantic(spinnerColor),
            tooltip: cacheState == nil ? "" : SidebarAgentMarkTooltip.cacheText(model.snapshot.agentLists.cacheCandidates),
            symbolName: SidebarAgentCacheMark.symbolName(cacheState ?? .cold),
            pointSize: max(10, 12 * model.indicatorScale), // (cm-128.16)
            weight: .regular,
            in: self
        )
        cacheMarkView = cacheMark
        cacheMarkOutlineView = Self.updateHandOutline(
            existing: cacheMarkOutlineView,
            hand: cacheMark,
            visible: cacheDrawing?.outlineInk != nil,
            distance: cacheDrawing?.outlineDistance ?? SidebarAgentCacheMark.unselectedOutlineDistance,
            ink: cacheDrawing?.outlineInk ?? palette.primaryText,
            in: self
        )
        let errorTooltip = SidebarAgentMarkTooltip.text(.error, in: model.snapshot.agentLists) // (cm-128.6)
        let triangleVisible = !model.snapshot.agentLists.error.isEmpty // (cm-128.6)
        let triangle = Self.updateAgentMark(
            existing: errorTriangleView,
            visible: triangleVisible,
            color: handYellow,
            tooltip: errorTooltip,
            symbolName: "exclamationmark.triangle.fill",
            pointSize: max(10, 12 * model.indicatorScale), // (cm-128.16)
            in: self
        )
        errorTriangleView = triangle
        errorTriangleOutlineView = Self.updateHandOutline(
            existing: errorTriangleOutlineView,
            hand: triangle,
            visible: triangleVisible && handOutlined,
            in: self
        )

        // cm-128.9: the quiet "Idle" word, while every agent there is idle and nothing else is on the line. It is text, so
        // `model.scaled(10)` regular, never `10 × indicatorScale`; the spinner's colour; `.6`'s idle lines for its words.
        let showsIdleWord = model.showsIdleWord // (cm-128.9)
        idleWordLabel.isHidden = !showsIdleWord // (cm-128.9)
        if showsIdleWord { // (cm-128.9)
            let idleLines = SidebarAgentMarkTooltip.text(.idle, in: model.snapshot.agentLists)
            idleWordLabel.stringValue = String(localized: "sidebar.workspace.agentLine.idle", defaultValue: "Idle")
            idleWordLabel.font = .systemFont(ofSize: model.scaled(10))
            idleWordLabel.textColor = palette.semantic(spinnerColor)
            idleWordLabel.toolTip = idleLines
            idleWordLabel.setAccessibilityLabel(idleLines)
        }
    }

    /// The row's own background for the contrast floors: the sidebar stand-in under the row's wash. (#cm-109.7)
    private static func rowContrastBackground(model: SidebarWorkspaceRowModel, palette: SidebarRowPalette) -> NSColor? { // (#cm-109.7)
        guard let hex = model.contrastBackgroundHex, let sidebarStandIn = NSColor(hex: hex) else { // (#cm-109.7)
            return nil // (#cm-109.7)
        } // (#cm-109.7)
        return palette.visual.contrastBackground(sidebarStandIn: sidebarStandIn) // (#cm-109.7)
    } // (#cm-109.7)

    private static func updateAgentMark( // (#cm-128.3) shared by the hand and static waveform.
        existing: NSImageView?, // (#cm-109.3)
        visible: Bool, // (#cm-109.3)
        color: NSColor, // (#cm-109.3)
        tooltip: String, // (#cm-109.3)
        symbolName: String = "hand.raised.fill",
        pointSize: CGFloat? = nil,
        weight: NSFont.Weight = .semibold,
        in container: NSView // (#cm-109.3)
    ) -> NSImageView? { // (#cm-109.3)
        if !visible { // (#cm-109.3)
            existing?.isHidden = true // (#cm-109.3)
            return existing // (#cm-109.3)
        } // (#cm-109.3)
        let view: NSImageView // (#cm-109.3)
        if let existing { // (#cm-109.3)
            view = existing // (#cm-109.3)
        } else { // (#cm-109.3)
            let iv = NSImageView() // (#cm-109.3)
            iv.imageScaling = .scaleProportionallyDown // (#cm-109.3)
            container.addSubview(iv) // (#cm-109.3)
            view = iv // (#cm-109.3)
        } // (#cm-109.3)
        view.isHidden = false // (#cm-109.3)
        let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: tooltip)
        if let pointSize {
            view.image = image?.withSymbolConfiguration(.init(pointSize: pointSize, weight: weight))
        } else {
            view.image = image
        }
        view.contentTintColor = color // (#cm-109.3)
        view.toolTip = tooltip // (#cm-109.3)
        view.setAccessibilityLabel(tooltip) // (#cm-109.3)
        return view // (#cm-109.3)
    }

    /// The ink copies of the hand, in a sibling view under the yellow one; shown only where yellow alone is under 3:1. (#cm-109.7)
    private static func updateHandOutline( // (#cm-109.7)
        existing: WaitingHandOutlineView?, // (#cm-109.7)
        hand: NSImageView?, // (#cm-109.7)
        visible: Bool, // (#cm-109.7)
        distance: CGFloat = 0.5, // (cm-128.21) the cache mark's outline is 1 pt, in the row's text colour
        ink: NSColor = waitingHandOutlineInk, // (cm-128.21)
        in container: NSView // (#cm-109.7)
    ) -> WaitingHandOutlineView? { // (#cm-109.7)
        guard visible, let hand else { // (#cm-109.7)
            existing?.isHidden = true // (#cm-109.7)
            return existing // (#cm-109.7)
        } // (#cm-109.7)
        let view: WaitingHandOutlineView // (#cm-109.7)
        if let existing { // (#cm-109.7)
            view = existing // (#cm-109.7)
        } else { // (#cm-109.7)
            view = WaitingHandOutlineView(distance: distance, ink: ink) // (#cm-109.7) (cm-128.21)
            container.addSubview(view, positioned: .below, relativeTo: hand) // (#cm-109.7)
        } // (#cm-109.7)
        view.ink = ink // (cm-128.21)
        view.distance = distance
        view.image = hand.image // (#cm-109.7) the hand's own template image, in ink
        view.isHidden = false // (#cm-109.7)
        view.setAccessibilityElement(false) // (#cm-109.7)
        return view // (#cm-109.7)
    } // (#cm-109.7)

    private static func updateSpinner(
        existing: GPUSpinnerNSView?,
        visible: Bool,
        color: NSColor,
        colorScheme: ColorScheme,
        presentationActive: Bool,
        in parent: NSView
    ) -> GPUSpinnerNSView? {
        if visible {
            let spinner = existing ?? GPUSpinnerNSView()
            spinner.style = .macOSSpokes
            spinner.color = color
            spinner.colorScheme = colorScheme
            spinner.isPresentationActive = presentationActive
            if spinner.superview == nil {
                parent.addSubview(spinner)
            }
            spinner.isHidden = false
            return spinner
        }
        existing?.isHidden = true
        return existing
    }

    private var showsCloseNow: Bool {
        guard let model else { return false }
        return isPointerHovering
            && !contextMenuVisible
            && model.canCloseWorkspace
            && !(model.showsShortcutHints || model.settings.alwaysShowShortcutHints)
    }

    private func updateCloseVisibility() {
        let revealed = showsCloseNow
        closeButton.setRevealed(revealed)
        closeButton.setAccessibilityElement(revealed)
    }

    /// Authoritative hover enforcement: the controller sweeps visible cells
    /// so hover-revealed chrome cannot strand on rows the pointer left
    /// (row-index/id races during churn made per-transition repaints miss).
    func enforcePointerHovering(_ hovering: Bool) {
        guard isPointerHovering != hovering else { return }
        isPointerHovering = hovering
        // Full re-apply: hover gates more than the close button (the
        // trailing badge and spinner hide while the close button shows), and
        // re-deriving that subset here would drift from applyModel.
        if let model {
            applyModel(paintedModel(model))
            needsLayout = true
        } else {
            updateCloseVisibility()
        }
    }

    private func configureCompactStatusGlyph(model: SidebarWorkspaceRowModel, palette: SidebarRowPalette) {
        let glyph = model.snapshot.compactStatusGlyph?.applyingUnread(
            model.unreadCount,
            latestNotificationText: model.latestNotificationText
        )
        compactStatusGlyphView.isPresentationActive = isPresentationActive
        compactStatusGlyphView.isHidden = glyph?.isDrawn != true
        guard let glyph, glyph.isDrawn else { return }
        compactStatusGlyphView.configure(
            glyph,
            pointSize: model.scaled(11),
            color: glyph.color(
                isActive: model.isActive,
                selected: palette.selectedForeground(0.95),
                secondary: palette.secondary(0.8)
            )
        )
    }

    private func configureMetadata(model: SidebarWorkspaceRowModel, palette: SidebarRowPalette) {
        let allEntries = model.settings.visibleAuxiliaryDetails.showsMetadata
            ? model.snapshot.metadataEntries : []
        let visible = model.isMetadataExpanded ? allEntries : Array(allEntries.prefix(3))
        Self.pool(&metadataRows, count: visible.count, parent: contentContainer) { SidebarRowIconTextLine() }
        for (index, entry) in visible.enumerated() {
            // Preserve explicit status colors on selected rows when they meet
            // the contrast floor; otherwise use selection foreground chrome.
            let explicitColor = palette.accent.statusEntryColor(
                hex: entry.color,
                isDark: palette.colorScheme == .dark
            )
            let entryColor = sidebarStatusPresentationNSColor(
                explicit: explicitColor,
                isActive: model.isActive,
                selectedBackground: palette.selectedBackground,
                fallback: model.isActive
                    ? (explicitColor == nil ? palette.secondary(0.95).withAlphaComponent(0.84) : palette.selectedForeground(1))
                    : palette.secondary()
            )
            metadataRows[index].configureMetadataEntry(
                entry,
                model: model,
                color: entryColor
            ) { [weak self] url in
                self?.actions?.commands.updateSelection()
                self?.actions?.onOpenStatusURL(url)
            }
        }
        let toggleFont = NSFont.systemFont(ofSize: model.scaled(10), weight: .semibold)
        let toggleColor = palette.secondary(0.9, inactiveOpacity: 0.9)
        metadataToggleButton.isHidden = allEntries.count <= 3
        if !metadataToggleButton.isHidden {
            metadataToggleButton.configure(
                title: model.isMetadataExpanded
                    ? String(localized: "sidebar.metadata.showLess", defaultValue: "Show less")
                    : String(localized: "sidebar.metadata.showMore", defaultValue: "Show more"),
                font: toggleFont, color: toggleColor, underlined: false, toolTip: nil,
                onClick: { [weak self] in self?.actions?.onToggleMetadataExpansion() }
            )
        }
        let allBlocks = model.settings.visibleAuxiliaryDetails.showsMetadata
            ? model.snapshot.metadataBlocks : []
        let blocks = model.isMarkdownExpanded ? allBlocks : Array(allBlocks.prefix(1))
        markdownToggleButton.isHidden = allBlocks.count <= 1
        if !markdownToggleButton.isHidden {
            markdownToggleButton.configure(
                title: model.isMarkdownExpanded
                    ? String(localized: "sidebar.metadata.showLessDetails", defaultValue: "Show less details")
                    : String(localized: "sidebar.metadata.showMoreDetails", defaultValue: "Show more details"),
                font: toggleFont, color: toggleColor, underlined: false, toolTip: nil,
                onClick: { [weak self] in self?.actions?.onToggleMarkdownExpansion() }
            )
        }
        Self.pool(&markdownBlocks, count: blocks.count, parent: contentContainer) { SidebarRowTextView(lines: 12) }
        for (index, block) in blocks.enumerated() {
            let view = markdownBlocks[index]
            view.onOpenLink = { [weak self] url in
                guard let self else { return }
                self.actions?.commands.updateSelection()
                self.actions?.onOpenStatusURL(url)
            }
            let display = block.markdown.sidebarBoundedDisplayString(maxDisplayedLines: 12, maxDisplayedCharacters: 4096)
            if let rendered = SidebarMetadataMarkdownRenderer.rendered(display) {
                view.configureAttributedText(
                    rendered,
                    font: .systemFont(ofSize: model.scaled(10)),
                    color: palette.secondary(0.8),
                    linkColor: palette.linkText
                )
            } else {
                view.configurePlainText(
                    display,
                    font: .systemFont(ofSize: model.scaled(10)),
                    color: palette.secondary(0.8)
                )
            }
        }
    }

    private func configureLogAndProgress(model: SidebarWorkspaceRowModel, palette: SidebarRowPalette) {
        let log = model.settings.visibleAuxiliaryDetails.showsLog ? model.snapshot.latestLog : nil
        logLine.isHidden = log == nil
        if let log {
            logLine.configureLog(log, model: model, palette: palette)
        }
        let progress = model.settings.visibleAuxiliaryDetails.showsProgress ? model.snapshot.progress : nil
        progressView.isHidden = progress == nil
        if let progress {
            let labelFont = NSFont.systemFont(ofSize: model.scaled(9))
            progressView.configure(
                fraction: CGFloat(progress.value),
                barHeight: max(3, 3 * model.indicatorScale), // (cm-128.16)
                trackColor: palette.visual.progressTrackColor,
                fillColor: palette.visual.progressFillColor,
                labelText: progress.label,
                labelFont: labelFont,
                labelColor: palette.secondary(0.6)
            )
        }
    }

    private func configureBranchDirectory(model: SidebarWorkspaceRowModel, palette: SidebarRowPalette) {
        let snapshot = model.snapshot
        let settings = model.settings
        let showsSection = settings.visibleAuxiliaryDetails.showsBranchDirectory
        var lines: [SidebarRowIconTextLine.BranchLineContent] = []
        if showsSection {
            if settings.branchDirectory.branchLayout == .vertical {
                for line in snapshot.branchDirectoryLines {
                    lines.append(.init(
                        branch: settings.showsGitBranch ? line.branch : nil,
                        directoryCandidates: line.directoryCandidates,
                        stacked: settings.branchDirectory.branchDirectoryPlacement == .stacked
                    ))
                }
            } else if settings.branchDirectory.branchDirectoryPlacement == .stacked {
                if snapshot.compactGitBranchSummaryText != nil || !snapshot.compactDirectoryCandidates.isEmpty {
                    lines.append(.init(
                        branch: snapshot.compactGitBranchSummaryText,
                        directoryCandidates: snapshot.compactDirectoryCandidates,
                        stacked: true
                    ))
                }
            } else if !snapshot.compactBranchDirectoryCandidates.isEmpty {
                lines.append(.init(
                    branch: nil,
                    directoryCandidates: snapshot.compactBranchDirectoryCandidates,
                    stacked: false
                ))
            }
        }
        let showsIcon = showsSection && settings.showsGitBranchIcon
            && (settings.branchDirectory.branchLayout == .vertical
                ? snapshot.branchLinesContainBranch
                : snapshot.compactGitBranchSummaryText != nil || !snapshot.compactBranchDirectoryCandidates.isEmpty)
        branchIconView.isHidden = !(showsIcon && !lines.isEmpty)
        if !branchIconView.isHidden {
            branchIconView.image = RenderableSystemSymbol.configuredAppKitImage(
                systemName: "arrow.triangle.branch", pointSize: model.scaled(9), weight: nil
            )
            branchIconView.contentTintColor = palette.secondary(0.6)
        }
        Self.pool(&branchLines, count: lines.count, parent: contentContainer) { SidebarRowIconTextLine() }
        for (index, content) in lines.enumerated() {
            branchLines[index].configureBranchLine(content, model: model, palette: palette)
        }
    }

    private func configurePullRequestsAndPorts(model: SidebarWorkspaceRowModel, palette: SidebarRowPalette) {
        let snapshot = model.snapshot
        let settings = model.settings
        let prs = settings.visibleAuxiliaryDetails.showsPullRequests ? snapshot.pullRequestRows : []
        Self.pool(&pullRequestRows, count: prs.count, parent: contentContainer) { SidebarRowPullRequestLine() }
        for (index, pr) in prs.enumerated() {
            pullRequestRows[index].configure(
                pr, model: model, palette: palette,
                clickable: settings.makesPullRequestsClickable
            ) { [weak self] in
                self?.actions?.commands.updateSelection()
                self?.actions?.onOpenPullRequest(pr.url)
            }
        }
        let ports = settings.visibleAuxiliaryDetails.showsPorts ? snapshot.listeningPorts : []
        Self.pool(&portButtons, count: ports.count, parent: contentContainer) { SidebarRowLinkButton() }
        for (index, port) in ports.enumerated() {
            portButtons[index].configure(
                title: SidebarPortDisplayText.label(for: port),
                font: .monospacedSystemFont(ofSize: model.scaled(10), weight: .regular),
                color: palette.secondary(0.75),
                underlined: true,
                toolTip: String(localized: "sidebar.port.openTooltip", defaultValue: "Open localhost port")
            ) { [weak self] in
                self?.actions?.commands.updateSelection()
                self?.actions?.onOpenPort(port)
            }
        }
    }

    private static func pool<View: NSView>(
        _ views: inout [View],
        count: Int,
        parent: NSView,
        make: () -> View
    ) {
        while views.count < count {
            let view = make()
            parent.addSubview(view)
            views.append(view)
        }
        for (index, view) in views.enumerated() {
            view.isHidden = index >= count
        }
    }

    // MARK: Interaction

    @objc private func didClickReconnect() {
        actions?.commands.reconnectRemoteConnection()
    }

    // MARK: Status popover + compact status menu

    private func statusPopoverModel() -> SidebarWorkspaceStatusPopoverModel? {
        // (#cm-109) No popover when the snapshot holds no picker.
        guard let model else { return nil } // (#cm-110.13)
        let snapshot = model.snapshot // (#cm-110.13)
        guard let menuModel = snapshot.statusMenuModel(controlsEnabled: model.todoControlsEnabled), // (#cm-110.13)
              let picker = menuModel.picker else { return nil } // (#cm-110.13)
        return SidebarWorkspaceStatusPopoverModel(
            inferred: menuModel.inferred,
            activeOverride: menuModel.activeOverride,
            picker: picker,
            colorHexes: menuModel.colorHexes // (#cm-109.3)
        )
    }

    private func statusPopoverContent(_ popoverModel: SidebarWorkspaceStatusPopoverModel) -> AnyView {
        AnyView(statusPopoverView(popoverModel)) // (#cm-110.13)
    } // (#cm-110.13)

    private func statusPopoverView(_ popoverModel: SidebarWorkspaceStatusPopoverModel) -> SidebarWorkspaceStatusPopover { // (#cm-110.13)
        SidebarWorkspaceStatusPopover( // (#cm-110.13)
            model: popoverModel,
            onSelectLane: { [weak self] action in
                self?.actions?.applyTodoStatus(action)
            },
            onSelectNone: { [weak self] in
                self?.actions?.hideTodoStatus()
            },
            onClose: { [weak self] in
                self?.statusPopoverPresenter.close()
            }
        ) // (#cm-110.13)
    }

    /// Glyph click toggles the status popover (min width 200, max height
    /// 400). Presented to the RIGHT of the glyph: the glyph hugs the
    /// sidebar's left edge, so a below-the-anchor popover puts its arrow
    /// into the rounded corner and renders a deformed beak — `.maxX`
    /// matches the checklist popover's clean left-edge arrow.
    private func toggleStatusPopover() {
        if statusPopoverPresenter.isShown {
            statusPopoverPresenter.close()
            return
        }
        guard let popoverModel = statusPopoverModel(), window != nil else { return }
        lastStatusPopoverModel = popoverModel
        statusPopoverPresenter.present(
            statusPopoverContent(popoverModel),
            relativeTo: statusGlyphButton.bounds,
            of: statusGlyphButton,
            preferredEdge: .maxX
        )
    }

    /// Live refresh while shown: status mutations flow through the normal
    /// configure pass; repaint the open popover instead of showing
    /// creation-time lanes.
    private func reconcileStatusPopover(model: SidebarWorkspaceRowModel, showsAnchor: Bool) {
        guard statusPopoverPresenter.isShown else { return }
        guard showsAnchor, let popoverModel = statusPopoverModel() else {
            statusPopoverPresenter.close()
            return
        }
        if lastStatusPopoverModel != popoverModel {
            lastStatusPopoverModel = popoverModel
            statusPopoverPresenter.update(statusPopoverContent(popoverModel))
        }
    }

    func beginInlineRename() {
        guard let model, renameSession == nil else { return }
        let session = SidebarRowInlineRenameSession(
            baselineTitle: model.snapshot.title,
            baselineHadUserCustomTitle: model.hasUserCustomTitle,
            onResolve: { [weak self] title in
                if let title { self?.actions?.commitRename(title) }
                self?.removeInlineRenameSession()
            }
        )
        session.field.font = .systemFont(ofSize: model.scaled(12.5), weight: .semibold)
        session.field.inlineRenameTextColor = palette(model).selectedForeground(1.0)
        renameSession = session
        applyModel(model)
        titleView.isHidden = true
        // Give the field its title-slot frame BEFORE it enters the window:
        // the attach-time focus grab sizes the field editor from the current
        // frame, and a zero-frame grab mis-sizes the editor's dark box (same
        // lifecycle as SidebarRowChecklistItemLine's edit field).
        needsLayout = true
        layoutSubtreeIfNeeded()
        // Entering the window-attached hierarchy makes the field first
        // responder and selects the whole title (the engine shared with the
        // SwiftUI sidebar); no follow-up selection call may run, because
        // `selectText(_:)` after focus restarts the field-editor session and
        // synchronously commits the untouched title (#9495).
        contentContainer.addSubview(session.field)
        SidebarRowChecklistFieldBridge.clearFieldEditorBackground(session.field)
#if DEBUG
        cmuxDebugLog(
            "sidebar.row.beginInlineRename tookFocus=\(session.field.currentEditor() != nil ? 1 : 0) window=\(window == nil ? 0 : 1)"
        )
#endif
    }

    /// Cancels any active rename without a write (the workspace changed
    /// under the cell).
    private func cancelInlineRename() {
        guard let session = renameSession else { return }
        _ = session.resolveForSuspension()
        removeInlineRenameSession()
    }

    /// Tears down the session UI; resolution has already happened.
    private func removeInlineRenameSession() {
        guard let session = renameSession else { return }
        renameSession = nil
        session.field.removeFromSuperview()
        if let model { applyModel(model) }
        titleView.isHidden = false
        needsLayout = true
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let actions else { return nil }
        // The menu owns its tracking lifetime; row retirement clears the
        // cell's live callbacks before AppKit sends menuDidClose.
        let didOpen = contextMenuDidOpen
        let didClose = contextMenuDidClose
        return actions.commands.makeContextMenu(
            onOpen: { [weak self] in
                self?.contextMenuVisible = true
                self?.updateCloseVisibility()
                didOpen?()
            },
            onClose: { [weak self] in
                self?.contextMenuVisible = false
                self?.updateCloseVisibility()
                didClose?()
            },
            beginInlineRename: { [weak self] in
                self?.beginInlineRename()
            }
        )
    }

    // MARK: Layout + measurement

    override func layout() {
        super.layout()
        guard let model else { return }
        // No implicit actions during manual layout: sublayer frame moves
        // otherwise animate when layout runs inside an animation context
        // (legacy parity — geometry snaps, never interpolates).
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        _ = layoutContent(model: model, width: bounds.width, apply: true)
        CATransaction.commit()
    }

    /// Places (or measures) every slot top-down; single source of truth for
    /// row height. Returns total height including vertical padding.
    @discardableResult
    func layoutContent(model: SidebarWorkspaceRowModel, width: CGFloat, apply: Bool) -> CGFloat {
        let outerPad = SidebarWorkspaceListMetrics.rowOuterHorizontalPadding
        let contentPad = SidebarWorkspaceListMetrics.rowContentHorizontalPadding
        // Clears the strip when it is wider than the row's content padding;
        // resolves to 0 at the current width.
        let stripInset = SidebarWorkspaceRowVisualPalette
            .accentStripContentInset(contentPadding: contentPad)
        let leading = outerPad + contentPad + stripInset
            + model.indentPoints(width: width) // (#cm-106)
        let trailing = width - outerPad - contentPad
        let contentWidth = max(10, trailing - leading)
        var y: CGFloat = 8
        let spacing: CGFloat = 4

        // Title line
        let titleRowSpacing: CGFloat = 8 // (#cm-128.1) no spinner leads any more, so no 6 pt case
        var x = leading
        let badgeSide = 16 * model.indicatorScale // (cm-128.16)
        let spinnerSide = max(10, 12 * model.indicatorScale) // (cm-128.16)
        let firstLineCenter = model.scaled(12.5) * 0.6 + y

        func place(_ view: NSView, size: NSSize, centerY: CGFloat) {
            guard apply else { return }
            view.frame = NSRect(
                x: x, y: centerY - size.height / 2,
                width: size.width, height: size.height
            )
        }

        if !pinImageView.isHidden {
            let side = model.scaled(9) + 4
            place(pinImageView, size: NSSize(width: side, height: side), centerY: firstLineCenter)
            x += side + titleRowSpacing
        }
        if !muteImageView.isHidden {
            let side = model.scaled(9) + 4
            place(muteImageView, size: NSSize(width: side, height: side), centerY: firstLineCenter)
            x += side + titleRowSpacing
        }
        for view in [mediaAudioView, mediaMicView, mediaCameraView] where !view.isHidden {
            let side = model.scaled(9) + 4
            place(view, size: NSSize(width: side, height: side), centerY: firstLineCenter)
            x += side + titleRowSpacing
        }
        if !statusGlyphButton.isHidden {
            let glyphSize = SidebarRowTaskStatusGlyphButton.occupiedSize(fontScale: model.indicatorScale) // (cm-128.16)
            place(statusGlyphButton, size: glyphSize, centerY: firstLineCenter)
            x += glyphSize.width + titleRowSpacing
        }
        if !compactStatusGlyphView.isHidden {
            // Sits partly in the row's leading padding, with a tighter gap
            // to the title, so the glyph does not push the title far right.
            let side = model.scaled(11)
            x -= SidebarCompactStatusGlyph.leadingPullIn
            place(compactStatusGlyphView, size: NSSize(width: side, height: side), centerY: firstLineCenter)
            x += side + SidebarCompactStatusGlyph.titleSpacing
        }

        x = cloudImageView.layoutLeadingSidebarWorkspaceAccessory(
            minX: x, centerY: firstLineCenter, side: model.scaled(10) + 4, spacing: titleRowSpacing, apply: apply
        )
        // Trailing slot
        let closeHit = max(16, 16 * model.indicatorScale) // (cm-128.16)
        let closeWidth = max(16, closeHit)
        let trailingSpinnerActive = trailingSpinner?.isHidden == false // (#cm-109.3)
        let trailingSlotActive = !trailingBadge.isHidden || trailingSpinnerActive || model.canCloseWorkspace // (#cm-109.3)
        let trailingReserve = SidebarWorkspaceSlotResolution.trailingReserve(
            trailing: restingTrailingMarks.outer, trailingInner: restingTrailingMarks.inner,
            badgeSide: badgeSide, spinnerSide: spinnerSide, closeButtonWidth: closeWidth
        ) // (#cm-128.1)
        let titleMaxX = trailingSlotActive ? (trailing - trailingReserve - titleRowSpacing) : trailing
        let titleWidth = max(10, titleMaxX - x)
        let renameField = renameSession?.field
        let titleHeight = renameField.map { ceil($0.intrinsicContentSize.height) }
            ?? titleView.measuredHeight(width: titleWidth)
        if apply {
            let frame = NSRect(x: x, y: y, width: titleWidth, height: titleHeight)
            if let renameField {
                renameField.frame = frame
            } else {
                titleView.frame = frame
            }
            if trailingSlotActive {
                let slotX = trailing - closeWidth
                closeButton.frame = NSRect(
                    x: slotX, y: firstLineCenter - closeHit / 2, width: closeWidth, height: closeHit
                )
                if !trailingBadge.isHidden {
                    trailingBadge.frame = NSRect(
                        x: trailing - badgeSide, y: firstLineCenter - badgeSide / 2,
                        width: badgeSide, height: badgeSide
                    )
                }
                if let spinner = trailingSpinner, !spinner.isHidden {
                    // cm-128.1: beside the badge when both show on the right, at the edge when alone.
                    let edgeOffset = trailingBadge.isHidden ? 0 : badgeSide + SidebarWorkspaceSlotResolution.trailingMarkGap
                    spinner.frame = NSRect(
                        x: trailing - edgeOffset - spinnerSide, y: firstLineCenter - spinnerSide / 2,
                        width: spinnerSide, height: spinnerSide
                    )
                }
            }
        }
        y += titleHeight // (cm-128.9) badge term dropped from title line height

        // Mark line under title line (cm-128.9, moved from title line; preserves #cm-109.3, #cm-109.7, #cm-128.1, #cm-128.3)
        if model.showsMarkLine {
            y += spacing
            let markLineHeight = max(badgeSide, spinnerSide)
            let markLineCenter = y + markLineHeight / 2
            var lineX = leading
            func placeMark(_ view: NSView, size: NSSize) {
                guard apply else { return }
                view.frame = NSRect(
                    x: lineX, y: markLineCenter - size.height / 2,
                    width: size.width, height: size.height
                )
            }
            if model.settings.notificationBadgePosition == .leading {
                if !leadingBadge.isHidden {
                    placeMark(leadingBadge, size: NSSize(width: badgeSide, height: badgeSide))
                }
                lineX += badgeSide + titleRowSpacing
            }
            // cm-128.9: the Idle word draws where the first mark draws, under both badge settings, centred on the line.
            if apply, !idleWordLabel.isHidden {
                let wordX = leading + badgeSide + titleRowSpacing
                let wordSize = idleWordLabel.sidebarNaturalCellSize
                idleWordLabel.frame = NSRect(
                    x: wordX, y: markLineCenter - wordSize.height / 2,
                    width: min(wordSize.width, max(0, trailing - wordX)), height: wordSize.height
                )
            }
            if let hand = handImageView, !hand.isHidden {
                placeMark(hand, size: NSSize(width: spinnerSide, height: spinnerSide))
                if let outline = handOutlineView, !outline.isHidden {
                    placeMark(outline, size: NSSize(width: spinnerSide, height: spinnerSide))
                }
                lineX += spinnerSide + titleRowSpacing
            }
            if let cache = cacheMarkView, !cache.isHidden { // (cm-128.21) after the hand, before the triangle
                placeMark(cache, size: NSSize(width: spinnerSide, height: spinnerSide))
                if let outline = cacheMarkOutlineView, !outline.isHidden {
                    placeMark(outline, size: NSSize(width: spinnerSide, height: spinnerSide))
                }
                lineX += spinnerSide + titleRowSpacing
            }
            if let triangle = errorTriangleView, !triangle.isHidden {
                placeMark(triangle, size: NSSize(width: spinnerSide, height: spinnerSide))
                if let outline = errorTriangleOutlineView, !outline.isHidden {
                    placeMark(outline, size: NSSize(width: spinnerSide, height: spinnerSide))
                }
                lineX += spinnerSide + titleRowSpacing
            }
            if let spinner = markSpinner, !spinner.isHidden {
                placeMark(spinner, size: NSSize(width: spinnerSide, height: spinnerSide))
                lineX += spinnerSide + titleRowSpacing
            }
            if let waveform = monitoringImageView, !waveform.isHidden {
                placeMark(waveform, size: NSSize(width: spinnerSide, height: spinnerSide))
                lineX += spinnerSide + titleRowSpacing
            }
            y += markLineHeight
        }

        func placeBlock(_ view: SidebarRowTextView) {
            guard !view.isHidden else { return }
            y += spacing
            let height = view.measuredHeight(width: contentWidth)
            if apply {
                view.frame = NSRect(x: leading, y: y, width: contentWidth, height: height)
            }
            y += height
        }

        placeBlock(descriptionView)
        placeBlock(subtitleView)

        if !remoteTargetView.isHidden {
            y += model.latestNotificationText == nil ? 1 : 2
            y += spacing
            let statusSize = remoteStatusView.isHidden ? .zero : remoteStatusView.sidebarNaturalCellSize
            let reconnectSize = remoteReconnectButton.isHidden ? .zero : remoteReconnectButton.intrinsicContentSize
            let rightWidth = statusSize.width + (reconnectSize.width > 0 ? reconnectSize.width + 6 : 0)
            let targetWidth = max(10, contentWidth - rightWidth - 6)
            let lineHeight = max(remoteTargetView.sidebarNaturalCellSize.height, statusSize.height, reconnectSize.height)
            if apply {
                remoteTargetView.frame = NSRect(x: leading, y: y, width: targetWidth, height: lineHeight)
                var rightX = trailing - statusSize.width
                if !remoteReconnectButton.isHidden {
                    rightX = trailing - reconnectSize.width
                    remoteReconnectButton.frame = NSRect(x: rightX, y: y, width: reconnectSize.width, height: lineHeight)
                    rightX -= statusSize.width + 6
                }
                remoteStatusView.frame = NSRect(x: rightX, y: y, width: statusSize.width, height: lineHeight)
            }
            y += lineHeight
        }

        for row in metadataRows where !row.isHidden {
            y += 2
            let height = row.measuredHeight(width: contentWidth)
            if apply { row.frame = NSRect(x: leading, y: y, width: contentWidth, height: height) }
            y += height
        }
        if !metadataToggleButton.isHidden {
            y += 2
            let size = metadataToggleButton.intrinsicContentSize
            if apply {
                metadataToggleButton.frame = NSRect(
                    x: leading, y: y, width: min(size.width, contentWidth), height: size.height
                )
            }
            y += size.height
        }
        for block in markdownBlocks where !block.isHidden {
            y += 3
            let height = block.measuredHeight(width: contentWidth)
            if apply { block.frame = NSRect(x: leading, y: y, width: contentWidth, height: height) }
            y += height
        }
        if !markdownToggleButton.isHidden {
            y += 2
            let size = markdownToggleButton.intrinsicContentSize
            if apply {
                markdownToggleButton.frame = NSRect(
                    x: leading, y: y, width: min(size.width, contentWidth), height: size.height
                )
            }
            y += size.height
        }
        if !logLine.isHidden {
            y += spacing
            let height = logLine.measuredHeight(width: contentWidth)
            if apply { logLine.frame = NSRect(x: leading, y: y, width: contentWidth, height: height) }
            y += height
        }
        if !progressView.isHidden {
            y += spacing
            let height = SidebarRowProgressView.height(
                barHeight: max(3, 3 * model.indicatorScale), // (cm-128.16)
                labelText: model.snapshot.progress?.label,
                labelFont: .systemFont(ofSize: model.scaled(9))
            )
            if apply { progressView.frame = NSRect(x: leading, y: y, width: contentWidth, height: height) }
            y += height
        }

        let visibleBranchLines = branchLines.filter { !$0.isHidden }
        if !visibleBranchLines.isEmpty {
            y += spacing
            var lineX = leading
            if !branchIconView.isHidden {
                let side = model.scaled(9) + 3
                if apply {
                    branchIconView.frame = NSRect(x: leading, y: y, width: side, height: side)
                }
                lineX += side + 3
            }
            let lineWidth = max(10, trailing - lineX)
            for line in visibleBranchLines {
                let height = line.measuredHeight(width: lineWidth)
                if apply { line.frame = NSRect(x: lineX, y: y, width: lineWidth, height: height) }
                y += height + 1
            }
            y -= 1
        }

        let visiblePRs = pullRequestRows.filter { !$0.isHidden }
        if !visiblePRs.isEmpty {
            y += spacing
            for row in visiblePRs {
                let height = row.measuredHeight(width: contentWidth)
                if apply { row.frame = NSRect(x: leading, y: y, width: contentWidth, height: height) }
                y += height + 1
            }
            y -= 1
        }

        let visiblePorts = portButtons.filter { !$0.isHidden }
        if !visiblePorts.isEmpty {
            y += spacing
            var portX = leading
            var lineHeight: CGFloat = 0
            for button in visiblePorts {
                let size = button.intrinsicContentSize
                if portX > leading, portX + size.width > trailing {
                    // Wrap to a new line instead of laying ports past the
                    // row's trailing edge (unbounded growth with many ports).
                    y += lineHeight + 4
                    portX = leading
                    lineHeight = 0
                }
                if apply { button.frame = NSRect(x: portX, y: y, width: size.width, height: size.height) }
                portX += size.width + 4
                lineHeight = max(lineHeight, size.height)
            }
            y += lineHeight
        }

        if !checklistSection.isHidden {
            let height = checklistSection.measuredHeight(width: contentWidth)
            if height > 0 {
                y += spacing
                if apply { checklistSection.frame = NSRect(x: leading, y: y, width: contentWidth, height: height) }
                y += height
            } else if apply {
                // Anchor-only mount (zero-item popover style): the section
                // stays mounted so the open checklist popover keeps its
                // anchor, but it must not reserve any row height — opening
                // the first-item popover previously nudged the row taller.
                // 1pt tall (overlapping the row's bottom padding, drawing
                // nothing): a zero-height view has an empty visibleRect,
                // which NSPopover can refuse to anchor to.
                checklistSection.frame = NSRect(x: leading, y: y, width: contentWidth, height: 1)
            }
        }

        y += 8

        if apply {
            contentContainer.frame = NSRect(x: 0, y: 0, width: width, height: y)
            // Legacy parity: the SwiftUI row applies the group-member indent
            // OUTSIDE the row (padding before TabItemView), so the selection
            // and hover background shift right with the content. Indenting
            // only the content left the full-width highlight hiding the
            // nesting ("can't tell when a workspace is in a group").
            let bgX = outerPad + model.indentPoints(width: width) // (#cm-106)
            backgroundView.frame = NSRect(x: bgX, y: 0, width: max(0, width - outerPad - bgX), height: y)
            // railView is a child of backgroundView, so this frame is in
            // background-local coordinates. The strip runs flush to the
            // leading, top, and bottom edges; the parent's corner mask rounds
            // it. The layer is wider than the visible strip so it can hold the
            // inverse flare, and the mask carves the silhouette out of it.
            railView.frame = NSRect(
                x: 0,
                y: 0,
                width: SidebarWorkspaceRowVisualPalette.accentStripLayerWidth,
                height: y
            )
            // A bare CAShapeLayer defaults to contentsScale 1.0, which would
            // rasterize the concave arc at 1x and upscale it on a Retina display.
            railMaskLayer.contentsScale = window?.backingScaleFactor
                ?? railView.layer?.contentsScale
                ?? 2
            railMaskLayer.frame = railView.bounds
            railMaskLayer.path = SidebarWorkspaceRowVisualPalette.accentStripPath(
                in: railView.bounds,
                bodyWidth: SidebarWorkspaceRowVisualPalette.accentStripWidth,
                flare: SidebarWorkspaceRowVisualPalette.accentStripFlareRadius
            )
            railView.layer?.mask = railMaskLayer
            let indicatorBounds = NSRect(x: 0, y: 0, width: width, height: y)
            let lineInset = dropLineLeadingInset(width: width) // (#cm-106)
            topDropIndicator.position(in: indicatorBounds, at: model.isFirstRow ? 0 : -(model.rowSpacing / 2), leadingInset: lineInset)
            bottomDropIndicator.position(in: indicatorBounds, at: y - SidebarReorderIndicatorView.thickness + model.rowSpacing / 2, leadingInset: lineInset)
            let pillSize = hintPill.fittingPillSize()
            hintPill.frame = NSRect(
                x: width - pillSize.width - 10 + ShortcutHintDebugSettings.clamped(model.settings.sidebarShortcutHintXOffset),
                y: 6 + ShortcutHintDebugSettings.clamped(model.settings.sidebarShortcutHintYOffset),
                width: pillSize.width, height: pillSize.height
            )
        }
        return ceil(y)
    }
}

import AppKit
import Foundation
import OMSCore
import OMSDesign
import SwiftUI

/// The invitation to support OhMyShot with a donation to MMFoundation on Open Collective,
/// shown after sustained usage (`DonationInvite` decides when). Plain non-modal window matching
/// `CommunityInviteWindowController`: Donate opens Open Collective and permanently dismisses,
/// Don't Ask Again permanently dismisses, and Not Now / Escape / close snoozes politely.
public final class DonationInviteWindowController: NSWindowController, NSWindowDelegate {
    public var onDonate: (() -> Void)?
    public var onDismissPermanently: (() -> Void)?
    public var onSnooze: (() -> Void)?
    public var onClose: (() -> Void)?

    private var windowLease: ActiveResources.Lease?
    private var resolved = false

    public init() {
        let window = DonationInviteWindow(
            contentRect: .zero,
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: true
        )
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        // Hidden on screen, read by VoiceOver, which would otherwise say the window has no title.
        window.title = AppIdentity.displayName
        window.isReleasedWhenClosed = false
        // Keep the invitation above ordinary windows, on the Space the person is using when it opens.
        window.level = .floating
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        super.init(window: window)
        let controller = NSHostingController(rootView: DonationInviteView(
            donate: { [weak self] in
                guard let self else { return }
                self.resolved = true
                NSWorkspace.shared.open(DonationInvite.openCollective)
                self.onDonate?()
                self.close()
            },
            dontAskAgain: { [weak self] in
                guard let self else { return }
                self.resolved = true
                self.onDismissPermanently?()
                self.close()
            },
            notNow: { [weak self] in
                self?.close()
            }
        ))
        controller.sizingOptions = [.preferredContentSize]
        window.contentViewController = controller
        window.delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    public func show() {
        if windowLease == nil {
            windowLease = ActiveResources.shared.acquire(.window)
        }
        window?.center()
        showWindow(nil)
        AppActivation.bringForward(window)
    }

    #if DEBUG
    /// For scripted captures: the window as it is shown, but behind the desktop picture, never in front of anyone.
    public func showBehindWallpaper() {
        guard let window else { return }
        if windowLease == nil {
            windowLease = ActiveResources.shared.acquire(.window)
        }
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
        window.center()
        window.orderFront(nil)
    }
    #endif

    public func windowWillClose(_ notification: Notification) {
        if !resolved {
            resolved = true
            onSnooze?()
        }
        windowLease?.end()
        windowLease = nil
        onClose?()
    }
}

/// Closes on Escape: its buttons take no focus, so the window itself is the first responder, and an Escape no button
/// answers stops in its own `cancelOperation`.
private final class DonationInviteWindow: NSWindow {
    override func cancelOperation(_ sender: Any?) {
        close()
    }
}

struct DonationInviteView: View {
    let donate: () -> Void
    let dontAskAgain: () -> Void
    let notNow: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            ZStack(alignment: .bottomTrailing) {
                Image(nsImage: AppActivation.appIcon).resizable().interpolation(.high)
                    .frame(width: 64, height: 64)
                Image(systemName: "heart.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(6)
                    .background(Circle().fill(Color.pink.gradient))
                    .overlay(Circle().stroke(.background, lineWidth: 2))
                    .shadow(color: .black.opacity(0.18), radius: 3, y: 1)
                    .offset(x: 4, y: 4)
            }
            .accessibilityHidden(true)

            VStack(spacing: 6) {
                Text("Support OhMyShot", bundle: .module)
                    .font(.title2.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Text("OhMyShot is free, open-source software made by MMFoundation. If it’s been helpful in your daily work, consider making a donation on Open Collective to help keep it going.", bundle: .module)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .multilineTextAlignment(.center)

            ButtonRow {
                Button(action: dontAskAgain) {
                    Text("Don’t Ask Again", bundle: .module)
                        .frame(maxWidth: .infinity)
                }
                Button(action: notNow) {
                    Text("Not Now", bundle: .module)
                        .frame(maxWidth: .infinity)
                }
                .keyboardShortcut(.cancelAction)
                Button(action: donate) {
                    Text("Donate", bundle: .module)
                        .frame(maxWidth: .infinity)
                }
                .prominentGlassButtonStyle()
                .keyboardShortcut(.defaultAction)
                .help(Text(verbatim: DonationInvite.openCollective.absoluteString))
            }
            .controlSize(.large)
            .padding(.top, 8)
        }
        .padding(.horizontal, 28)
        .padding(.top, 36)
        .padding(.bottom, 24)
        .frame(width: 400)
    }
}

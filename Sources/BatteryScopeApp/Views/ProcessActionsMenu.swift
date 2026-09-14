import BatteryCore
import SwiftUI

/// The ⋯ button at the end of a row: Quit, Force Quit, Show in Finder.
///
/// Takes a slot of fixed width whether or not there is anything to act on, so
/// the figures beside it stay in one column.
struct ProcessActionsButton: View {
    var target: ProcessActions.Target?
    var onAction: () -> Void

    @Environment(\.isOffscreenRender) private var isOffscreenRender

    var body: some View {
        Group {
            if let target {
                if isOffscreenRender {
                    Image(systemName: "ellipsis.circle").foregroundStyle(.secondary)
                } else {
                    Menu {
                        ProcessActionsItems(target: target, onAction: onAction)
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .help("Quit or show \(target.displayName)")
                }
            } else {
                Color.clear
            }
        }
        .frame(width: 18)
    }
}

/// The menu items themselves, shared by the button and the right-click menu.
struct ProcessActionsItems: View {
    var target: ProcessActions.Target
    var onAction: () -> Void

    var body: some View {
        Button("Quit \(target.displayName)") {
            ProcessActions.quit(target)
            onAction()
        }
        Button("Force Quit \(target.displayName)") {
            ProcessActions.forceQuit(target)
            onAction()
        }
        if target.revealURL != nil {
            Divider()
            Button("Show in Finder") { ProcessActions.reveal(target) }
        }
    }
}

extension View {
    /// Right-click a row for the same actions as its ⋯ button.
    func processActionsContextMenu(_ target: ProcessActions.Target?, onAction: @escaping () -> Void) -> some View {
        contextMenu {
            if let target { ProcessActionsItems(target: target, onAction: onAction) }
        }
    }
}

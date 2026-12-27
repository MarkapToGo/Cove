import AppKit
import CoveCore

enum MainMenu {
    static func make() -> NSMenu {
        let bar = NSMenu()

        add(to: bar, "Cove") { menu in
            item(menu, text("About Cove"), #selector(NSApplication.orderFrontStandardAboutPanel(_:)))
            menu.addItem(.separator())
            item(menu, text("Check for Updates…"), #selector(AppDelegate.checkForUpdates(_:)))
            menu.addItem(.separator())
            item(menu, text("Settings…"), #selector(AppDelegate.showSettings(_:)), ",")
            menu.addItem(.separator())
            item(menu, text("Hide Cove"), #selector(NSApplication.hide(_:)), "h")
            item(menu, text("Hide Others"), #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option])
            item(menu, text("Show All"), #selector(NSApplication.unhideAllApplications(_:)))
            menu.addItem(.separator())
            item(menu, text("Quit Cove"), #selector(NSApplication.terminate(_:)), "q")
        }
        add(to: bar, text("File")) { menu in
            item(menu, text("New Window"), #selector(AppDelegate.newWindow(_:)), "n")
            item(menu, text("New Tab"), #selector(AppDelegate.newTab(_:)), "t")
            item(menu, text("New Folder"), #selector(BrowserWindowController.newFolder(_:)), "n", [.command, .shift])
            NewFile.addMenu(to: menu)
            menu.addItem(.separator())
            item(menu, text("Open"), #selector(FolderViewController.openSelection(_:)), "o")
            item(menu, text("Open in New Tab"), #selector(FolderViewController.openInTab(_:)), "o", [.command, .control])
            item(menu, text("Quick Look"), #selector(FolderViewController.toggleQuickLook(_:)), "y")
            item(menu, text("Rename"), #selector(FolderViewController.renameSelection(_:)))
            item(menu, text("Rename Several…"), #selector(BrowserWindowController.openRename(_:)), "r", [.command, .shift])
            item(menu, text("Duplicate"), #selector(FolderViewController.duplicateSelection(_:)), "d")
            item(menu, text("Compress"), #selector(FolderViewController.compressSelection(_:)))
            item(menu, text("Unpack"), #selector(FolderViewController.unpackSelection(_:)))
            item(menu, text("Get Info"), #selector(FolderViewController.showInfo(_:)), "i")
            let tags = NSMenu(title: text("Tags")), tagHolder = NSMenuItem(title: tags.title, action: nil, keyEquivalent: "")
            for tag in Tag.standard {
                let entry = item(tags, tag.name, #selector(FolderViewController.toggleTag(_:)))
                entry.tag = tag.color.rawValue
                entry.image = tag.color.dot
                entry.keepImageVisible()
            }
            tagHolder.submenu = tags
            menu.addItem(tagHolder)
            item(menu, text("Move to Trash"), #selector(FolderViewController.trashSelection(_:)), "\u{8}")
            item(menu, text("Show in Finder"), #selector(FolderViewController.showInFinder(_:)), "r", [.command, .option])
            item(menu, text("Open in Terminal"), #selector(FolderViewController.openTerminal(_:)), "t", [.command, .option])
            menu.addItem(.separator())
            item(menu, text("Save"), #selector(TextEditorController.saveText(_:)), "s")
            item(menu, text("Close"), #selector(NSWindow.performClose(_:)), "w")
            item(menu, text("Close Window"), #selector(BrowserWindowController.closeAllTabs(_:)), "w", [.command, .shift])
        }
        add(to: bar, text("Edit")) { menu in
            item(menu, text("Undo"), #selector(BrowserSplitViewController.undo(_:)), "z")
            item(menu, text("Redo"), #selector(BrowserSplitViewController.redo(_:)), "z", [.command, .shift])
            menu.addItem(.separator())
            item(menu, text("Cut"), #selector(FolderViewController.cut(_:)), "x")
            item(menu, text("Copy"), #selector(FolderViewController.copy(_:)), "c")
            item(menu, text("Copy Path"), #selector(FolderViewController.copyPath(_:)), "c", [.command, .option])
            item(menu, text("Put on Shelf"), #selector(FolderViewController.putOnShelf(_:)), "a", [.command, .option])
            item(menu, text("Paste"), #selector(BrowserWindowController.paste(_:)), "v")
            item(menu, text("Move Copied Items Here"), #selector(BrowserWindowController.pasteMoving(_:)), "v", [.command, .option])
            item(menu, text("Select All"), #selector(NSResponder.selectAll(_:)), "a")
            menu.addItem(.separator())
            item(menu, text("Copy to Other Pane"), #selector(BrowserWindowController.copyToOtherPane(_:)), "c", [.command, .control])
            item(menu, text("Move to Other Pane"), #selector(BrowserWindowController.moveToOtherPane(_:)), "m", [.command, .control])
            menu.addItem(.separator())
            item(menu, text("Filter"), #selector(BrowserWindowController.filterFolder(_:)), "f")
        }
        add(to: bar, text("View")) { menu in
            item(menu, text("as Icons"), #selector(BrowserWindowController.showAsIcons(_:)), "1")
            item(menu, text("as List"), #selector(BrowserWindowController.showAsList(_:)), "2")
            item(menu, text("as Columns"), #selector(BrowserWindowController.showAsColumns(_:)), "3")
            menu.addItem(.separator())
            // The same numbers as in Finder.
            let sorting = NSMenu(title: text("Sort By"))
            for (title, key, number) in [("Name", "name", "1"), ("Kind", "kind", "2"), ("Date Modified", "modified", "5"), ("Size", "size", "6")] {
                item(sorting, text(title), #selector(FolderViewController.sortBy(_:)), number, [.command, .option, .control]).representedObject = key
            }
            let holder = NSMenuItem(title: sorting.title, action: nil, keyEquivalent: "")
            holder.submenu = sorting
            menu.addItem(holder)
            item(menu, text("Larger Icons"), #selector(BrowserWindowController.largerIcons(_:)), "+")
            item(menu, text("Smaller Icons"), #selector(BrowserWindowController.smallerIcons(_:)), "-")
            item(menu, text("Actual Size"), #selector(ScaledWindowController.actualSize(_:)), "0")
            menu.addItem(.separator())
            item(menu, text("Two Panes"), #selector(BrowserWindowController.toggleTwoPanes(_:)), "p", [.command, .control])
            item(menu, text("Shelf"), #selector(BrowserWindowController.openShelf(_:)), "a", [.command, .control])
            item(menu, text("History"), #selector(BrowserWindowController.openHistory(_:)), "y", [.command, .shift])
            item(menu, text("Folder Sizes"), #selector(BrowserWindowController.openFolderSizes(_:)), "s", [.command, .shift])
            item(menu, text("Compare Both Folders"), #selector(BrowserWindowController.compareFolders(_:)), "k", [.command, .control])
            menu.addItem(.separator())
            item(menu, text("Show Hidden Files"), #selector(BrowserWindowController.toggleHiddenFiles(_:)), ".", [.command, .shift])
            item(menu, text("Reload"), #selector(BrowserWindowController.reloadFolder(_:)), "r")
            menu.addItem(.separator())
            item(menu, text("Folder Tree"), #selector(BrowserWindowController.toggleFolderTree(_:)), "t", [.command, .control])
            item(menu, text("Show or Hide Sidebar"), #selector(NSSplitViewController.toggleSidebar(_:)), "s", [.command, .option])
            item(menu, text("Enter Full Screen"), #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control])
        }
        add(to: bar, text("Go")) { menu in
            item(menu, text("Back"), #selector(BrowserWindowController.goBack(_:)), "[")
            item(menu, text("Forward"), #selector(BrowserWindowController.goForward(_:)), "]")
            item(menu, text("Enclosing Folder"), #selector(BrowserWindowController.goUp(_:)), String(UnicodeScalar(NSUpArrowFunctionKey)!))
            item(menu, text("Open Selected Item"), #selector(FolderViewController.openSelection(_:)), String(UnicodeScalar(NSDownArrowFunctionKey)!))
            menu.addItem(.separator())
            item(menu, text("Quick Jump…"), #selector(BrowserWindowController.quickJump(_:)), "k")
            item(menu, text("Edit Path"), #selector(BrowserWindowController.editPath(_:)), "l")
            item(menu, text("Go to Folder…"), #selector(BrowserWindowController.editPath(_:)), "g", [.command, .shift])
            menu.addItem(.separator())
            place(menu, text("Home"), .homeDirectory, "h", [.command, .shift])
            place(menu, text("Desktop"), .desktopDirectory, "d", [.command, .shift])
            place(menu, text("Documents"), .documentsDirectory, "o", [.command, .shift])
            place(menu, text("Downloads"), .downloadsDirectory, "l", [.command, .option])
            item(menu, text("Drives"), #selector(BrowserWindowController.showDrives(_:)), "c", [.command, .shift])
            item(menu, text("Photo Library"), #selector(BrowserWindowController.showPhotos(_:)))
            item(menu, text("Trash"), #selector(BrowserWindowController.showTrash(_:)))
            place(menu, text("Applications"), URL(filePath: "/Applications", directoryHint: .isDirectory), "a", [.command, .shift])
            menu.addItem(.separator())
            item(menu, text("Connect Cloud Storage…"), #selector(BrowserWindowController.connectCloud(_:)))
            item(menu, text("Connect to Server…"), #selector(BrowserWindowController.connectToServer(_:)))
        }
        NSApp.windowsMenu = add(to: bar, text("Window")) { menu in
            item(menu, text("Minimize"), #selector(NSWindow.performMiniaturize(_:)), "m")
            item(menu, text("Zoom"), #selector(NSWindow.performZoom(_:)))
        }
        return bar
    }

    @discardableResult
    private static func add(to bar: NSMenu, _ title: String, _ fill: (NSMenu) -> Void) -> NSMenu {
        let menu = NSMenu(title: title)
        fill(menu)
        let holder = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        holder.submenu = menu
        bar.addItem(holder)
        return menu
    }

    @discardableResult
    private static func item(
        _ menu: NSMenu, _ title: String, _ action: Selector, _ key: String = "",
        _ modifiers: NSEvent.ModifierFlags = .command
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        menu.addItem(item)
        return item
    }

    private static func place(_ menu: NSMenu, _ title: String, _ url: URL, _ key: String, _ modifiers: NSEvent.ModifierFlags) {
        item(menu, title, #selector(BrowserWindowController.goToPlace(_:)), key, modifiers).representedObject = url
    }
}

import AppKit
import UsageCore

/// A menu-bar-only app has no main menu, and without one ⌘C, ⌘V, ⌘X, ⌘A and
/// ⌘Z do nothing in the panel's text fields. The menu is never shown.
@MainActor
enum EditMenu {
    static func install() {
        guard NSApp.mainMenu == nil else { return }
        let main = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: localized("종료", en: "Quit"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)
        let editItem = NSMenuItem()
        let edit = NSMenu(title: localized("편집", en: "Edit"))
        edit.addItem(withTitle: localized("실행 취소", en: "Undo"), action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: localized("실행 복귀", en: "Redo"), action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(withTitle: localized("오려두기", en: "Cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: localized("복사하기", en: "Copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: localized("붙여넣기", en: "Paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: localized("모두 선택", en: "Select All"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        main.addItem(editItem)
        NSApp.mainMenu = main
    }
}

#=======================================================
# Arturo
# Programming Language + Bytecode VM compiler
# (c) 2019-2026 Yanis Zafirópulos
#
# @file: helpers/webview.nim
#=======================================================

#=======================================
# Libraries
#=======================================

import extras/window
import extras/menus

export window, menus

type
    MenuAction* = proc() {.closure.}

    MenuItemKind* = enum
        NormalItem
        SeparatorItem
        SubmenuItem

    MenuItem* = ref object
        case kind*: MenuItemKind
        of NormalItem:
            label*: string
            enabled*: bool
            checked*: bool
            action*: MenuAction
        of SeparatorItem:
            discard
        of SubmenuItem:
            submenuLabel*: string
            submenu*: Menu

    Menu* = ref object
        title*: string
        items*: seq[MenuItem]

#=======================================
# Methods
#=======================================

proc isMaximized*(w: Window): bool =
    is_maximized_window(w)

proc isMinimized*(w: Window): bool =
    is_minimized_window(w)

proc isVisible*(w: Window): bool =
    is_visible_window(w)

proc isFullscreen*(w: Window): bool =
    is_fullscreen_window(w)

proc getSize*(w: Window): WindowSize =
    get_window_size(w)

proc setSize*(w: Window, sz: WindowSize) =
    set_window_size(w, sz)

proc getMinSize*(w: Window): WindowSize =
    get_window_min_size(w)

proc setMinSize*(w: Window, sz: WindowSize) =
    set_window_min_size(w, sz)

proc getMaxSize*(w: Window): WindowSize =
    get_window_max_size(w)

proc setMaxSize*(w: Window, sz: WindowSize) =
    set_window_max_size(w, sz)

proc getPosition*(w: Window): WindowPosition =
    get_window_position(w)

proc setPosition*(w: Window, pos: WindowPosition) =
    set_window_position(w, pos)

proc center*(w: Window) =
    center_window(w)

proc maximize*(w: Window) =
    if not w.isMaximized():
        maximize_window(w)

proc unmaximize*(w: Window) =
    if w.isMaximized():
        unmaximize_window(w)

proc minimize*(w: Window) =
    if not w.isMinimized():
        minimize_window(w)

proc unminimize*(w: Window) =
    if w.isMinimized():
        unminimize_window(w)

proc show*(w: Window) =
    if not w.isVisible():
        show_window(w)

proc hide*(w: Window) =
    if w.isVisible():
        hide_window(w)

proc fullscreen*(w: Window) =
    if not w.isFullscreen():
        fullscreen_window(w)

proc unfullscreen*(w: Window) =
    if w.isFullscreen():
        unfullscreen_window(w)

proc topmost*(w: Window) =
    set_topmost_window(w)

proc untopmost*(w: Window) =
    unset_topmost_window(w)

proc setFocused*(w: Window, f: bool) =
    set_focused_window(w, f)

proc isFocused*(w: Window): bool =
    is_focused_window(w)

proc makeBorderless*(w: Window) =
    make_borderless_window(w)

proc setClosable*(w: Window, c: bool) =
    set_closable_window(w, c)

proc isClosable*(w: Window): bool =
    is_closable_window(w)

proc setMaximizable*(w: Window, m: bool) =
    set_maximizable_window(w, m)

proc isMaximizable*(w: Window): bool =
    is_maximizable_window(w)

proc setMinimizable*(w: Window, m: bool) =
    set_minimizable_window(w, m)

proc isMinimizable*(w: Window): bool =
    is_minimizable_window(w)

#---------------------

# the actions of the current menus - each item's
# userData is its index here (+1, so that it's never nil)
var menuActions: seq[MenuAction]

proc menuCallbackWrapper(userData: pointer) {.cdecl.} =
    let idx = cast[int](userData) - 1
    if idx >= 0 and idx < menuActions.len:
        menuActions[idx]()

proc newMenu*(title: string = ""): Menu =
    result = Menu(
        title: title,
        items: @[]
    )

proc addItem*(menu: Menu, label: string, action: MenuAction = nil): MenuItem =
    result = MenuItem(
        kind: NormalItem,
        label: label,
        enabled: true,
        checked: false,
        action: action
    )
    menu.items.add(result)

proc addSeparator*(menu: Menu): MenuItem =
    result = MenuItem(kind: SeparatorItem)
    menu.items.add(result)

proc addSubmenu*(menu: Menu, label: string, submenu: Menu): MenuItem =
    result = MenuItem(
        kind: SubmenuItem,
        submenuLabel: label,
        submenu: submenu
    )
    menu.items.add(result)

proc enable*(item: MenuItem) =
    if item.kind == NormalItem:
        item.enabled = true

proc disable*(item: MenuItem) =
    if item.kind == NormalItem:
        item.enabled = false

proc check*(item: MenuItem) =
    if item.kind == NormalItem:
        item.checked = true

proc uncheck*(item: MenuItem) =
    if item.kind == NormalItem:
        item.checked = false

proc toMenuObj(menu: Menu): ptr MenuObj =
    result = create_menu(menu.title.cstring)

    for item in menu.items:
        case item.kind
        of NormalItem:
            let cItem = add_menu_item(result, item.label.cstring,
                if item.action != nil: menuCallbackWrapper else: nil)

            if item.action != nil:
                menuActions.add(item.action)
                cItem.userData = cast[pointer](menuActions.len)

            # items without an action, are disabled
            set_menu_item_enabled(cItem, item.enabled and item.action != nil)
            set_menu_item_checked(cItem, item.checked)

        of SeparatorItem:
            discard add_menu_separator(result)

        of SubmenuItem:
            discard add_submenu(result, item.submenuLabel.cstring, toMenuObj(item.submenu))

proc setMenus*(w: Window, menus: openArray[Menu]) =
    if menus.len == 0:
        return

    menuActions.setLen(0)

    var cMenus = newSeq[ptr MenuObj](menus.len)
    for i, menu in menus:
        cMenus[i] = toMenuObj(menu)

    set_window_menu(w, cast[ptr ptr MenuObj](addr cMenus[0]), cMenus.len.csize_t)

    # the native menus have been created,
    # so we don't need these anymore
    for cMenu in cMenus:
        free_menu(cMenu)

proc removeMenuBar*(w: Window) =
    remove_window_menu(w)
    menuActions.setLen(0)

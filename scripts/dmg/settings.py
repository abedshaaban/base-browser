# The disk image's window, for dmgbuild (scripts/make-dmg.sh passes `app`, `icon` and `background`).
# Base on the left and Applications on the right, where background.html leaves room for them, in a
# 640 × 400 window with no toolbar, sidebar or status bar.

files = [(defines["app"], "Base.app")]  # noqa: F821 (dmgbuild provides `defines`)
symlinks = {"Applications": "/Applications"}
hide_extensions = ["Base.app"]
icon = defines.get("icon") or None  # noqa: F821
background = defines["background"]  # noqa: F821 (background@2x.png beside it is picked up too)

filesystem = "HFS+"
format = "ULFO"

# The window's size includes Finder's 32-point title bar; 432 leaves the picture's full 400 below it.
window_rect = ((200, 160), (640, 432))
default_view = "icon-view"
icon_size = 128
text_size = 13
icon_locations = {
    "Base.app": (170, 184),
    "Applications": (470, 184),
}

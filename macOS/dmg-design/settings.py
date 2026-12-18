# How the .dmg window looks, for dmgbuild (see ../release.sh).
# The picture is drawn in "Sonora DMG.pcraft"; hide its "PREVIEW ONLY" group before exporting background@2x.png.
import dmgbuild.core

# dmgbuild also stores a second link to the picture, which Finder in macOS 26 can't follow: it then shows no picture.
dmgbuild.core.Bookmark.for_file = staticmethod(lambda path: None)

app = defines["app"]
format = "UDZO"
files = [app]
symlinks = {"Applications": "/Applications"}
icon = defines["icon"]

background = defines["background"]
window_rect = ((240, 220), (660, 452))  # 32 of it is the title bar
default_view = "icon-view"
show_toolbar = show_sidebar = show_status_bar = show_tab_view = show_pathbar = False

icon_size = 128
# Finder writes the names in black, which can't be seen here. The white ones are part of the picture, just below,
# so Finder's are kept as small as it allows.
text_size = 10
icon_locations = {"Sonora.app": (176, 195), "Applications": (484, 195)}

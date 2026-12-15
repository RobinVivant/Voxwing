"""Finder window for the drag-to-install image. Evaluated by dmgbuild."""
import os

app = os.environ["VOXWING_RELEASE_APP"]
files = [app]
symlinks = {"Applications": "/Applications"}
icon = os.path.join(app, "Contents/Resources/AppIcon.icns")
background = os.path.abspath("assets/installer.png")
window_rect = ((160, 140), (640, 408))
icon_size = 114
text_size = 14
icon_locations = {"Voxwing.app": (158, 219), "Applications": (482, 219)}
# Do not set Finder flags on the app. Those attributes break strict code signing checks.
show_icon_preview = False
show_toolbar = False
show_status_bar = False
show_sidebar = False
format = "ULFO"
filesystem = "HFS+"

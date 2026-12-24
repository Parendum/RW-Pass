"""Finder layout for dmgbuild. Coordinates in points match dmg-background.swift."""

format = "UDZO"
files = [(defines["app"], "RW Pass.app")]
symlinks = {"Applications": "/Applications"}
icon = defines["app"] + "/Contents/Resources/AppIcon.icns"
background = defines["background"]
window_rect = ((170, 110), (720, 480))
icon_size = 112
text_size = 14
icon_locations = {"RW Pass.app": (188, 215), "Applications": (532, 215)}
hide_extensions = ["RW Pass.app"]

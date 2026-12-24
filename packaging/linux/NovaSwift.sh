#!/bin/sh
# Fixes the working directory: Steam launches Non-Steam games from odd cwds.
here="$(dirname "$(readlink -f "$0")")"
cd "$here" || exit 1

# A .desktop file can't point next to itself (%k only expands in desktop launchers, so Steam shortcuts did nothing).
# Rewrite with absolute paths when the install moves; best effort.
write_desktop() {
  # Exec quoting: " ` $ \ need a backslash, doubled by string escaping; % is a field code.
  esc=$(printf '%s' "$here" | sed -e 's/\\/\\\\\\\\/g' -e 's/["`$]/\\\\&/g' -e 's/%/%%/g')
  pesc=$(printf '%s' "$here" | sed 's/\\/\\\\/g')   # Path=/Icon= are plain strings: \ only
  entry="[Desktop Entry]
Type=Application
Name=NOVA Swift
Comment=EV Nova engine port (bring your own EV Nova data)
Exec=\"$esc/NovaSwift.sh\"
Path=$pesc
Icon=$pesc/novaswift.png
Terminal=false
Categories=Game;"
  for f in "$here/novaswift.desktop" "${XDG_DATA_HOME:-$HOME/.local/share}/applications/novaswift.desktop"; do
    [ "$(cat "$f" 2>/dev/null)" = "$entry" ] && continue
    mkdir -p "$(dirname "$f")" 2>/dev/null && printf '%s\n' "$entry" > "$f" 2>/dev/null && chmod 755 "$f" 2>/dev/null
  done
}
write_desktop || true

exec "$here/NovaSwift.x86_64" "$@"

#!/bin/sh
# SPDX-FileCopyrightText: 2019-Present Contributors to FluffyChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# Adds LegacyChat to this user's applications menu, pointing at the folder
# this script is in. Run it again after moving that folder. To remove the
# entry, run it with --remove.
set -eu

app_id=io.github.ljlongwing.legacychat
here=$(cd "$(dirname "$0")" && pwd)
data_home=${XDG_DATA_HOME:-$HOME/.local/share}
entry="$data_home/applications/$app_id.desktop"
icon="$data_home/icons/hicolor/256x256/apps/$app_id.png"

if [ "${1:-}" = "--remove" ]; then
    rm -f "$entry" "$icon"
    echo "Removed LegacyChat from the applications menu."
    exit 0
fi

mkdir -p "$(dirname "$entry")" "$(dirname "$icon")"
cp "$here/$app_id.png" "$icon"
cat > "$entry" <<ENTRY
[Desktop Entry]
Type=Application
Name=LegacyChat
Comment=One inbox for Matrix and your other networks
Exec="$here/legacychat"
Icon=$app_id
Terminal=false
Categories=Network;InstantMessaging;Chat;
StartupWMClass=$app_id
ENTRY
command -v update-desktop-database > /dev/null && update-desktop-database "$data_home/applications" || true
echo "Added LegacyChat to the applications menu."

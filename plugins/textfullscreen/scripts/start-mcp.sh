#!/bin/sh
# Finds the TextFullScreen app and runs the MCP server inside it.
#
# Looks at $TEXTFULLSCREEN_APP if it's set, then in the Applications folders, then for the newest
# copy Spotlight knows of, such as one built in Xcode. Standard output belongs to the MCP server,
# so everything said here goes to standard error.

helper="Contents/Helpers/textfullscreen"
found_app=""

start() {
    [ -d "$1" ] || return 0
    found_app="$1"
    if [ -x "$1/$helper" ]; then exec "$1/$helper" mcp; fi
}

if [ "$(uname)" != "Darwin" ]; then
    echo "TextFullScreen's MCP server runs only on a Mac." >&2
    exit 1
fi

if [ -n "$TEXTFULLSCREEN_APP" ]; then
    # Chosen by hand, so no other copy is used instead
    start "$TEXTFULLSCREEN_APP"
else
    start "/Applications/TextFullScreen.app"
    start "$HOME/Applications/TextFullScreen.app"
    newest=$(
        mdfind "kMDItemCFBundleIdentifier == 'fatpiggy121.TextFullScreen'" 2>/dev/null | grep -v "/\.Trash/" |
        while IFS= read -r app; do
            [ -x "$app/$helper" ] && printf '%s\t%s\n' "$(stat -f %m "$app/$helper")" "$app"
        done | sort -rn | head -n 1 | cut -f 2-
    )
    [ -n "$newest" ] && start "$newest"
fi

if [ -n "$found_app" ]; then
    echo "$found_app has no command-line tool. Update TextFullScreen to version 1.015 or later." >&2
elif [ -n "$TEXTFULLSCREEN_APP" ]; then
    echo "There's no app at TEXTFULLSCREEN_APP: $TEXTFULLSCREEN_APP" >&2
else
    echo "TextFullScreen isn't on this Mac. Get version 1.015 or later from https://github.com/coconut-hkust/TextFullScreen/releases and move it to Applications." >&2
fi
exit 1

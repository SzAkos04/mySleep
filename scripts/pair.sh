#!/bin/sh
# Pairs mySleep with the server, from the Mac (the server has no page to pair from):
#   scripts/pair.sh --create <name>    # the first time: makes the profile (api/scripts/pair.mjs)
#   scripts/pair.sh [name-or-id]       # a profile there is (the only one, if no name)
# Prints the link and copies it: paste it on the iPhone (Universal Clipboard: Notes, Messages) and
# tap it; the app asks nothing, it is paired. Pairing again replaces the old pairing. The token is
# kept in the iPhone's Keychain, which the weekly reinstall does not touch.
set -eu
args=""
for a in "$@"; do args="$args '$(printf '%s' "$a" | sed "s/'/'\\\\''/g")'"; done
link=$(ssh szakos@csodabogar2 "cd ~/mySleep && docker compose exec -T api node scripts/pair.mjs$args")
printf '%s\n' "$link"
printf '%s' "$link" | pbcopy
echo "(copied)"

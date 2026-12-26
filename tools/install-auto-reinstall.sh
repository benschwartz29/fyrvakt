#!/bin/zsh
# install-auto-reinstall.sh: turns on (or off) the automatic weekly renewal of
# the free-account iPhone and Apple Watch apps.
#
# Fills in com.benschwartz.instinct.autoreinstall.plist, puts it in
# ~/Library/LaunchAgents and loads it, so tools/auto-reinstall.sh runs right
# away, at every login, and every 4 hours.
#
# Usage: install-auto-reinstall.sh               install, or update after moving the project
#        install-auto-reinstall.sh --uninstall   stop it and remove the LaunchAgent

emulate -R zsh
setopt nounset pipefail

export PATH="/usr/bin:/bin:/usr/sbin:/sbin"

LABEL="com.benschwartz.instinct.autoreinstall"
TOOLS="${0:A:h}"
SCRIPT="$TOOLS/auto-reinstall.sh"
TEMPLATE="$TOOLS/$LABEL.plist"
AGENT="$HOME/Library/LaunchAgents/$LABEL.plist"
DOMAIN="gui/$(id -u)"

xml_escape() {
  local s=$1
  s=${s//\&/&amp;}
  s=${s//\</&lt;}
  s=${s//\>/&gt;}
  print -r -- "$s"
}

case ${1:-} in
  --uninstall)
    launchctl bootout "$DOMAIN/$LABEL" 2>/dev/null
    rm -f "$AGENT"
    print -r -- "Automatic renewal is off."
    print -r -- "The log (~/Library/Logs/InstinctAutoReinstall.log) and ~/Library/Application Support/InstinctAutoReinstall are kept; delete them yourself if you like."
    exit 0 ;;
  "") ;;
  *)
    print -u2 -r -- "Usage: ${0:t} [--uninstall]"
    exit 2 ;;
esac

if [[ ! -f $SCRIPT || ! -f $TEMPLATE ]]; then
  print -u2 -r -- "Can't find auto-reinstall.sh and its LaunchAgent template next to this script ($TOOLS)."
  exit 1
fi
chmod +x "$SCRIPT"
mkdir -p "${AGENT:h}" "$HOME/Library/Logs" || exit 1

# Fill in the template. Paths may contain spaces; plist strings don't mind,
# but &, < and > need escaping.
content=$(<"$TEMPLATE")
content=${content//__SCRIPT__/$(xml_escape "$SCRIPT")}
content=${content//__HOME__/$(xml_escape "$HOME")}

tmp="$AGENT.tmp"
print -r -- "$content" > "$tmp" || exit 1
if ! plutil -lint "$tmp" >/dev/null; then
  plutil -lint "$tmp" >&2
  rm -f "$tmp"
  print -u2 -r -- "The filled-in LaunchAgent isn't a valid plist; nothing was changed."
  exit 1
fi
mv -f "$tmp" "$AGENT" || exit 1

# Reload: unload any older copy (fine if there isn't one), make sure it isn't
# disabled, then load it. RunAtLoad starts the first check straight away.
launchctl bootout "$DOMAIN/$LABEL" 2>/dev/null
launchctl enable "$DOMAIN/$LABEL"
loaded=0
for attempt in 1 2 3; do
  if launchctl bootstrap "$DOMAIN" "$AGENT" 2>/dev/null; then
    loaded=1
    break
  fi
  sleep 1   # bootout can take a moment to finish
done
if (( ! loaded )); then
  launchctl bootstrap "$DOMAIN" "$AGENT"   # once more, showing the error
  print -u2 -r -- "Couldn't load $AGENT."
  exit 1
fi
launchctl enable "$DOMAIN/$LABEL"

print -r -- "Automatic renewal is on: it checks now, at every login and every 4 hours."
print -r -- "Log: ~/Library/Logs/InstinctAutoReinstall.log"
print -r -- "If you move the project folder, run this again."

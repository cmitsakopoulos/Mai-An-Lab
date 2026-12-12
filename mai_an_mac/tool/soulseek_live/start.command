#!/bin/zsh
set -eu
umask 077
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
tool_dir="${0:A:h}"
runtime="$HOME/Library/Application Support/MaiAn-Companion-Live/venv/bin/python"
print "Mai An Preview · Public Soulseek via Mac Companion"
print "Modified Soulseek.NET by JP Dillingham · GPLv3 with additional terms"
print "1  Outbound only through the Mac VPN (works with reachable peers)"
print "2  Mac VPN with a provider-assigned forwarded TCP port"
read -r "mode?Choose 1 or 2: "
active_vpn=$(/sbin/route -n get 1.1.1.1 | /usr/bin/awk '/interface:/ {print $2}')
if [[ "$active_vpn" != utun<-> ]]; then
  print -u2 "Connect your intended Mac VPN first. This session is offline."
  exit 1
fi
print "Using VPN interface $active_vpn."
share_args=()
print "Sharing defaults to the generated preview tone."
read -r "pick?Choose a Mac folder of audio to share for this run? [y/N] "
if [[ "$pick" == [yY] ]]; then
  selected=$(/usr/bin/osascript -e 'POSIX path of (choose folder with prompt "Share audio from this folder while the Soulseek session is online")') || exit 1
  share_args=(--share-folder "$selected")
fi
case "$mode" in
  1) exec "$runtime" "$tool_dir/serve.py" --interface "$active_vpn" --outbound-only "${share_args[@]}" ;;
  2) read -r "port?TCP port assigned by your VPN provider: "
     exec "$runtime" "$tool_dir/serve.py" --interface "$active_vpn" --port "$port" "${share_args[@]}" ;;
  *) print -u2 "No session selected."; exit 1 ;;
esac

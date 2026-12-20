#!/bin/bash
# Double-click me: connects a Gmail account to the new MailVault. Nothing in Gmail changes by it. It can be run again at any
# time: to connect another account, or the same one anew.
cd "$(dirname "$0")" || exit 1
export PATH="/opt/homebrew/bin:/usr/local/bin:$HOME/.elan/bin:$PATH"
export MAILVAULT_ORIGIN="${MAILVAULT_ORIGIN:-https://vault.example.com}"
MV=lean/.lake/build/bin/mvault
FILES="${MAILVAULT_DOWNLOADS:-$HOME/Downloads}"
clear 2>/dev/null
end() { printf '\n%s\n\nYou can close this window.\n' "$1"; exit "${2:-0}"; }

printf 'Connect my Gmail to the new MailVault (%s)\nNothing in Gmail changes until you turn that on in Settings.\n' "${MAILVAULT_ORIGIN#https://}"
[ -x "$MV" ] || (cd lean && lake build mvault >/dev/null 2>&1) || end "This could not be built on this Mac. Tell Claude." 1

# Whether the new vault takes this Mac's sign-in, asked of the vault itself (as in Import my mail)
taken() {
  local t code
  t=$(cloudflared access token -app="$MAILVAULT_ORIGIN" 2>/dev/null) || return 1
  code=$(printf 'header = "cf-access-token: %s"\n' "$t" | curl -s -m 20 -o /dev/null -w '%{http_code}' -K - "$MAILVAULT_ORIGIN/api/vault")
  [ "$code" = 200 ]
}
case "$MAILVAULT_ORIGIN" in https://*)
  command -v cloudflared >/dev/null || end "This Mac lacks cloudflared. Install it with: brew install cloudflared" 1
  if ! taken; then
    find "$HOME/.cloudflared" -maxdepth 1 -type f \( -name "${MAILVAULT_ORIGIN#https://}-*-token" -o -name '*.cloudflareaccess.com-org-token' \) -delete 2>/dev/null
    echo; echo "A browser page opens now, to sign in to the new vault. Use GitHub if it asks."
    cloudflared access login --quiet "$MAILVAULT_ORIGIN" >/dev/null || end "The sign-in was not completed. Open this file again to try once more." 1
    taken || end "The new vault does not take this sign-in. Tell Claude." 1
  fi ;;
esac

# The newest file Google gave for a "Desktop app" client; its name begins with client_secret
newest() {
  /usr/bin/python3 -I - "$FILES" <<'P'
import glob, json, os, sys
def good(f):
    try: return "client_secret" in json.load(open(f)).get("installed", {})
    except Exception: return False
fs = [f for f in glob.glob(os.path.join(sys.argv[1], "client_secret*.json")) if good(f)]
print(max(fs, key=os.path.getmtime) if fs else "")
P
}
file=$(newest)
if [ -z "$file" ]; then
  cat <<'T'

Google needs to know this vault as a "Desktop app" first. This is done once:

  1. A Google page opens. Sign in as the Gmail account you want to connect.
  2. At the top, choose the project your old MailVault uses, if it is there. Otherwise make a new one,
     with the audience "Personal" if Google offers it.
  3. Choose "Create client", then the type "Desktop app", give it any name, and press Create.
  4. Press "Download JSON" before you close that box. Leave the file in Downloads.
T
  read -r -p "
Press Return to open the page: " _
  [ -n "${MAILVAULT_NO_BROWSER:-}" ] || open "https://console.cloud.google.com/auth/clients"
  while [ -z "$file" ]; do
    read -r -p "Press Return here when the file is in Downloads (or type q to stop): " a || end "Nothing was connected." 1
    [ "$a" = q ] && end "Nothing was connected. Open this file again when you like."
    file=$(newest)
    [ -n "$file" ] || echo "There is no such file in Downloads yet. It is called client_secret_….json, and only a \"Desktop app\" client's will do."
  done
fi
echo; echo "Using ${file##*/}"
echo "Your NEW vault's passphrase comes next; it is not shown as you type. Then Google's page opens: sign in, and tick the box that lets it read and change mail."
out=$("$MV" ${MAILVAULT_STDIN:+--stdin} gmail connect --client "$file"); code=$?
say() { printf '%s' "$out" | /usr/bin/python3 -I -c 'import json,sys
try: print(json.load(sys.stdin).get(sys.argv[1], ""))
except Exception: print("")' "$1"; }
if [ $code = 0 ]; then
  end "Connected: $(say connected). New mail there is fetched every five minutes.

The file from Google is of no more use to you. You can delete it: ${file##*/}"
fi
echo; say advice
echo
echo "If Google said the Gmail API is off, turn it on for that project here, wait a minute, and open this file again:"
echo "https://console.cloud.google.com/apis/library/gmail.googleapis.com"
end "Nothing was connected." 1

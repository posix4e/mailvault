#!/bin/bash
# Double-click this in Finder. It brings the mail of today's MailVault into the new one: signs in where that is needed, tries
# a thousand messages, says how long all of it would take, and asks before it starts. Opened again, it goes on where it was.
cd "$(dirname "$0")" || exit 1
export PATH="/opt/homebrew/bin:/usr/local/bin:$HOME/.elan/bin:$PATH"
export MAILVAULT_ORIGIN="${MAILVAULT_ORIGIN:-https://vault.example.com}"
MV=lean/.lake/build/bin/mvault
OLD=(); [ -n "${MAILVAULT_OLD:-}" ] && OLD=(--from "$MAILVAULT_OLD")
LAST=migrate/last; mkdir -p "$LAST"   # counts and times alone, so that Claude can read how it went
clear 2>/dev/null
end() { printf '\n%s\n\nYou can close this window.\n' "$1"; exit "${2:-0}"; }
said() { /usr/bin/python3 -I -c 'import json,sys
try: print(json.load(open(sys.argv[1])).get("advice","It stopped."))
except Exception: print("It stopped.")' "$1"; }

printf 'Import my mail: from today'"'"'s MailVault into the new one (%s)\nToday'"'"'s is only read. Nothing in it changes.\n\n' "${MAILVAULT_ORIGIN#https://}"
[ -x "$MV" ] || (cd lean && lake build mvault >/dev/null 2>&1) || end "The import could not be built on this Mac. Tell Claude." 1
for p in node cloudflared; do command -v "$p" >/dev/null || end "This Mac lacks $p. Install it with: brew install $p" 1; done
echo "1. Signing in to today's MailVault"
"$MV" import --sign-in ${OLD[@]+"${OLD[@]}"} > "$LAST/sign-in.json" || end "$(said "$LAST/sign-in.json")" 1
echo "   Signed in."

# Whether the new vault takes this Mac's sign-in, asked of the vault itself: cloudflared goes by the date alone, and a
# sign-in that was ended early has a good date. The token is not put on a command line.
taken() {
  local t code
  t=$(cloudflared access token -app="$MAILVAULT_ORIGIN" 2>/dev/null) || return 1
  code=$(printf 'header = "cf-access-token: %s"\n' "$t" | curl -s -m 20 -o /dev/null -w '%{http_code}' -K - "$MAILVAULT_ORIGIN/api/vault")
  [ "$code" = 200 ]
}
# After today's: getting in there can need a sign-out, and Cloudflare's ends every sign-in at once.
case "$MAILVAULT_ORIGIN" in https://*)
  echo; echo "Signing in to the new vault"
  if ! taken; then
    # what is kept is no good any more, and cloudflared would hand out the same again
    find "$HOME/.cloudflared" -maxdepth 1 -type f \( -name "${MAILVAULT_ORIGIN#https://}-*-token" -o -name '*.cloudflareaccess.com-org-token' \) -delete 2>/dev/null
    echo "   A browser page opens now. Sign in with GitHub if it asks."
    cloudflared access login --quiet "$MAILVAULT_ORIGIN" >/dev/null || end "The sign-in was not completed. Open this file again to try once more." 1
    taken || end "The new vault does not take this sign-in. Tell Claude. Nothing was imported." 1
  fi
  echo "   Signed in." ;;
esac

if [ ! -s "$LAST/begun" ]; then
  echo; echo "2. Trying 1,000 messages from all the years. Nothing is sent. This takes a few minutes."
  "$MV" import --try "${MAILVAULT_TRY:-1000}" ${OLD[@]+"${OLD[@]}"} > "$LAST/try.json" 2>/dev/null || end "$(said "$LAST/try.json")" 1
  /usr/bin/python3 -I - "$LAST/try.json" <<'P' || end "Some of these messages could not be read, so it is better to wait. Tell Claude: the numbers are kept for it." 1
import json, sys
t = json.load(open(sys.argv[1])); e = t["estimate"]
print(f"   Tried {t['tried']:,}, of {t['inTodaysVault']:,} in today's vault. Could not be read: {t['unreadable']}.")
print(f"   All of it: {e['toDownload']} to fetch and {e['toUpload']} to send.")
print(f"   Reading and sealing: {e['readingAndSealing']}. Sending depends on your connection, and can take much longer.")
sys.exit(0 if t["unreadable"] * 100 <= t["tried"] else 1)
P
  echo; read -r -p "3. Start the import now? Type y and press Return, or just Return to leave it for later: " yes
  [ "$yes" = y ] || [ "$yes" = Y ] || end "Nothing was imported. Open this file again when you like."
  date > "$LAST/begun"
else
  echo; echo "Going on where it was, begun $(cat "$LAST/begun")."
fi

echo; echo "Now your NEW vault's passphrase. It is not shown as you type."
"$MV" import ${OLD[@]+"${OLD[@]}"} > "$LAST/import.json"
code=$?
if [ $code = 0 ]; then
  /usr/bin/python3 -I - "$LAST/import.json" <<'P'
import json, sys
a = json.load(open(sys.argv[1]))["everything"]; n = lambda f: sum(x["n"] for x in a if f(x))
print(f"\nDone. {n(lambda x: x['taken']):,} messages are in the new vault" + (f", {n(lambda x: x['why'] == 'headers-only'):,} of them only as headers" if n(lambda x: x["why"] == "headers-only") else "") + ".")
lost = n(lambda x: not x["taken"] and x["why"] != "left")
if lost: print(f"{lost:,} could not be brought. Tell Claude: the reasons are kept for it.")
P
  end "Open this file again any time to bring what came since."
fi
end "$(said "$LAST/import.json")" 1

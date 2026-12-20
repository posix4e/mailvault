#!/bin/bash
# Double-click me: lets the new MailVault send from the domains whose mail it receives. Only the passphrase is asked.
# Cloudflare's "Email preview", which would keep the text of sent mail for a week, was seen to be off for each of them
# on 2026-12-18 (through Cloudflare's API); running this says so (`--preview-off`). Nothing is sent by this. It can be
# run again at any time.
cd "$(dirname "$0")" || exit 1
export PATH="/opt/homebrew/bin:/usr/local/bin:$HOME/.elan/bin:$PATH"
export MAILVAULT_ORIGIN="${MAILVAULT_ORIGIN:-https://vault.example.com}"
MV=lean/.lake/build/bin/mvault
# the domains whose mail is routed to the vault: one placeholder, which the map scripts/own reads fills in
DOMAINS=(YOUR_SEND_DOMAINS)
clear 2>/dev/null
end() { printf '\n%s\n\nYou can close this window.\n' "$1"; exit "${2:-0}"; }

printf 'Turn on sending in the new MailVault (%s), from:\n  %s\n' "${MAILVAULT_ORIGIN#https://}" "${DOMAINS[*]}"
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

echo
echo "Type your NEW vault's passphrase and press Return. It is not shown as you type. Nothing else is asked."
echo
out=$("$MV" ${MAILVAULT_STDIN:+--stdin} sending "${DOMAINS[@]}" --preview-off); code=$?
say() { printf '%s' "$out" | /usr/bin/python3 -I -c 'import json,sys
try: print(json.load(sys.stdin).get(sys.argv[1], ""))
except Exception: print("")' "$1"; }
[ $code = 0 ] && end "Sending is on for ${DOMAINS[*]}.

Next: in MailVault, write to yourself from one of them, and see it arrive and show in Sent."
echo; say advice
end "Nothing was changed." 1

#!/bin/bash
# Double-click me: gives the new MailVault the key that lets it send notifications through Apple. The key is tried with
# Apple first, and is neither shown nor kept anywhere but in the vault's secrets at Cloudflare.
cd "$(dirname "$0")" || exit 1
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH" CLOUDFLARE_ACCOUNT_ID=YOUR_CLOUDFLARE_ACCOUNT_ID
FILES="${MAILVAULT_DOWNLOADS:-$HOME/Downloads}"
clear 2>/dev/null
end() { printf '\n%s\n\nYou can close this window.\n' "$1"; exit "${2:-0}"; }
command -v node >/dev/null || end "This Mac lacks node. Install it with: brew install node" 1
echo "Add Apple's notification key to the new MailVault"

# Newest first. Apple names its App Store Connect keys the same way, so each is tried and not guessed at.
good=""
while IFS= read -r f; do
  [ -n "$f" ] || continue
  id=$(basename "$f" .p8); id=${id#AuthKey_}; id=${id%% *}
  echo "Trying $(basename "$f") with Apple..."
  case "$(node scripts/apple-key.mjs "$f" "$id")" in
    ok) good="$f"; break ;;
    refused) echo "   Apple does not take this one for notifications. It may be a key for something else." ;;
    *) end "Apple could not be reached. Check the connection, and open this file again." 1 ;;
  esac
done < <(ls -t "$FILES"/AuthKey_*.p8 2>/dev/null)
[ -n "$good" ] || end "There is no key for notifications in Downloads. Its name is AuthKey_ with ten letters and digits, then .p8." 1

echo "   Apple takes it."
read -r -p "Give it to the new MailVault now? Type y and press Return: " yes
[ "$yes" = y ] || [ "$yes" = Y ] || end "Nothing was changed."
printf '%s' "$id" | npx wrangler secret put APNS_KEY_ID --env="" >/dev/null 2>&1 && npx wrangler secret put APNS_KEY_P8 --env="" < "$good" >/dev/null 2>&1 ||
  end "Cloudflare did not take it. Tell Claude. The key itself is fine." 1
end "Done. From now on new mail is announced on each device where \"Tell me about new mail\" is on.

Keep $(basename "$good") somewhere safe, such as your password manager, and then delete it from Downloads: Apple gives it only once."

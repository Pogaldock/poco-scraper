# List every cookie file on the phone: path, lines, date, and which LOGIN cookie
# NAMES it holds (never values). Read-only.
for f in $(find "$HOME" "$HOME/storage/shared/Download" "$HOME/storage/downloads" -maxdepth 4 -iname '*cookie*' -type f -size -2M 2>/dev/null | sort -u); do
  n=$(awk -F'\t' 'NF==7 && $6 ~ /^(LOGIN_INFO|SID|HSID|SSID|APISID|SAPISID|__Secure-1PSID|__Secure-3PSID)$/ {print $6}' "$f" | sort -u | tr '\n' ' ')
  echo "$(date -u -r "$f" +%FT%TZ)  lines=$(wc -l < "$f")  login=[$n]  $f"
done

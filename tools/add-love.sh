#!/bin/sh
# Adds the private love content to a built (unsigned) Jardascast.ipa, so the
# public CI build never contains it. SideStore signs the result on the iPhone.
# usage: tools/add-love.sh Jardascast.ipa out.ipa   (needs Private/love or LOVE_KEY + App/Encrypted)
set -e
cd "$(dirname "$0")/.."
in=$(readlink -f "$1"); out=$(readlink -m "$2")
w=$(mktemp -d); trap 'rm -rf "$w"' EXIT
(cd "$w" && unzip -q "$in")
app=$(ls -d "$w"/Payload/*.app | head -1)
if [ -d Private/love ]; then cp -R Private/love "$app/"
else openssl enc -d -aes-256-cbc -pbkdf2 -iter 200000 -pass env:LOVE_KEY -in App/Encrypted/love.tar.enc | tar -C "$app" -xf -; fi
# Newer Android/TV app builds contain the private pictures too, so they only go in here.
if [ -f Private/jardascast-tv.apk ]; then cp Private/jardascast-tv.apk "$app/jardascast-tv.apk"; fi
rm -f "$out"; (cd "$w" && zip -qry "$out" Payload)
echo "wrote $out"

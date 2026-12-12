#!/bin/sh
# Packs Private/love (gitignored) into App/Encrypted/love.tar.enc.
# Key comes from $LOVE_KEY; CI decrypts it with the LOVE_KEY repo secret.
set -e
cd "$(dirname "$0")/.."
: "${LOVE_KEY:?set LOVE_KEY}"
tar -C Private -cf - love | openssl enc -aes-256-cbc -pbkdf2 -iter 200000 -salt -pass env:LOVE_KEY -out App/Encrypted/love.tar.enc
echo "wrote App/Encrypted/love.tar.enc"

#!/usr/bin/env bash

# SPDX-FileCopyrightText: 2026 The Oh-My-FluffyChat Project
#
# SPDX-License-Identifier: AGPL-3.0-or-later

set -euo pipefail

: "${RUNNER_TEMP:?RUNNER_TEMP is not configured}"
signing_dir="$RUNNER_TEMP/fluffychat-macos-signing"
keychain_path="$signing_dir/signing.keychain-db"

case "${1:-}" in
  prepare)
    : "${ANDROID_KEYSTORE_BASE64:?ANDROID_KEYSTORE_BASE64 is not configured}"
    : "${ANDROID_KEYSTORE_PASSWORD:?ANDROID_KEYSTORE_PASSWORD is not configured}"
    : "${GITHUB_ENV:?GITHUB_ENV is not configured}"
    umask 077
    mkdir "$signing_dir"
    original_keychain_list=$(security list-keychains -d user)
    keychains=()
    while IFS= read -r existing_keychain; do
      keychains+=("$existing_keychain")
    done < <(printf '%s\n' "$original_keychain_list" | sed 's/^[[:space:]]*"//; s/"[[:space:]]*$//')
    printf '%s\n' "${keychains[@]}" > "$signing_dir/keychain-search-list.txt"

    printf '%s' "$ANDROID_KEYSTORE_BASE64" | tr -d '[:space:]' | base64 --decode \
      > "$signing_dir/release.jks"
    keystore_info=$(keytool -J-Duser.language=en -J-Duser.country=US -list -v \
      -keystore "$signing_dir/release.jks" -storepass:env ANDROID_KEYSTORE_PASSWORD)
    key_alias=$(printf '%s\n' "$keystore_info" | awk '
      /^Alias name: / { alias = substr($0, index($0, ": ") + 2) }
      /^Entry type: PrivateKeyEntry$/ { print alias; exit }
    ')
    unset keystore_info
    if [[ -z "$key_alias" ]]; then
      printf 'No signing private key was found in the Android keystore.\n' >&2
      exit 1
    fi

    keytool -J-Dkeystore.pkcs12.certProtectionAlgorithm=PBEWithSHA1AndDESede \
      -J-Dkeystore.pkcs12.keyProtectionAlgorithm=PBEWithSHA1AndDESede \
      -J-Dkeystore.pkcs12.macAlgorithm=HmacPBESHA1 -importkeystore -noprompt \
      -srckeystore "$signing_dir/release.jks" -srcalias "$key_alias" \
      -srcstorepass:env ANDROID_KEYSTORE_PASSWORD \
      -srckeypass:env ANDROID_KEYSTORE_PASSWORD \
      -destkeystore "$signing_dir/signing.p12" -deststoretype PKCS12 \
      -deststorepass:env ANDROID_KEYSTORE_PASSWORD \
      -destkeypass:env ANDROID_KEYSTORE_PASSWORD
    openssl pkcs12 -in "$signing_dir/signing.p12" -clcerts -nokeys \
      -passin env:ANDROID_KEYSTORE_PASSWORD -out "$signing_dir/leaf.pem"
    openssl pkcs12 -in "$signing_dir/signing.p12" -cacerts -nokeys \
      -passin env:ANDROID_KEYSTORE_PASSWORD -out "$signing_dir/ca.pem"
    if [[ $(grep -c 'BEGIN CERTIFICATE' "$signing_dir/ca.pem") -ne 1 ]]; then
      printf 'Expected the signing certificate to have one private root CA.\n' >&2
      exit 1
    fi
    openssl x509 -in "$signing_dir/ca.pem" -out "$signing_dir/root.pem"
    root_subject=$(openssl x509 -in "$signing_dir/root.pem" -noout -subject -nameopt RFC2253)
    root_issuer=$(openssl x509 -in "$signing_dir/root.pem" -noout -issuer -nameopt RFC2253)
    if [[ "${root_subject#subject=}" != "${root_issuer#issuer=}" ]]; then
      printf 'The supplied CA certificate is not a root certificate.\n' >&2
      exit 1
    fi
    openssl verify -purpose any -CAfile "$signing_dir/root.pem" "$signing_dir/leaf.pem"
    signing_identity=$(openssl x509 -in "$signing_dir/leaf.pem" -noout -fingerprint -sha1 |
      cut -d= -f2 | tr -d ':')

    keychain_password=$(openssl rand -hex 32)
    printf '::add-mask::%s\n' "$keychain_password"
    security create-keychain -p "$keychain_password" "$keychain_path"
    security set-keychain-settings -lut 21600 "$keychain_path"
    security unlock-keychain -p "$keychain_password" "$keychain_path"
    security import "$signing_dir/signing.p12" -k "$keychain_path" \
      -P "$ANDROID_KEYSTORE_PASSWORD" -T /usr/bin/codesign -T /usr/bin/security
    security set-key-partition-list -S apple-tool:,apple:,codesign: -s \
      -k "$keychain_password" "$keychain_path" > /dev/null
    unset keychain_password

    security list-keychains -d user -s "$keychain_path" "${keychains[@]}"

    security find-identity -p codesigning "$keychain_path" | grep -F "$signing_identity"
    printf 'MACOS_SIGNING_IDENTITY=%s\n' "$signing_identity" >> "$GITHUB_ENV"
    printf 'MACOS_SIGNING_KEYCHAIN=%s\n' "$keychain_path" >> "$GITHUB_ENV"
    rm -f "$signing_dir/release.jks" "$signing_dir/signing.p12"
    ;;
  cleanup)
    if [[ ! -d "$signing_dir" ]]; then
      exit 0
    fi
    cleanup_status=0
    printf 'Removing temporary keystore and PKCS#12 files.\n'
    rm -f "$signing_dir/release.jks" "$signing_dir/signing.p12" || cleanup_status=1
    if [[ -f "$signing_dir/keychain-search-list.txt" ]]; then
      printf 'Restoring the original keychain search list.\n'
      keychains=()
      while IFS= read -r existing_keychain; do
        keychains+=("$existing_keychain")
      done < "$signing_dir/keychain-search-list.txt"
      security list-keychains -d user -s "${keychains[@]}" || cleanup_status=1
    fi
    if [[ -f "$keychain_path" ]]; then
      printf 'Deleting the temporary signing keychain.\n'
      security delete-keychain "$keychain_path" || cleanup_status=1
    fi
    printf 'Removing temporary certificate files.\n'
    rm -f "$signing_dir/release.jks" "$signing_dir/signing.p12" \
      "$signing_dir/leaf.pem" "$signing_dir/ca.pem" "$signing_dir/root.pem" \
      "$signing_dir/keychain-search-list.txt"
    rmdir "$signing_dir" || cleanup_status=1
    exit "$cleanup_status"
    ;;
  *)
    printf 'Usage: bash scripts/macos-signing.sh <prepare|cleanup>\n' >&2
    exit 1
    ;;
esac

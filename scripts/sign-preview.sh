#!/bin/bash
# Local Preview only. A changing ad hoc code hash cannot retain Keychain approvals.
set -euo pipefail
cd "$(dirname "$0")/.."
app=build/Daybreak.app
plist="$app/Contents/Info.plist"
[[ $(plutil -extract CFBundleIdentifier raw "$plist") == org.daybreak.preview ]] || exit 2
if plutil -extract SUFeedURL raw "$plist" &>/dev/null; then exit 2; fi

keychain="$HOME/Library/Keychains/login.keychain-db"
name="Daybreak Preview Local Development"
identity() {
  # Local self-signed identities intentionally aren't trusted for distribution.
  # Match the exact name, including quotes, then sign by fingerprint.
  /usr/bin/security find-identity -p codesigning "$keychain" |
    awk -v name="\"$name\"" 'index($0, name) {print $2}'
}

create_identity() (
  umask 077
  dir=$(mktemp -d)
  cleanup() {
    for file in config key.pem cert.pem id.p12; do
      if [[ -f "$dir/$file" ]]; then unlink "$dir/$file"; fi
    done
    rmdir "$dir"
  }
  trap cleanup EXIT
  export pass
  pass=$(/usr/bin/openssl rand -hex 32)
  cat > "$dir/config" <<EOF
[req]
prompt = no
distinguished_name = subject
x509_extensions = signing
[subject]
CN = $name
[signing]
basicConstraints = critical,CA:FALSE
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
EOF
  /usr/bin/openssl req -newkey rsa:2048 -x509 -days 3650 -sha256 -config "$dir/config" \
    -passout env:pass -keyout "$dir/key.pem" -out "$dir/cert.pem"
  /usr/bin/openssl pkcs12 -export -in "$dir/cert.pem" -inkey "$dir/key.pem" \
    -passin env:pass -passout env:pass -out "$dir/id.p12"
  /usr/bin/security import "$dir/id.p12" -k "$keychain" -P "$pass" -x -T /usr/bin/codesign
)

fingerprint=$(identity)
if [[ -z "$fingerprint" ]]; then
  if /usr/bin/security find-certificate -c "$name" "$keychain" &>/dev/null; then
    echo "Preview certificate exists without a usable private key. Check it in Keychain Access." >&2
    exit 1
  fi
  echo "Creating $name in the login keychain."
  create_identity
  fingerprint=$(identity)
fi
if [[ ! $fingerprint =~ ^[[:xdigit:]]{40}$ ]]; then
  echo "Expected one $name identity in the login keychain." >&2
  exit 1
fi
/usr/bin/codesign --force --timestamp=none --keychain "$keychain" --sign "$fingerprint" "$app"

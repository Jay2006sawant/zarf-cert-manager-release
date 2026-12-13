#!/usr/bin/env bash
# Verify cert-manager's own signatures before anything is packaged, and write the result to out/evidence.json.
# Upstream signs images with a static cosign key (no transparency log) and the chart with PGP (see https://cert-manager.io/docs/installation/code-signing/).
set -uo pipefail
. "$(dirname "$0")/lib.sh"
VERSION="${VERSION:?}"
KEY_URL=https://cert-manager.io/public-keys/cert-manager-pubkey-2021-09-20.pem
KEYRING_URL=https://cert-manager.io/public-keys/cert-manager-keyring-2021-09-20-1020CF3C033D4F35BAE1C19E1226061C665DF13E.gpg
IMAGES="cert-manager-controller cert-manager-webhook cert-manager-cainjector cert-manager-acmesolver cert-manager-startupapicheck"
rm -rf out && mkdir -p out && cd out

echo "--- tools"; zarf version; cosign version 2>&1 | grep -i gitversion; helm version --short
run_expect pass "download upstream public key" curl -sSfL -o upstream.pem "$KEY_URL"
run_expect pass "download upstream PGP keyring" curl -sSfL -o keyring.gpg "$KEYRING_URL"
sha256sum upstream.pem keyring.gpg | tee keys.sha256

echo '[]' > images.json
for n in $IMAGES; do
  ref="quay.io/jetstack/$n:$VERSION"
  echo "=== resolve digest of $ref"
  dig=$(zarf tools registry digest "$ref" 2>/dev/null | tail -n1)
  echo "digest=$dig"
  vr=failed
  out=$(cosign verify --signature-digest-algorithm sha512 --insecure-ignore-tlog --key upstream.pem "quay.io/jetstack/$n@$dig" 2>&1); code=$?
  echo "$out" | strip | tail -6
  echo "cosign verify exit=$code"
  [ $code -eq 0 ] && vr=passed || FAILED=1
  jq -c --arg n "quay.io/jetstack/$n" --arg t "$VERSION" --arg d "$dig" --arg v "$vr" '. + [{image:$n, tag:$t, digest:$d, cosign_verify:$v}]' images.json > i.tmp && mv i.tmp images.json
done

run_expect pass "helm pull chart with provenance" helm pull cert-manager --repo https://charts.jetstack.io --version "$VERSION" --prov
ls -l
cp "cert-manager-$VERSION.tgz" ../cert-manager-chart.tgz 2>/dev/null || true
hv=failed
out=$(helm verify --keyring keyring.gpg "cert-manager-$VERSION.tgz" 2>&1); code=$?
echo "=== helm verify (expect pass)"; echo "$out" | tail -6; echo "exit=$code"
[ $code -eq 0 ] && hv=passed || FAILED=1

jq -n --arg v "$VERSION" --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --arg hv "$hv" \
  --arg kurl "$KEY_URL" --arg ksum "$(sha256sum upstream.pem | cut -d' ' -f1)" \
  --argjson imgs "$(cat images.json)" \
  '{upstream:"cert-manager", version:$v, checked_at:$at,
    images:$imgs, image_verification:{method:"cosign verify with upstream static key", key_url:$kurl, key_sha256:$ksum, flags:"--signature-digest-algorithm sha512 --insecure-ignore-tlog", transparency_log_checked:false},
    chart:{method:"helm verify with upstream PGP keyring", result:$hv},
    not_checked:["no SLSA provenance or SBOM was looked for or verified","upstream signing is key-based, so there is no workflow identity to pin"]}' > evidence.json
jq . evidence.json
finish

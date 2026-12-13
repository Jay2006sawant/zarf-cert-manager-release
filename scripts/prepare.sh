#!/usr/bin/env bash
# Fill pkg/zarf.yaml from the verified upstream results (out/) into build/pkg. Nothing here is typed by hand: versions and digests come from out/images.json.
set -euo pipefail
VERSION="${VERSION:?}"
rm -rf build && mkdir -p build/pkg
cp pkg/values.yaml build/pkg/
cp "out/cert-manager-$VERSION.tgz" build/pkg/
cp out/evidence.json build/pkg/
# Finding from run 49096054032: an image listed as name:tag@digest was pushed to the in-cluster registry without the tag the pods ask for (ImagePullBackOff).
# So images are listed by tag only, and the tag is re-resolved here to make sure it still points at the digest that was verified.
echo "--- re-check that each tag still resolves to the verified digest"
jq -r '.[] | "\(.image):\(.tag) \(.digest)"' out/images.json | while read -r ref want; do
  got=$(zarf tools registry digest "$ref" 2>/dev/null | tail -n1)
  if [ "$got" != "$want" ]; then echo "MISMATCH $ref verified=$want now=$got"; exit 1; fi
  echo "ok $ref $got"
done
imgs=$(jq -r '.[] | "      - name: \(.image):\(.tag)"' out/images.json)
IMGS="$imgs" awk -v v="$VERSION" '{ gsub(/__VERSION__/, v); if ($0 ~ /__IMAGES__/) print ENVIRON["IMGS"]; else print }' pkg/zarf.yaml > build/pkg/zarf.yaml
cat build/pkg/zarf.yaml

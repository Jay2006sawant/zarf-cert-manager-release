#!/usr/bin/env bash
# Fill pkg/zarf.yaml from the verified upstream results (out/) into build/pkg. Nothing here is typed by hand: versions and digests come from out/images.json.
set -euo pipefail
VERSION="${VERSION:?}"
rm -rf build && mkdir -p build/pkg
cp pkg/values.yaml build/pkg/
cp "out/cert-manager-$VERSION.tgz" build/pkg/
cp out/evidence.json build/pkg/
imgs=$(jq -r '.[] | "      - name: \(.image):\(.tag)@\(.digest)"' out/images.json)
IMGS="$imgs" awk -v v="$VERSION" '{ gsub(/__VERSION__/, v); if ($0 ~ /__IMAGES__/) print ENVIRON["IMGS"]; else print }' pkg/zarf.yaml > build/pkg/zarf.yaml
cat build/pkg/zarf.yaml

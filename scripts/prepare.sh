#!/usr/bin/env bash
# Fill pkg/zarf.yaml from the verified upstream results (out/) into build/pkg. Nothing here is typed by hand: versions and digests come from out/images.json.
set -euo pipefail
VERSION="${VERSION:?}"
rm -rf build && mkdir -p build/pkg
cp pkg/values.yaml build/pkg/
cp "out/cert-manager-$VERSION.tgz" build/pkg/
cp out/evidence.json build/pkg/
# Runs 49093716539 and 49096054032: images listed as name:tag@digest with a chart that asked for tags failed with ImagePullBackOff.
# Here each tag is re-resolved to make sure it still points at the digest that was verified.
echo "--- re-check that each tag still resolves to the verified digest"
jq -r '.[] | "\(.image):\(.tag) \(.digest)"' out/images.json | while read -r ref want; do
  got=$(zarf tools registry digest "$ref" 2>/dev/null | tail -n1)
  if [ "$got" != "$want" ]; then echo "MISMATCH $ref verified=$want now=$got"; exit 1; fi
  echo "ok $ref $got"
done
# Finding from the source (src/pkg/images/push.go and src/pkg/transform/image.go): an image that carries a digest is pushed to the in-cluster registry by digest only.
# So the chart is told to use the same digest (chart values image.digest), and the pods then ask for exactly what was pushed.
imgs=$(jq -r '.[] | "      - name: \(.image):\(.tag)@\(.digest)"' out/images.json)
dg() { jq -r --arg n "quay.io/jetstack/$1" '.[] | select(.image==$n) | .digest' out/images.json; }
cat > build/pkg/values.yaml <<V
crds:
  enabled: true
image:
  digest: $(dg cert-manager-controller)
webhook:
  image:
    digest: $(dg cert-manager-webhook)
cainjector:
  image:
    digest: $(dg cert-manager-cainjector)
acmesolver:
  image:
    digest: $(dg cert-manager-acmesolver)
startupapicheck:
  image:
    digest: $(dg cert-manager-startupapicheck)
V
echo "--- values.yaml"; cat build/pkg/values.yaml
IMGS="$imgs" awk -v v="$VERSION" '{ gsub(/__VERSION__/, v); if ($0 ~ /__IMAGES__/) print ENVIRON["IMGS"]; else print }' pkg/zarf.yaml > build/pkg/zarf.yaml
cat build/pkg/zarf.yaml

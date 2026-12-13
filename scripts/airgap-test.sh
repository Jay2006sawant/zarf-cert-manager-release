#!/usr/bin/env bash
# Air-gap test on a GitHub runner, adapted from the approach in zarf-release-proof (scripts/airgap-kind.sh).
# Phase 1 (online): fetch the init package, create a kind cluster. Phase 2: cut the network for the Zarf user (iptables owner match)
# and for the kind network's outbound traffic. Phase 3 (no network): verify, init, deploy and issue a Certificate from local files only.
# Usage: PKG=path ZARF=$(which zarf) IDENTITY=... scripts/airgap-test.sh   (needs docker, kind, kubectl, sudo, zstd)
set -uo pipefail
. "$(dirname "$0")/lib.sh"
: "${PKG:?}" "${ZARF:?}" "${IDENTITY:?}"
ISSUER=https://token.actions.githubusercontent.com
RE_INIT='^https://github.com/zarf-dev/zarf/\.github/workflows/publish-v1beta1-init-package\.yml@.*$'
PKG="$(realpath "$PKG")"; ROOT=$(pwd); W="$ROOT/work-air"; rm -rf "$W"; mkdir -p "$W/kit"; cd "$W/kit"

echo "##### PHASE 1: online preparation"
"$ZARF" version
run_expect pass "download init package" "$ZARF" tools download-init
INIT=$(ls zarf-init-*.tar.zst | head -n1); cp "$PKG" ./; P=$(basename "$PKG"); echo "init=$INIT pkg=$P"
mkdir bad && zstd -d -c "$P" | tar -xf - -C bad && (cd bad && sed -i '0,/name: cert-manager/s//name: cert-manager-x/' zarf.yaml && tar -cf - . | zstd -q -o "../tampered-$P") && rm -rf bad
run_expect pass "create kind cluster" kind create cluster --name airgap --kubeconfig "$W/kubeconfig"
cp "$ZARF" "$W/kit/zarf"

echo; echo "##### PHASE 2: cut the network"
sudo useradd -m airgap 2>&1 | head -2
sudo mkdir -p /home/airgap/kit && sudo cp -r "$W/kit/." /home/airgap/kit/ && sudo cp "$W/kubeconfig" /home/airgap/kubeconfig && sudo chown -R airgap:airgap /home/airgap
SUBNET=$(docker network inspect kind -f '{{range .IPAM.Config}}{{.Subnet}} {{end}}' | tr ' ' '\n' | grep -E '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+/' | head -n1); echo "kind subnet: $SUBNET"
sudo iptables -I OUTPUT 1 -m owner --uid-owner airgap ! -o lo -j DROP
sudo iptables -I DOCKER-USER 1 -s "$SUBNET" ! -d "$SUBNET" -j DROP
cat > "$W/as_air" <<'EOS'
#!/usr/bin/env bash
# empty environment: the runner's environment made Zarf panic at startup in an earlier test (see zarf-release-proof logs)
exec sudo -u airgap env -i HOME=/home/airgap PATH=/usr/local/bin:/usr/bin:/bin KUBECONFIG=/home/airgap/kubeconfig bash -c "cd /home/airgap/kit && $1"
EOS
chmod +x "$W/as_air"
run_expect fail "PROOF: zarf user cannot reach ghcr.io" "$W/as_air" "curl -sS -m 8 -o /dev/null -w '%{http_code}' https://ghcr.io"
run_expect fail "PROOF: zarf user cannot reach quay.io" "$W/as_air" "curl -sS -m 8 -o /dev/null -w '%{http_code}' https://quay.io"
run_expect fail "PROOF: kind node cannot reach the internet" docker exec airgap-control-plane bash -c "timeout 6 bash -c '</dev/tcp/1.1.1.1/443' && echo REACHED"
run_expect pass "PROOF: zarf user still reaches the cluster API" "$W/as_air" "./zarf tools kubectl get nodes"

echo; echo "##### PHASE 3: no network, local files only"
run_expect pass "verify init package (identity pinned)" "$W/as_air" "./zarf package verify ./$INIT --certificate-identity-regexp '$RE_INIT' --certificate-oidc-issuer $ISSUER"
TAIL=30 run_expect pass "zarf init from local file, --verify=always" "$W/as_air" "./zarf init ./$INIT --verify=always --certificate-identity-regexp '$RE_INIT' --certificate-oidc-issuer $ISSUER --confirm"
run_refused "signature verification failed" "deploy TAMPERED package" "$W/as_air" "./zarf package deploy ./tampered-$P --verify=always --certificate-identity '$IDENTITY' --certificate-oidc-issuer $ISSUER --confirm"
run_expect pass "deploy GOOD package, --verify=always" "$W/as_air" "./zarf package deploy ./$P --verify=always --certificate-identity '$IDENTITY' --certificate-oidc-issuer $ISSUER --timeout 6m --confirm"
run_expect pass "wait for deployments" "$W/as_air" "./zarf tools kubectl -n cert-manager wait --for=condition=Available deployment --all --timeout=300s"
cat > "$W/kit/issue.yaml" <<'Y'
apiVersion: cert-manager.io/v1
kind: ClusterIssuer
metadata: {name: selfsigned}
spec: {selfSigned: {}}
---
apiVersion: cert-manager.io/v1
kind: Certificate
metadata: {name: demo, namespace: default}
spec:
  secretName: demo-tls
  dnsNames: [demo.example.test]
  issuerRef: {name: selfsigned, kind: ClusterIssuer}
Y
sudo chown airgap:airgap "$W/kit/issue.yaml"; sudo cp "$W/kit/issue.yaml" /home/airgap/kit/issue.yaml; sudo chown airgap:airgap /home/airgap/kit/issue.yaml
for i in 1 2 3 4 5 6; do "$W/as_air" "./zarf tools kubectl apply -f issue.yaml" >"$W/apply.out" 2>&1 && break; sleep 10; done
echo "=== apply issuer and certificate"; strip < "$W/apply.out" | tail -5
run_expect pass "certificate becomes Ready" "$W/as_air" "./zarf tools kubectl wait --for=condition=Ready certificate/demo --timeout=120s"
run_expect pass "certificate" "$W/as_air" "./zarf tools kubectl get certificate demo -o wide"
finish

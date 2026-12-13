#!/usr/bin/env bash
# Consumer side: verify and deploy the signed package on kind, then check cert-manager works.
# Usage: PKG=path ZARF=$(which zarf) IDENTITY=... scripts/kind-test.sh
set -uo pipefail
. "$(dirname "$0")/lib.sh"
: "${PKG:?}" "${ZARF:?}" "${IDENTITY:?}"
ISSUER=https://token.actions.githubusercontent.com
INIT_ID=https://github.com/zarf-dev/zarf/.github/workflows/publish-v1beta1-init-package.yml@refs/tags/v1.1.0
PKG="$(realpath "$PKG")"; W="$(pwd)/work-k"; rm -rf "$W"; mkdir -p "$W"; cd "$W"

echo "--- tools"; "$ZARF" version; kind version; kubectl version --client 2>&1 | head -1
run_expect pass "create kind cluster" kind create cluster --name cm
run_expect pass "init the cluster, init package verified" "$ZARF" init oci://ghcr.io/zarf-dev/packages/v1beta1/init:v1.1.0 --verify=always --certificate-identity "$INIT_ID" --certificate-oidc-issuer "$ISSUER" --confirm

# tampered copy: change zarf.yaml inside the package and try to deploy it
mkdir bad && zstd -d -c "$PKG" | tar -xf - -C bad && (cd bad && sed -i '0,/name: cert-manager/s//name: cert-manager-x/' zarf.yaml && tar -cf - . | zstd -q -o "$W/tampered.tar.zst")
run_refused "signature verification failed" "deploy TAMPERED package with --verify=always" "$ZARF" package deploy "$W/tampered.tar.zst" --verify=always --certificate-identity "$IDENTITY" --certificate-oidc-issuer "$ISSUER" --confirm
run_expect fail "namespace cert-manager must not exist yet" kubectl get ns cert-manager

TAIL=12 run_expect pass "deploy GOOD package with --verify=always" "$ZARF" package deploy "$PKG" --verify=always --certificate-identity "$IDENTITY" --certificate-oidc-issuer "$ISSUER" --timeout 4m --confirm

# diagnostics: why a pod cannot pull, and what the in-cluster registry actually holds
run_expect pass "pod events" bash -c "kubectl -n cert-manager describe pods | grep -iE 'Failed|Back-off|Pulling|not found|manifest' | sort -u | head -12"
echo "=== registry catalog (credentials not printed)"
PASS=$(kubectl -n zarf get secret private-registry -o jsonpath='{.data.\.dockerconfigjson}' | base64 -d | jq -r '.auths | to_entries[0].value.auth' | base64 -d | cut -d: -f2-)
docker exec cm-control-plane curl -s -u "zarf-pull:$PASS" http://127.0.0.1:31999/v2/_catalog | head -c 600; echo
for n in cert-manager-controller cert-manager-webhook; do echo "--- tags of jetstack/$n"; docker exec cm-control-plane curl -s -u "zarf-pull:$PASS" "http://127.0.0.1:31999/v2/jetstack/$n/tags/list" | head -c 400; echo; done
run_expect pass "wait for deployments" kubectl -n cert-manager wait --for=condition=Available deployment --all --timeout=300s
run_expect pass "pods" kubectl -n cert-manager get pods -o wide
run_expect pass "images the pods actually run (rewritten by the Zarf agent)" kubectl -n cert-manager get pods -o jsonpath='{range .items[*]}{.metadata.name}{"  "}{.spec.containers[0].image}{"\n"}{end}'
run_expect pass "original image annotations" kubectl -n cert-manager get pods -o jsonpath='{range .items[*]}{.metadata.annotations}{"\n"}{end}'

cat > issue.yaml <<'Y'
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
# the webhook can need a few seconds after Available before it accepts objects
for i in 1 2 3 4 5 6; do kubectl apply -f issue.yaml >apply.out 2>&1 && break; sleep 10; done
echo "=== apply issuer and certificate"; cat apply.out | strip | tail -5
run_expect pass "certificate becomes Ready" kubectl wait --for=condition=Ready certificate/demo --timeout=120s
run_expect pass "certificate" kubectl get certificate demo -o wide
run_expect pass "issued secret exists" kubectl get secret demo-tls

# SBOMs are created with the package; check they can be read back, then remove the package and check the workloads are gone
rm -rf sbom && TAIL=8 run_expect pass "inspect sbom" "$ZARF" package inspect sbom "$PKG" --output ./sbom
echo "sbom files: $(find sbom -type f | wc -l)"
run_expect pass "zarf package list" "$ZARF" package list
run_expect pass "zarf package remove" "$ZARF" package remove cert-manager --confirm
run_expect pass "no deployments left in cert-manager namespace" bash -c "test -z \"\$(kubectl -n cert-manager get deploy -o name 2>/dev/null)\""
finish

# zarf-cert-manager-release

A Zarf package for a real application, [cert-manager](https://cert-manager.io) v1.21.3. Upstream's signatures are checked before packaging, the package is signed keylessly in CI, and a consumer job verifies and deploys it on kind. This is a practice project for the Zarf mentorship application, not a supported package.

Every statement below comes from a committed run log under `logs/release/<run id>/`.

## What the workflow does (`.github/workflows/release.yml`)

| Job | What it does |
|---|---|
| `upstream` | Verifies cert-manager's own signatures: `cosign verify` with upstream's static public key for the 5 images, and `helm verify` with upstream's PGP keyring for the chart. Writes `evidence.json`. |
| `build-sign` | Builds `pkg/zarf.yaml` (Zarf v1beta1) from the verified results, creates the package, signs it keylessly. Only this job has `id-token: write`. |
| `verify` | Read-only job. Verifies with the pinned workflow identity (passes) and with a wrong identity (refused). |
| `kind` | On kind: `zarf init` with the init package's signature checked, deploys a tampered copy (refused), deploys the real package with `--verify=always`, then issues a self-signed Certificate. |
| `report` | Commits the logs back to this repo. |

## Results

Run [49097469190](logs/release/49097469190) (all jobs passed):

- Upstream: all 5 images and the chart verified. `evidence.json` records each digest.
- `zarf package verify` with the pinned identity: passed. With a wrong identity: refused.
- Kind: init verified, tampered package refused before any namespace was created, real package deployed with `--verify=always`, the three cert-manager deployments became Available, and a self-signed `Certificate` became Ready and produced a TLS secret.
- The pods run images rewritten to the in-cluster registry (`127.0.0.1:31999/jetstack/...-zarf-<crc>`), with the original image kept in a `zarf.dev/original-image-*` annotation.

## What went wrong first (kept in `logs/`)

- Runs [49093716539](logs/release/49093716539) and [49096054032](logs/release/49096054032): the deploy failed with `ImagePullBackOff`. I had listed the package images as `name:tag@digest`. In run 49096054032 the in-cluster registry listed the cert-manager repositories but answered `NAME_UNKNOWN` for their tags. In the passing run, after I changed the images to `name:tag`, the same query returned `v1.21.3` and `v1.21.3-zarf-<crc>`. The only change between those runs was the image entry form, so I treat the digest form as the cause. I did not read Zarf's code to confirm why.
- Consequence: the package lists images by tag, not by digest. `scripts/prepare.sh` re-resolves each tag before building and fails if it no longer matches the digest that was verified. That narrows the gap; it is not the same as a digest pin in the package.
- In the first run the deploy waited 15 minutes before giving up. The test now stops after 4.

## Limits

- Upstream signs images with a static key and no transparency log (verified with `--insecure-ignore-tlog`, as upstream's docs say), and the chart with PGP. So there is no workflow identity to pin on the upstream side. I did not look for SLSA provenance or an SBOM, so this repo says nothing about them.
- One version (v1.21.3), one platform (amd64), one runner, kind only.
- Not an air-gap test: the kind cluster and runner had network access. The images do come from the in-cluster registry, as the pod image names show.
- The release workflow runs on pushes to `main` and manually; no tag release. The signing identity ends in `refs/heads/main`.
- The package is not published to a registry. It is passed between jobs as a CI artifact.

## Verify the identity yourself

```bash
zarf package verify zarf-package-cert-manager-amd64-v1.21.3.tar.zst \
  --certificate-identity "https://github.com/Jay2006sawant/zarf-cert-manager-release/.github/workflows/release.yml@refs/heads/main" \
  --certificate-oidc-issuer "https://token.actions.githubusercontent.com"
```

(The package is a CI artifact of the run, not a release download.)

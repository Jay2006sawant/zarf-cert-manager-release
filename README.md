# zarf-cert-manager-release

A practice project for the Zarf mentorship application: package a real application, [cert-manager](https://cert-manager.io) v1.21.3, with [Zarf](https://zarf.dev), check upstream's signatures before packaging, sign the package, and show that a consumer can verify it and deploy it, including with the network cut. It is not a supported package.

Every statement below comes from a run log committed under `logs/release/<run id>/`. The latest full run is [49098730011](logs/release/49098730011), where all six jobs passed.

## What it shows

1. **Upstream is checked first.** cert-manager's own signatures on its 5 images and its Helm chart are verified before anything is packaged.
2. **The package is signed in CI.** It is signed keylessly (Sigstore), and only the signing job can do that.
3. **A consumer can check it.** The right workflow identity passes, a wrong one is refused, and a tampered copy of the package is refused before anything is deployed.
4. **It deploys and works.** The package deploys on a kind cluster with `--verify=always`, and cert-manager issues a test Certificate.
5. **It also works with the network cut.** The same deployment runs from local files only.

## The pipeline (`.github/workflows/release.yml`)

| Job | What it does |
|---|---|
| `upstream` | Runs `cosign verify` with upstream's public key on the 5 images and `helm verify` with upstream's PGP keyring on the chart. Records each image digest in `evidence.json`. |
| `build-sign` | Fills in the package definition (`pkg/zarf.yaml`, Zarf v1beta1) from the verified results, builds the package and signs it keylessly. This is the only job with `id-token: write`. |
| `verify` | A read-only job that verifies the signature as a consumer would: the pinned workflow identity passes, a wrong identity is refused. |
| `kind` | On kind: initialises Zarf (checking the init package's signature), refuses a tampered package, deploys the real one with `--verify=always`, issues a self-signed Certificate, reads back the SBOMs and removes the package. |
| `airgap` | The same deployment with the network cut for the Zarf user and for the kind network, using local files only. |
| `publish` | Publishes the signed package to ghcr, pulls it back and verifies it. |
| `report` | Commits the run's logs to this repo. |

Other files: `scripts/` holds the shell scripts the jobs run, `pkg/` the package template and chart values, and `logs/` the output of every run.

## Results (run 49098730011)

- **Upstream:** all 5 images and the chart verified.
- **Signature:** `zarf package verify` with the pinned identity passed, and a wrong identity was refused.
- **Digest pins:** the package lists images as `name:tag@digest` and gives the chart the same digests (`image.digest` values). The pods run `127.0.0.1:31999/jetstack/...@sha256:...`, and the original image is kept in a `zarf.dev/original-image-*` annotation.
- **Kind, with network:** the tampered package was refused with `signature verification failed` before the namespace existed. The real package deployed, the three deployments became Available, and a self-signed Certificate became Ready with a TLS secret. 25 SBOM files were read back, and `zarf package remove` left no deployments in the namespace.
- **Air gap:** requests from the Zarf user to ghcr.io and quay.io timed out, and a connection from the kind node to 1.1.1.1 was blocked (by timeout). The Zarf user could still reach the cluster API. `zarf init` ran from a local init package with `--verify=always`, the tampered package was refused, the real package deployed, and a Certificate became Ready.
- **Publish:** the package was published to `ghcr.io/jay2006sawant/zarf-cert-manager-release/packages/cert-manager:v1.21.3`, pulled back and verified with the pinned identity.

## What went wrong first

These runs are kept in `logs/` on purpose.

- **Images that could not be pulled** (runs [49093716539](logs/release/49093716539) and [49096054032](logs/release/49096054032)). The deploy failed with `ImagePullBackOff`. I had listed the images as `name:tag@digest`, but the chart still asked for tags. In the second run the in-cluster registry listed the repositories but answered `NAME_UNKNOWN` for their tags. In Zarf v1.1.0's source (`src/pkg/transform/image.go`, `ImageTransformHost`), an image reference with a digest is rewritten to the registry host plus the digest, with no tag. So the chart is now given the same digests, and the pod asks for the digest that was pushed. Run [49097469190](logs/release/49097469190) passed with tag-only images as an interim step, and in run [49098084537](logs/release/49098084537) the kind job passed with the digest pins.
- **Two smaller problems, both mine and both fixed.** In run 49098084537 the air-gap script used a wrong package path, so its "tampered package refused" check passed for the wrong reason (file not found); the refusal checks now require the message `signature verification failed`. In the first run the deploy also waited 15 minutes before giving up; the test now stops after 4.

## Limits

- Upstream signs the images with a fixed key and no transparency log (verified with `--insecure-ignore-tlog`, as upstream's documentation says) and the chart with PGP. So there is no workflow identity to pin on the upstream side.
- I did not look for SLSA provenance. The SBOM files were read back but not analysed.
- One version (v1.21.3), one platform (amd64), one runner, kind only. Upgrades were not tested.
- The air gap is an approximation on a shared runner (firewall rules for one user and for the kind network). The check that the kind node cannot reach the internet passes by a timeout, not a clean error.
- I did not check whether the ghcr package is public, or pull it without a login.
- The workflow runs on pushes to `main` and manually. There is no tag release, so the signing identity ends in `refs/heads/main`.

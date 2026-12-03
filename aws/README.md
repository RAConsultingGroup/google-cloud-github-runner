# Runner image for AWS

The AWS runner fleet is run by [terraform-aws-github-runner](https://github.com/github-aws-runners/terraform-aws-github-runner),
not by the manager in `app/`. This directory only bakes the AMI that module boots, from the same
`gcp/startup/install.sh` the GCE images come from, so both fleets carry one toolchain.

## Bake

```bash
AWS_REGION=eu-north-1 \
IMAGE_NAME=ubuntu-2404-lts-amd64 \
SUBNET_ID=subnet-... \
AMI_SSM_PARAMETER=/github-runners/ami/ubuntu-2404-lts-amd64 \
PREWARM_IMAGES="pgvector/pgvector:pg18 redis:7.4.9" \
./build-image.sh
```

| Variable | Required | Meaning |
|---|---|---|
| `AWS_REGION` | yes | Region the AMI is built and used in. |
| `IMAGE_NAME` | yes | Image family. AMIs are named `<IMAGE_NAME>-v<date>-<epoch>` and tagged `runner-image=<IMAGE_NAME>`. |
| `SUBNET_ID` | yes | Public subnet for the builder. It needs outbound internet and nothing inbound. |
| `AMI_SSM_PARAMETER` | yes | Parameter that receives the new AMI id. Give its ARN to the runner module as `ami.id_ssm_parameter_arn`, so a rebake needs no apply. |
| `PREWARM_IMAGES` | no | Space-separated Docker images to pull into the AMI. |
| `IMAGE_SETUP_FILE` | no | Script run as root at the end of the install, as `github_runners_images[].setup` is on GCP. |
| `ARCH` | no | `amd64` (default) or `arm64`. |
| `INSTANCE_TYPE` | no | Builder instance type, default `m7i.large`. |
| `DISK_SIZE_GB` | no | Builder disk and smallest runner disk, default 12. |
| `KEEP_IMAGES` | no | Newest AMIs of this family to keep, default 3. Older ones and their snapshots are deleted. |

The builder is an on-demand instance with no instance profile. Both scripts travel to it as gzipped
user data, which EC2 caps at 16 KB; the bake stops before launching anything if they no longer fit.

## What the runner module must be told

- `enable_userdata = false`: the image starts the runner itself.
- `runner_run_as = "runner"`: the user `install.sh` creates.
- Instance metadata tags enabled (the module's default): `startup/start-runner.sh` reads its
  configuration from them.

## start-runner.sh

`startup/start-runner.sh` is that module's own start script, rendered at the version named in its
header. Re-render it when the module version changes: the script and the module's scale-up Lambda
agree on where the runner configuration is stored.

GitHub stops sending jobs to runner agents that are about 30 days behind, so rebake at least that often.

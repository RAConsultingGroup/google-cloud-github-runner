#!/usr/bin/env bash

# Bake a GitHub Actions runner AMI for terraform-aws-github-runner from gcp/startup/install.sh, the
# same script the GCE images are baked from. See README.md for the inputs.

set -euo pipefail

cd "$(dirname "$0")"

: "${AWS_REGION:?AWS_REGION is required}"
: "${IMAGE_NAME:?IMAGE_NAME is required, e.g. ubuntu-2404-lts-amd64}"
: "${SUBNET_ID:?SUBNET_ID is required: a public subnet the builder reaches the internet from}"
: "${AMI_SSM_PARAMETER:?AMI_SSM_PARAMETER is required: the parameter the runner module reads the AMI id from}"
ARCH="${ARCH:-amd64}"
INSTANCE_TYPE="${INSTANCE_TYPE:-m7i.large}"
DISK_SIZE_GB="${DISK_SIZE_GB:-12}"
PREWARM_IMAGES="${PREWARM_IMAGES:-}"
IMAGE_SETUP_FILE="${IMAGE_SETUP_FILE:-}"
KEEP_IMAGES="${KEEP_IMAGES:-3}"

# 45 minutes: a clean bake takes a few minutes, so this only fires on a wedged one.
MAX_WAIT_SECONDS=2700
# EC2 rejects user data above this size; it is counted before the API's base64 encoding.
MAX_USER_DATA_BYTES=16384

BASE_AMI=$(aws ssm get-parameter --region "$AWS_REGION" \
	--name "/aws/service/canonical/ubuntu/server/24.04/stable/current/${ARCH}/hvm/ebs-gp3/ami-id" \
	--query "Parameter.Value" --output text)
ROOT_DEVICE=$(aws ec2 describe-images --region "$AWS_REGION" --image-ids "$BASE_AMI" \
	--query "Images[0].RootDeviceName" --output text)

echo "Building runner AMI: $IMAGE_NAME"
echo "Region: $AWS_REGION"
echo "Base AMI: $BASE_AMI"
echo "Instance type: $INSTANCE_TYPE"
echo ""

WORK_DIR=$(mktemp -d)
trap 'rm -rf "$WORK_DIR"' EXIT

IMAGE_SETUP_B64=""
if [ -n "$IMAGE_SETUP_FILE" ]; then
	IMAGE_SETUP_B64=$(base64 < "$IMAGE_SETUP_FILE" | tr -d '\n')
fi

# The builder has no instance profile and no bucket to read from, so both scripts travel in its
# user data. cloud-init accepts gzipped user data, which is what keeps them under EC2's limit.
{
	echo "#cloud-config"
	echo "write_files:"
	for script in ../gcp/startup/install.sh startup/start-runner.sh; do
		echo "  - path: /opt/runner-bake/$(basename "$script")"
		echo "    permissions: '0755'"
		echo "    encoding: gz+b64"
		echo "    content: $(gzip -9 -c "$script" | base64 | tr -d '\n')"
	done
	echo "  - path: /opt/runner-bake/bake.sh"
	echo "    permissions: '0755'"
	echo "    content: |"
	echo "      #!/usr/bin/env bash"
	echo "      export RUNNER_CLOUD=aws"
	echo "      export PREWARM_IMAGES='$PREWARM_IMAGES'"
	echo "      export IMAGE_SETUP_B64='$IMAGE_SETUP_B64'"
	echo "      export START_RUNNER_SCRIPT=/opt/runner-bake/start-runner.sh"
	echo "      /opt/runner-bake/install.sh || echo 'RUNNER BAKE FAILED'"
	echo "runcmd:"
	echo "  - /opt/runner-bake/bake.sh"
} > "$WORK_DIR/user-data"
gzip -9 "$WORK_DIR/user-data"

USER_DATA_BYTES=$(wc -c < "$WORK_DIR/user-data.gz" | tr -d ' ')
if [ "$USER_DATA_BYTES" -gt "$MAX_USER_DATA_BYTES" ]; then
	echo "The bake scripts need $USER_DATA_BYTES bytes of user data; EC2 allows $MAX_USER_DATA_BYTES." >&2
	exit 1
fi

echo "[1/5] Creating temporary builder instance..."
# install.sh shuts the builder down on its last line; "stop" keeps its disk for the image.
BUILDER_ID=$(aws ec2 run-instances --region "$AWS_REGION" \
	--image-id "$BASE_AMI" \
	--instance-type "$INSTANCE_TYPE" \
	--subnet-id "$SUBNET_ID" \
	--associate-public-ip-address \
	--instance-initiated-shutdown-behavior stop \
	--metadata-options "HttpTokens=required" \
	--block-device-mappings "DeviceName=$ROOT_DEVICE,Ebs={VolumeSize=$DISK_SIZE_GB,VolumeType=gp3,DeleteOnTermination=true}" \
	--user-data "fileb://$WORK_DIR/user-data.gz" \
	--tag-specifications "ResourceType=instance,Tags=[{Key=Name,Value=$IMAGE_NAME-builder},{Key=runner-image,Value=$IMAGE_NAME}]" \
	--query "Instances[0].InstanceId" --output text)
echo "Builder instance: $BUILDER_ID"
echo ""

terminate_builder() {
	aws ec2 terminate-instances --region "$AWS_REGION" --instance-ids "$BUILDER_ID" >/dev/null \
		|| echo "Could not terminate $BUILDER_ID - remove it by hand" >&2
}

fail_bake() {
	echo "$1" >&2
	echo "Last console output of $BUILDER_ID:" >&2
	aws ec2 get-console-output --region "$AWS_REGION" --instance-id "$BUILDER_ID" --latest \
		--query "Output" --output text 2>/dev/null | tail -40 >&2 || true
	terminate_builder
	exit 1
}

echo "[2/5] Waiting for the builder to stop (install.sh shuts it down when it finishes)..."
# A failed install exits without shutting down. Deliberately no image is created on that path: a
# half-installed disk must never become the image the fleet boots from.
WAITED=0
while true; do
	STATE=$(aws ec2 describe-instances --region "$AWS_REGION" --instance-ids "$BUILDER_ID" \
		--query "Reservations[0].Instances[0].State.Name" --output text 2>/dev/null || echo "unknown")
	if [ "$STATE" = "stopped" ]; then
		echo "Builder has stopped"
		break
	fi
	if aws ec2 get-console-output --region "$AWS_REGION" --instance-id "$BUILDER_ID" --latest \
		--query "Output" --output text 2>/dev/null | grep -q "RUNNER BAKE FAILED"; then
		fail_bake "install.sh failed on the builder."
	fi
	if [ "$WAITED" -ge "$MAX_WAIT_SECONDS" ]; then
		fail_bake "install.sh did not finish within $MAX_WAIT_SECONDS seconds (state: $STATE)."
	fi
	echo "Current state: $STATE - waiting 15 seconds..."
	sleep 15
	WAITED=$((WAITED + 15))
done
echo ""

echo "[3/5] Creating the AMI from the builder's disk..."
AMI_NAME="$IMAGE_NAME-v$(date -u +%Y-%m-%d)-$(date +%s)"
AMI_ID=$(aws ec2 create-image --region "$AWS_REGION" \
	--instance-id "$BUILDER_ID" \
	--name "$AMI_NAME" \
	--description "GitHub Actions runner image built from install.sh on $(date -u +%Y-%m-%dT%H:%M:%SZ)" \
	--tag-specifications \
	"ResourceType=image,Tags=[{Key=Name,Value=$AMI_NAME},{Key=runner-image,Value=$IMAGE_NAME}]" \
	"ResourceType=snapshot,Tags=[{Key=Name,Value=$AMI_NAME},{Key=runner-image,Value=$IMAGE_NAME}]" \
	--query "ImageId" --output text)
aws ec2 wait image-available --region "$AWS_REGION" --image-ids "$AMI_ID"
echo "AMI created: $AMI_ID ($AMI_NAME)"
echo ""

echo "[4/5] Pointing $AMI_SSM_PARAMETER at the new AMI and removing the builder..."
aws ssm put-parameter --region "$AWS_REGION" --name "$AMI_SSM_PARAMETER" --type String \
	--data-type "aws:ec2:image" --value "$AMI_ID" --overwrite >/dev/null
terminate_builder
echo ""

echo "[5/5] Removing all but the newest $KEEP_IMAGES images of $IMAGE_NAME..."
aws ec2 describe-images --region "$AWS_REGION" --owners self \
	--filters "Name=tag:runner-image,Values=$IMAGE_NAME" \
	--query "sort_by(Images, &CreationDate)[:-$KEEP_IMAGES].[ImageId,BlockDeviceMappings[0].Ebs.SnapshotId]" --output text \
	| while read -r old_ami old_snapshot; do
		echo "Deregistering $old_ami and deleting $old_snapshot"
		aws ec2 deregister-image --region "$AWS_REGION" --image-id "$old_ami"
		aws ec2 delete-snapshot --region "$AWS_REGION" --snapshot-id "$old_snapshot"
	done

echo ""
echo "✓ Image build complete: $AMI_ID"

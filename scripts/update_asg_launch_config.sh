#!/usr/bin/env bash
# Updates Auto Scaling Groups with a new AMI and security group configuration.
# Reads affected ASG names from the findings JSON produced by parse_secure_guardian.py.
# Creates a new launch template version — does NOT force instance refresh
# immediately to avoid disrupting running EMR jobs.
set -euo pipefail

usage() {
  echo "Usage: $0 --env <env> --ami-id <ami-id> --region <region> --findings <findings.json>"
  exit 1
}

log() { echo "[$(date '+%H:%M:%S')] $*"; }
die() { log "ERROR: $*"; exit 1; }

ENV=""
AMI_ID=""
REGION="us-east-1"
FINDINGS_FILE=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --env)      ENV="$2";           shift 2 ;;
    --ami-id)   AMI_ID="$2";        shift 2 ;;
    --region)   REGION="$2";        shift 2 ;;
    --findings) FINDINGS_FILE="$2"; shift 2 ;;
    *) usage ;;
  esac
done

[[ -z "$ENV" || -z "$AMI_ID" || -z "$FINDINGS_FILE" ]] && usage
[[ -f "$FINDINGS_FILE" ]] || die "Findings file not found: $FINDINGS_FILE"

# Extract affected Auto Scaling Group names from findings
ASG_NAMES=$(python3 -c "
import json
with open('${FINDINGS_FILE}') as f:
    data = json.load(f)
asgs = list({r['resource_id'] for r in data.get('affected_resources', [])
             if r['resource_type'] == 'emr_cluster'})
# EMR clusters map to their underlying ASGs
print(' '.join(asgs))
")

if [[ -z "$ASG_NAMES" ]]; then
    log "No EMR clusters found in findings — checking for direct ASG references"
    ASG_NAMES=$(python3 -c "
import json
with open('${FINDINGS_FILE}') as f:
    data = json.load(f)
asgs = [r['resource_id'] for r in data.get('affected_resources', [])
        if 'asg' in r['resource_id'].lower() or 'autoscaling' in r['resource_type'].lower()]
print(' '.join(asgs))
")
fi

if [[ -z "$ASG_NAMES" ]]; then
    log "No Auto Scaling Groups identified for update — skipping"
    exit 0
fi

log "Updating ASGs: $ASG_NAMES"

for ASG_NAME in $ASG_NAMES; do
    log "Processing ASG: $ASG_NAME"

    # Get current launch template ID
    LT_ID=$(aws autoscaling describe-auto-scaling-groups \
      --auto-scaling-group-names "$ASG_NAME" \
      --region "$REGION" \
      --query 'AutoScalingGroups[0].LaunchTemplate.LaunchTemplateId' \
      --output text 2>/dev/null || echo "")

    if [[ -n "$LT_ID" && "$LT_ID" != "None" ]]; then
        log "  Found launch template: $LT_ID — creating new version with AMI $AMI_ID"

        NEW_VERSION=$(aws ec2 create-launch-template-version \
          --launch-template-id "$LT_ID" \
          --source-version '$Latest' \
          --launch-template-data "{\"ImageId\": \"${AMI_ID}\"}" \
          --region "$REGION" \
          --query 'LaunchTemplateVersion.VersionNumber' \
          --output text)

        log "  New launch template version: $NEW_VERSION"

        # Set as default version
        aws ec2 modify-launch-template \
          --launch-template-id "$LT_ID" \
          --default-version "$NEW_VERSION" \
          --region "$REGION"

        log "  Set version $NEW_VERSION as default"

        # Update ASG to use new default version
        aws autoscaling update-auto-scaling-group \
          --auto-scaling-group-name "$ASG_NAME" \
          --launch-template "LaunchTemplateId=${LT_ID},Version=\$Default" \
          --region "$REGION"

        log "  ASG $ASG_NAME updated to use new launch template version"

    else
        # Legacy launch configuration path
        log "  No launch template found — using launch configuration path"

        EXISTING_LC=$(aws autoscaling describe-auto-scaling-groups \
          --auto-scaling-group-names "$ASG_NAME" \
          --region "$REGION" \
          --query 'AutoScalingGroups[0].LaunchConfigurationName' \
          --output text)

        log "  Existing launch config: $EXISTING_LC"

        # Get existing config details
        LC_JSON=$(aws autoscaling describe-launch-configurations \
          --launch-configuration-names "$EXISTING_LC" \
          --region "$REGION" \
          --query 'LaunchConfigurations[0]')

        INSTANCE_TYPE=$(echo "$LC_JSON" | python3 -c "import sys,json; d=json.load(sys.stdin); print(d['InstanceType'])")
        SG_IDS=$(echo "$LC_JSON"        | python3 -c "import sys,json; d=json.load(sys.stdin); print(' '.join(d.get('SecurityGroups',[])))")
        KEY_NAME=$(echo "$LC_JSON"      | python3 -c "import sys,json; d=json.load(sys.stdin); print(d.get('KeyName',''))")
        IAM_PROFILE=$(echo "$LC_JSON"   | python3 -c "import sys,json; d=json.load(sys.stdin); print(d.get('IamInstanceProfile',''))")

        NEW_LC_NAME="${EXISTING_LC}-remediated-$(date +%Y%m%d)"

        aws autoscaling create-launch-configuration \
          --launch-configuration-name "$NEW_LC_NAME" \
          --image-id "$AMI_ID" \
          --instance-type "$INSTANCE_TYPE" \
          --security-groups $SG_IDS \
          ${KEY_NAME:+--key-name "$KEY_NAME"} \
          ${IAM_PROFILE:+--iam-instance-profile "$IAM_PROFILE"} \
          --region "$REGION"

        log "  Created new launch config: $NEW_LC_NAME"

        aws autoscaling update-auto-scaling-group \
          --auto-scaling-group-name "$ASG_NAME" \
          --launch-configuration-name "$NEW_LC_NAME" \
          --region "$REGION"

        log "  ASG $ASG_NAME updated to $NEW_LC_NAME"
    fi

    log "  Done: $ASG_NAME"
done

log "All ASGs updated with AMI $AMI_ID"

#!/usr/bin/env bash
# Enables GuardDuty in ca-central-1. Needs the Paid plan, and the 30-day free trial starts now.
set -euo pipefail
source config/env.sh; source config/state.sh
DET="$(aws guardduty list-detectors --query 'DetectorIds[0]' --output text)"
if [ "$DET" = "None" ] || [ -z "$DET" ]; then
  DET="$(aws guardduty create-detector --enable --finding-publishing-frequency FIFTEEN_MINUTES --tags project=zt-lab --query DetectorId --output text)"
fi
save GD_DETECTOR_ID "$DET"
echo "GuardDuty enabled on $(date -u +%Y-%m-%d). Disable it before the 30-day trial ends."
aws guardduty get-detector --detector-id "$DET" --query 'Features[].{Feature:Name,Status:Status}' --output table

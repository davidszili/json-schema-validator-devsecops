#!/usr/bin/env bash
# usage: scripts/dd-import.sh "<DefectDojo scan_type>" <report-file> "<test title>"
set -euo pipefail
scan_type="$1"
file="$2"
test_title="${3:-$1}"
[ -s "$file" ] || { echo "report $file missing or empty, skipping"; exit 0; }

curl -sS --fail-with-body -X POST "$DD_URL/api/v2/reimport-scan/" \
  -H "Authorization: Token $DD_API_KEY" \
  -F "scan_type=$scan_type" \
  -F "test_title=$test_title" \
  -F "file=@$file" \
  -F "product_type_name=${DD_PRODUCT_TYPE:-DevSecOps Capstone}" \
  -F "product_name=${DD_PRODUCT:-json-schema-validator}" \
  -F "engagement_name=${DD_ENGAGEMENT:-CI/CD pipeline}" \
  -F "auto_create_context=true" \
  -F "active=true" \
  -F "verified=false" \
  -F "close_old_findings=true" \
  -F "minimum_severity=Info" \
  -F "build_id=${GITHUB_RUN_NUMBER:-local}" \
  -F "commit_hash=${GITHUB_SHA:-}" \
  -F "branch_tag=${GITHUB_REF_NAME:-}" \
  | jq '{test: .test, scan_type: .scan_type, statistics: .statistics}'

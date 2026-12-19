#!/usr/bin/env bash
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/lib.sh
source "$script_dir/lib.sh"

output_dir="${OUTPUT_DIR:-out/limier}"
pr_number="${PULL_REQUEST_NUMBER:-}"
reason="${FAILURE_REASON:-Limier did not finish before producing a review report. Check the workflow logs and rerun this check.}"

ensure_safe_output_dir "$output_dir"
mkdir -p "$output_dir"
clean_output_dir_artifacts "$output_dir"

markdown="# Limier Build Summary

- Status: \`rerun\`
- Operator recommendation: \`rerun\`
- Why: ${reason}
"

printf "%s" "$markdown" >"$output_dir/build-summary.md"
printf "%s" "$markdown" >"$output_dir/summary.md"
printf "%s" "$markdown" >"$output_dir/comment.md"

if [ -n "$pr_number" ] && printf "%s\n" "$pr_number" | grep -Eq '^[1-9][0-9]*$'; then
  printf "%s\n" "$pr_number" >"$output_dir/pr.txt"
  pr_json=", \"pr_number\": ${pr_number}"
else
  pr_json=""
fi

escaped_dir="$(json_escape "$output_dir")"
escaped_reason="$(json_escape "$reason")"

cat >"$output_dir/status.json" <<EOF
{
  "status": "rerun",
  "operator_recommendation": "rerun",
  "message": "${escaped_reason}",
  "summary_path": "${escaped_dir}/summary.md",
  "build_summary_path": "${escaped_dir}/build-summary.md",
  "comment_path": "${escaped_dir}/comment.md",
  "status_path": "${escaped_dir}/status.json",
  "policy_exit_code": 2${pr_json}
}
EOF

if [ -n "${GITHUB_OUTPUT:-}" ]; then
  {
    echo "wrote=true"
    echo "build-summary-path=${output_dir}/build-summary.md"
    echo "summary-path=${output_dir}/summary.md"
    echo "comment-path=${output_dir}/comment.md"
    echo "status-path=${output_dir}/status.json"
  } >>"$GITHUB_OUTPUT"
fi

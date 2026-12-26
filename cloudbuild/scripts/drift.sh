#!/bin/sh
# Drift check: a read-only terraform plan in every layer, compared with what is expected given
# what is running right now (Phase 7A design, sections 5 and 8). Runs in the pinned
# hashicorp/terraform image (sh, not bash), as ci-drift, after the "look" step in drift.yaml.
#
# terraform plan -detailed-exitcode:  0 = no changes   2 = changes   1 = error
#
# Expected:     nothing running                        session in progress
#   bootstrap   0                                      0
#   foundation  0                                      0
#   data        0 (planned with the default NEVER)     0 (planned with ALWAYS)
#   cluster     2, exactly "1 to add" (the cluster)    0
#   analytics   0                                      0
#   ci          0                                      0
#   monitoring  0                                      0
#
# Read-only: -lock=false (ci-drift can't write lock files, and a plan never writes state),
# no -out (a saved plan can hold sensitive values), never apply.
#
# Inputs: TF_VAR_project_id, TF_VAR_admin_member, TF_VAR_github_app_installation_id,
# TF_VAR_github_repo_uri (from drift.yaml), and two files from the look step. DRIFT_WORKSPACE
# overrides /workspace for a test run on the Mac. Values are never echoed.

set -u

W="${DRIFT_WORKSPACE:-/workspace}"
LAYERS="bootstrap foundation data cluster analytics ci monitoring"

for v in TF_VAR_project_id TF_VAR_admin_member TF_VAR_github_app_installation_id TF_VAR_github_repo_uri; do
    eval "val=\${$v:-}"
    if [ -z "$val" ]; then
        echo "FAILED: $v is empty (is the trigger missing its substitutions?)"
        exit 1
    fi
done

export TF_IN_AUTOMATION=1
export TF_PLUGIN_CACHE_DIR="$W/.terraform-plugin-cache"
mkdir -p "$TF_PLUGIN_CACHE_DIR"

sql_policy="$(cat "$W/drift-sql-policy")"
cluster="$(cat "$W/drift-cluster")"

case "$sql_policy" in
    ALWAYS | NEVER) ;;
    *)
        echo "FAILED: unexpected Cloud SQL activation policy '${sql_policy}' (instance missing?)"
        exit 1
        ;;
esac

if [ -n "$cluster" ]; then cluster_state="up"; else cluster_state="absent"; fi
echo "Running now: Cloud SQL ${sql_policy}, cluster ${cluster_state}"

summary=""
failed=0

for layer in $LAYERS; do
    dir="infra/terraform/${layer}"
    expected=0
    var_arg=""
    note=""

    if [ "$layer" = "data" ] && [ "$sql_policy" = "ALWAYS" ]; then
        var_arg="-var=activation_policy=ALWAYS"
    fi
    if [ "$layer" = "cluster" ] && [ "$cluster_state" = "absent" ]; then
        expected=2
    fi

    echo
    echo "=== ${layer} (expected exit ${expected})"

    if ! terraform -chdir="$dir" init -input=false -lockfile=readonly -no-color \
        -backend-config="bucket=${TF_VAR_project_id}-tfstate" >"$W/drift-init-${layer}.log" 2>&1; then
        cat "$W/drift-init-${layer}.log"
        code=1
        note="init failed"
    else
        # $var_arg is unquoted on purpose: empty means no argument at all.
        # shellcheck disable=SC2086
        terraform -chdir="$dir" plan -input=false -lock=false -no-color -detailed-exitcode $var_arg \
            >"$W/drift-plan-${layer}.log" 2>&1
        code=$?
        cat "$W/drift-plan-${layer}.log"
    fi

    verdict="ok"
    if [ "$code" -eq 1 ]; then
        verdict="ERROR"
        [ -z "$note" ] && note="plan failed (denied? network?), see above"
    elif [ "$code" -ne "$expected" ]; then
        verdict="DRIFT"
        note="plan differs from the code, see above"
    elif [ "$code" -eq 2 ]; then
        # cluster while absent: the only change allowed is creating the cluster itself.
        if grep -q "^Plan: 1 to add, 0 to change, 0 to destroy" "$W/drift-plan-${layer}.log" &&
            grep -q "google_container_cluster.main will be created" "$W/drift-plan-${layer}.log"; then
            note="cluster absent, as expected"
        else
            verdict="DRIFT"
            note="cluster absent, but the plan is more than creating it"
        fi
    fi

    [ "$verdict" = "ok" ] || failed=1
    summary="${summary}$(printf '%-11s %-9s %-5s %-7s %s' "$layer" "$expected" "$code" "$verdict" "$note")
"
done

echo
echo "=== Drift summary (Cloud SQL ${sql_policy}, cluster ${cluster_state})"
printf '%-11s %-9s %-5s %-7s %s\n' "layer" "expected" "got" "result" "note"
printf '%s' "$summary"

if [ "$failed" -ne 0 ]; then
    echo
    echo "FAILED: drift or errors above. Read that layer's plan; revert or adopt (docs/phase-5-terraform.md, section 7)."
    exit 1
fi
echo
echo "OK: every layer matches its code."

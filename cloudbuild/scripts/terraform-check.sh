#!/bin/sh
# PR check: Terraform formatting and validation in every layer, with NO credentials
# (Phase 7A design, section 5). Runs in the pinned hashicorp/terraform image, which has sh.
#   init -backend=false   downloads providers only; never touches state or Google Cloud
#   -lockfile=readonly    fails instead of editing a lock file that lacks linux_amd64
set -eu

export TF_IN_AUTOMATION=1
export TF_PLUGIN_CACHE_DIR=/workspace/.terraform-plugin-cache
mkdir -p "$TF_PLUGIN_CACHE_DIR"

echo "--- fmt"
terraform fmt -check -recursive -diff infra/terraform

for layer in infra/terraform/*/; do
  echo "--- validate ${layer}"
  terraform -chdir="$layer" init -input=false -backend=false -lockfile=readonly -no-color >/dev/null
  terraform -chdir="$layer" validate -no-color
done

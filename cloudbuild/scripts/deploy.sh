#!/usr/bin/env bash
# Deploy one commit of main to the exit-ticket cluster (Phase 7A design, section 7).
# Runs inside Cloud Build as ci-deploy, from cloudbuild/deploy.yaml, with the repo in /workspace.
#
# Inputs (environment, set by deploy.yaml):
#   PROJECT_ID    Cloud Build's built-in substitution
#   SHORT_SHA     the 7-character commit being deployed = the image tag build-push used
#   SKIP_MIGRATE  "true" for a rollback to code whose migrations are behind the database
#
# Steps: 1 anything to deploy to? (else SKIPPED, green)  2 wait for images  3 credentials
#        4 render with digests  5 setup objects  6 migrate  7 app  8 smoke test
#
# Nothing here reads a secret. The project ID only ever exists in files under /workspace,
# which is thrown away with the build.

set -euo pipefail

: "${PROJECT_ID:?PROJECT_ID is not set}"
: "${SHORT_SHA:?SHORT_SHA is empty: this build has no commit (was it started without a repository source?)}"
SKIP_MIGRATE="${SKIP_MIGRATE:-false}"

REGION=us-east4
CLUSTER=exit-ticket
INSTANCE=exit-ticket-db
NS=exit-ticket
IMAGE_WAIT_SECONDS=900
POLL_SECONDS=20

step() { echo; echo "=== $*"; }

echo "Deploying commit ${SHORT_SHA} (skip migrate: ${SKIP_MIGRATE})"

# --- 1. Is there anything to deploy to? -------------------------------------------------------
# Both answers come from read-only calls (container.developer and cloudsql.viewer). An error
# here (denied, API down) fails the build red: it must never look like a quiet skip.
step "1. Cluster and Cloud SQL state"
cluster_status="$(gcloud container clusters list --region="$REGION" --filter="name=${CLUSTER}" --format="value(status)")"
sql_state="$(gcloud sql instances describe "$INSTANCE" --format="value(state,settings.activationPolicy)")"
echo "cluster ${CLUSTER}: ${cluster_status:-absent}"
echo "cloud sql ${INSTANCE}: ${sql_state}"

if [ "$cluster_status" != "RUNNING" ]; then
    echo
    echo "SKIPPED: cluster down"
    exit 0
fi
if [ "$(echo "$sql_state" | tr -s '[:space:]' ' ' | sed 's/ $//')" != "RUNNABLE ALWAYS" ]; then
    echo
    echo "SKIPPED: Cloud SQL stopped"
    exit 0
fi

# --- 2. Wait for this commit's images ---------------------------------------------------------
# build-push fires on the same push and pushes both images at its very end, so on a merge
# they usually appear a few minutes after this build starts.
#
# Tag -> digest through "gcloud artifacts tags list", which reads only Artifact Registry
# (artifactregistry.reader on the repository). Not "docker images describe": once the Container
# Analysis API is on (needed for provenance), describe also lists the image's metadata
# occurrences and needs containeranalysis.occurrences.list, which ci-deploy has no use for.
# A tag that doesn't exist yet gives empty output, so any error here is a real problem and
# fails at once instead of waiting.
digest_of() {
    local tag_name="projects/${PROJECT_ID}/locations/${REGION}/repositories/exit-ticket/packages/$1/tags/${SHORT_SHA}"
    gcloud artifacts tags list --package="$1" --repository=exit-ticket --location="$REGION" \
        --filter="name=\"${tag_name}\"" --format="value(version.basename())"
}

step "2. Images for ${SHORT_SHA}"
deadline=$((SECONDS + IMAGE_WAIT_SECONDS))
declare -A digests
for image in api web; do
    while :; do
        if ! digest="$(digest_of "$image" 2>/tmp/tags-error)"; then
            cat /tmp/tags-error
            echo "FAILED: ci-deploy can't list ${image} tags in the registry"
            exit 1
        fi
        [ -n "$digest" ] && break
        if [ "$SECONDS" -ge "$deadline" ]; then
            echo "FAILED: no images for ${SHORT_SHA}, check build-push"
            exit 1
        fi
        echo "${image}:${SHORT_SHA} not there yet; checking again in ${POLL_SECONDS}s"
        sleep "$POLL_SECONDS"
    done
    case "$digest" in
        sha256:*) ;;
        *) echo "FAILED: unexpected digest for ${image}:${SHORT_SHA}: ${digest}"; exit 1 ;;
    esac
    digests[$image]="$digest"
    echo "${image}:${SHORT_SHA} found: ${digest}"
done

# --- 3. Credentials, through the cluster's DNS endpoint ---------------------------------------
# No VPN or private pool: the DNS endpoint is reachable from Google's network and checks IAM
# (container.clusters.connect, part of container.developer).
step "3. Credentials"
gcloud container clusters get-credentials "$CLUSTER" --region="$REGION" --dns-endpoint

# --- 4. Render the manifests with this commit's digests ---------------------------------------
# The digests looked up in step 2 go into the manifests, so the cluster runs exactly those
# images (the tags are immutable anyway). The overlay lives in /workspace, next to k8s/, and is
# never committed.
step "4. Render"
api_digest="${digests[api]}"
web_digest="${digests[web]}"

overlay=/workspace/deploy-overlay
rendered=/workspace/rendered.yaml
mkdir -p "$overlay"
cat > "${overlay}/kustomization.yaml" <<EOF
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
resources:
  - ../k8s
images:
  - name: us-east4-docker.pkg.dev/PROJECT_ID/exit-ticket/api
    digest: ${api_digest}
  - name: us-east4-docker.pkg.dev/PROJECT_ID/exit-ticket/web
    digest: ${web_digest}
EOF
kubectl kustomize "$overlay" | sed "s/PROJECT_ID/${PROJECT_ID}/g" > "$rendered"

# Guard: the api digest must be in two places (Deployment and migrate Job), web in one. If
# someone renames an image in k8s/, kustomize silently matches nothing; this catches it.
api_count="$(grep -c "exit-ticket/api@${api_digest}" "$rendered" || true)"
web_count="$(grep -c "exit-ticket/web@${web_digest}" "$rendered" || true)"
if [ "$api_count" -ne 2 ] || [ "$web_count" -ne 1 ]; then
    echo "FAILED: rendered manifests have api digest ${api_count}x (want 2), web ${web_count}x (want 1)"
    exit 1
fi
echo "rendered: api digest 2x, web digest 1x"

# --- 5. Setup objects: Namespace, ConfigMap, ServiceAccount, SecretProviderClass ---------------
# They're the only objects without an "app" label.
step "5. Setup objects"
kubectl apply -f "$rendered" -l '!app'

# --- 6. Migrate -------------------------------------------------------------------------------
# A Job's pod template can't change, so the previous Job goes first. Wait for Complete or
# Failed (kubectl wait can only wait for one condition). On failure: print the logs and stop;
# the old Deployments keep serving.
if [ "$SKIP_MIGRATE" = "true" ]; then
    step "6. Migrate: skipped (_SKIP_MIGRATE=true)"
else
    step "6. Migrate"
    kubectl -n "$NS" delete job migrate --ignore-not-found --wait=true
    kubectl apply -f "$rendered" -l app=migrate
    result=""
    for _ in $(seq 1 72); do
        conditions="$(kubectl -n "$NS" get job migrate -o jsonpath='{range .status.conditions[?(@.status=="True")]}{.type}{" "}{end}')"
        case " $conditions " in
            *" Complete "*) result=complete; break ;;
            *" Failed "*) result=failed; break ;;
        esac
        sleep 5
    done
    kubectl -n "$NS" logs job/migrate -c migrate --tail=50 || true
    if [ "$result" != "complete" ]; then
        kubectl -n "$NS" get pods -l app=migrate || true
        echo "FAILED: migrate Job ${result:-timed out}; the previous version keeps serving"
        exit 1
    fi
    echo "migrate: complete"
fi

# --- 7. App -----------------------------------------------------------------------------------
step "7. App"
kubectl apply -f "$rendered" -l 'app in (api,web)'
for deployment in api web; do
    if ! kubectl -n "$NS" rollout status "deployment/${deployment}" --timeout=300s; then
        kubectl -n "$NS" get pods -o wide || true
        echo "FAILED: ${deployment} rollout; old pods keep serving. Fast path: kubectl -n ${NS} rollout undo deployment/${deployment}"
        exit 1
    fi
done

# --- 8. Smoke test, inside the cluster --------------------------------------------------------
# The api's /readyz checks Postgres. Then the same through nginx, which proves the web pod
# reaches the api Service. Both must answer 200 (urlopen and wget fail on 4xx/5xx).
step "8. Smoke test"
kubectl -n "$NS" exec deploy/api -c api -- python -c \
    "import urllib.request; print('api /readyz', urllib.request.urlopen('http://127.0.0.1:8000/readyz', timeout=5).status)"
kubectl -n "$NS" exec deploy/web -c web -- wget -q -O /dev/null http://127.0.0.1:8080/api/readyz
echo "web /api/readyz 200"

echo
echo "DEPLOYED: ${SHORT_SHA} api@${api_digest} web@${web_digest}"

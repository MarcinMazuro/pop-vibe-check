#!/usr/bin/env bash
# Deploy or undeploy the sentiment model on the Vertex Endpoint, for one
# replay. Used by dataflow/replay.cloudbuild.yaml when _DEPLOY_MODEL is set,
# so a replay can stand its serving replicas up and take them down again
# without a laptop in the loop — a replica bills until it is undeployed.
#
#   serve.sh deploy   <model resource> <endpoint> <machine types, comma-separated>
#   serve.sh undeploy <endpoint>
#
# deploy puts one replica of the model on each listed machine type with an
# equal traffic share. Vertex counts serving CPUs per machine family, so
# replicas on two families (n2 + n2d) double throughput without running
# into one family's quota. On any failure it undeploys whatever it managed
# to deploy before exiting non-zero.
#
# Needs: gcloud credentials with roles/aiplatform.user, python3.
set -euo pipefail

AIPLATFORM_VERSION="1.158.0"  # Same pin as dataflow/ and nlp/training/.
LOCATION="${VERTEX_LOCATION:-europe-central2}"
PROJECT="${VERTEX_PROJECT:-${PROJECT_ID:-}}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
VENV="${SERVE_VENV:-/tmp/serve-venv}"

python_with_sdk() {
  if [[ ! -x "${VENV}/bin/pip" ]]; then
    rm -rf -- "${VENV:?}"
    if ! python3 -m venv "${VENV}" 2>/dev/null; then
      # The cloud-sdk build image ships python3 without ensurepip. Build
      # steps run as root, so the missing package can be added in place.
      rm -rf -- "${VENV:?}"
      apt-get update -qq && apt-get install -y -qq python3-venv >/dev/null
      python3 -m venv "${VENV}"
    fi
    "${VENV}/bin/pip" install --quiet "google-cloud-aiplatform==${AIPLATFORM_VERSION}"
  fi
  (cd "${REPO_ROOT}" && "${VENV}/bin/python" "$@")
}

register() {
  python_with_sdk -m nlp.endpoint.register "$1" --project "${PROJECT}" \
    --location "${LOCATION}" "${@:2}"
}

undeploy() {
  echo "Undeploying every replica from $1."
  register undeploy --endpoint "$1"
}

deploy() {
  local model="$1" endpoint="$2" machine_types="$3"
  local -a types
  IFS=',' read -r -a types <<< "${machine_types}"
  local n=${#types[@]}
  [[ ${n} -ge 1 ]] || { echo "No machine types given." >&2; exit 2; }

  # Anything deployed before a failure is taken down again.
  trap 'echo "Deploy failed; cleaning up." >&2; undeploy "${endpoint}" || true' ERR

  local i=0 share
  for machine in "${types[@]}"; do
    i=$((i + 1))
    # The i-th deployment takes 1/i of the traffic and leaves the rest to
    # the ones already there, so n deployments end up with 1/n each.
    share=$((100 / i))
    echo "Deploying ${model} on ${machine} (${share}% of traffic)."
    register deploy --model "${model}" --endpoint "${endpoint}" \
      --machine-type "${machine}" --traffic-percentage "${share}"
  done
  trap - ERR
}

[[ -n "${PROJECT}" ]] || { echo "Set VERTEX_PROJECT or PROJECT_ID." >&2; exit 2; }

case "${1:-}" in
  deploy)   [[ $# -eq 4 ]] || { echo "usage: $0 deploy <model> <endpoint> <types>" >&2; exit 2; }
            deploy "$2" "$3" "$4" ;;
  undeploy) [[ $# -eq 2 ]] || { echo "usage: $0 undeploy <endpoint>" >&2; exit 2; }
            undeploy "$2" ;;
  *)        echo "usage: $0 deploy|undeploy ..." >&2; exit 2 ;;
esac

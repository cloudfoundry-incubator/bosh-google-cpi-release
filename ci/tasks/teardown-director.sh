#!/usr/bin/env bash

set -e

source ci/ci/tasks/utils.sh

creds_file="${PWD}/director-creds/${cpi_source_branch}-creds.yml"
state_file="${PWD}/director-state/${cpi_source_branch}-manifest-state.json"
cpi_release_name=bosh-google-cpi
deployment_dir="${PWD}/deployment"
google_json_key="${deployment_dir}/google_key.json"
export infrastructure_metadata="${PWD}/infrastructure/metadata"

echo "Creating google json key..."
echo "${google_json_key_data}" > "${google_json_key}"
mkdir -p "$HOME/.config/gcloud/"
cp "${google_json_key}" "$HOME/.config/gcloud/application_default_credentials.json"

read_infrastructure

echo "Setting up artifacts..."
cp ./bosh-cli/bosh-cli-* "${deployment_dir}/bosh" && chmod +x "${deployment_dir}/bosh"
export BOSH_CLI="${deployment_dir}/bosh"

# Export prefixed variables so they are accessible
echo "Populating environment with BOSH_ prefixed vars"
export BOSH_CONFIG="${deployment_dir}/.boshconfig"

echo "Cleaning up BOSH deployments and orphaned resources..."
export BOSH_ENVIRONMENT="${google_address_director_ip}"
export BOSH_CLIENT="admin"

if [[ -f "${creds_file}" ]]; then
  if BOSH_CLIENT_SECRET="$("${BOSH_CLI}" interpolate "${creds_file}" --path /admin_password)" \
     && BOSH_CA_CERT="$("${BOSH_CLI}" interpolate "${creds_file}" --path /director_ssl/ca)"; then
    export BOSH_CLIENT_SECRET BOSH_CA_CERT
  else
    echo "Cannot read director credentials, skipping BOSH-level cleanup"
    BOSH_CLIENT_SECRET=""
  fi

  if [[ -n "${BOSH_CLIENT_SECRET}" ]] && "${BOSH_CLI}" env > /dev/null 2>&1; then
    while IFS=$'\t' read -r deployment _; do
      [[ -z "${deployment}" ]] && continue
      "${BOSH_CLI}" -n -d "${deployment}" delete-deployment --force || true
    done < <("${BOSH_CLI}" deployments --column name 2>/dev/null || true)
    "${BOSH_CLI}" -n clean-up --all || true
  else
    echo "Director unreachable, skipping BOSH-level cleanup"
  fi
else
  echo "No director credentials found, skipping BOSH-level cleanup"
fi

echo "Creating ops files..."
# Use the locally built CPI
cat > "${deployment_dir}/ops_local_cpi.yml" <<EOF
---
- type: replace
  path: /releases/name=${cpi_release_name}?
  value:
    name: ${cpi_release_name}
    url: file://${deployment_dir}/${cpi_release_name}.tgz
EOF

# Use locally sourced stemcell
cat > "${deployment_dir}/ops_local_stemcell.yml" <<EOF
---
- type: replace
  path: /resource_pools/name=vms/stemcell?
  value:
    url: file://${deployment_dir}/stemcell.tgz
EOF

echo "Using bosh version..."
"${BOSH_CLI}" --version

pushd "${deployment_dir}"
  echo "Destroying BOSH Director..."
  "${BOSH_CLI}" delete-env bosh-deployment/bosh.yml \
      --state="${state_file}" \
      --vars-store="${creds_file}" \
      -o bosh-deployment/gcp/cpi.yml \
      -o bosh-deployment/gcp/gcs-blobstore.yml \
      -o bosh-deployment/external-ip-not-recommended.yml \
      -o ops_local_cpi.yml \
      -o ops_local_stemcell.yml \
      -v director_name=micro-google \
      -v internal_cidr="${google_subnetwork_range}" \
      -v internal_gw="${google_subnetwork_gateway}" \
      -v internal_ip="${google_address_director_internal_ip}" \
      -v external_ip="${google_address_director_ip}" \
      --var-file gcp_credentials_json="${google_json_key}" \
      -v project_id="${google_project}" \
      -v zone="${google_zone}" \
      -v "tags=[${google_firewall_internal}, ${google_firewall_external}]" \
      -v network="${google_network}" \
      -v subnetwork="${google_subnetwork}" \
      -v bucket_name="${google_test_bucket_name}" \
     --var-file director_gcs_credentials_json="${google_json_key}" \
     --var-file agent_gcs_credentials_json="${google_json_key}"
popd

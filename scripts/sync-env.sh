#!/usr/bin/env bash
# Keeps env/ in line with the .env.example of the latest release of each repository:
#   - a missing .env is created from that example, with the production values below;
#   - an existing .env is never modified, but a variable it lacks is reported;
#   - a missing password of the role of the API, or key of the stream tokens, is generated,
#     also for an existing installation;
#   - backups that could not be encrypted are reported.
#
# Exits with status 1 when something needs a look, so a deployment stops before it starts.

set -euo pipefail

readonly GITHUB_FILES_URL="https://raw.githubusercontent.com/FloRobart"

# Same branch as the includes of docker-compose.yml
readonly RELEASE_BRANCH="main"

readonly APP_PUBLIC_URL="https://app.anthos.florobart.fr"
readonly API_PUBLIC_URL="https://api.anthos.florobart.fr"
readonly AUTH_PUBLIC_URL="https://api.floraccess.florobart.fr"

project_directory="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
readonly project_directory

# shellcheck source=lib/env-file.sh
source "${project_directory}/scripts/lib/env-file.sh"

temporary_directory="$(mktemp -d)"
readonly temporary_directory
trap 'rm -rf -- "${temporary_directory}"' EXIT

needs_review=false


# Receives the file being built: the message names the final one, the only one left to edit
configure_proxy() {
    echo "To fill in by hand: LETSENCRYPT_EMAIL in env/proxy/.env"
}


configure_database() {
    # PostgreSQL only applies this password when its volume is created: a new one would not
    # reach an existing database, and the old one, then lost, would be the only one that works.
    if [[ -f "${DATABASE_PASSWORD_FILE}" ]]; then
        echo "Kept: ${DATABASE_PASSWORD_FILE}"
        return
    fi

    write_secret_file "${DATABASE_PASSWORD_FILE}" "$(generate_database_password)"
}


# Generated once, then kept: anthos-api-role applies it in PostgreSQL on every deployment.
# Nothing to fill in by hand, so its creation does not stop the deployment.
ensure_api_database_password() {
    if [[ -f "${API_DATABASE_PASSWORD_FILE}" ]]; then
        return
    fi

    write_secret_file "${API_DATABASE_PASSWORD_FILE}" "$(generate_database_password)"
    echo "Created: ${API_DATABASE_PASSWORD_FILE}"
}


# Generated once, then kept: a new key invalidates every stream token in use, which the web
# version then asks again. Nothing to fill in by hand, so its creation does not stop the deployment.
ensure_stream_signing_key() {
    if [[ -f "${STREAM_SIGNING_KEY_FILE}" ]]; then
        return
    fi

    write_secret_file "${STREAM_SIGNING_KEY_FILE}" "$(generate_stream_signing_key)"
    echo "Created: ${STREAM_SIGNING_KEY_FILE}"
}


configure_api() {
    local env_file="$1"

    # Only for the clarity of the file: docker-compose.override.yml forces this role anyway
    set_env_value "${env_file}" DB_USER "${API_DATABASE_ROLE}"

    set_env_value "${env_file}" APP_ENV prod
    set_env_value "${env_file}" BASE_URL "${API_PUBLIC_URL}"
    set_env_value "${env_file}" AUTH_APP_URL "${AUTH_PUBLIC_URL}"
    set_env_value "${env_file}" CORS_ALLOWED_ORIGINS "${APP_PUBLIC_URL}"
}


configure_app() {
    local env_file="$1"

    set_env_value "${env_file}" AUTH_URL "${AUTH_PUBLIC_URL}"
    set_env_value "${env_file}" DATA_URL "${API_PUBLIC_URL}"

    # nginx serves this file to every visitor, from a user that must be able to read it
    chmod 644 "${env_file}"
}


create_env_file() {
    local env_name="$1"
    local example_file="$2"
    local env_file="env/${env_name}/.env"

    # Built aside, then moved in place: an interrupted run must not leave a .env holding the
    # values of the example, which the next run would keep as it is.
    # Same folder as the .env, so that mv only renames it and cannot be interrupted halfway.
    local partial_env_file="${env_file}.partial"

    mkdir -p "env/${env_name}"
    install -m 600 "${example_file}" "${partial_env_file}"
    "configure_${env_name}" "${partial_env_file}"
    mv -- "${partial_env_file}" "${env_file}"

    echo "Created: ${env_file}"
    needs_review=true
}


report_missing_variables() {
    local env_file="$1"
    local example_file="$2"
    local variable_name

    while read -r variable_name; do
        if ! grep -q "^${variable_name}=" "${env_file}"; then
            echo "Missing in ${env_file}: ${variable_name}"
            needs_review=true
        fi
    done < <(sed -n 's/^\([A-Z_][A-Z0-9_]*\)=.*/\1/p' "${example_file}")
}


sync_env_file() {
    local env_name="$1"
    local repository="$2"
    local example_file="${temporary_directory}/${env_name}.env.example"

    curl --fail --silent --show-error --location --output "${example_file}" \
        "${GITHUB_FILES_URL}/${repository}/${RELEASE_BRANCH}/.env.example"

    if [[ -f "env/${env_name}/.env" ]]; then
        report_missing_variables "env/${env_name}/.env" "${example_file}"
        return
    fi

    create_env_file "${env_name}" "${example_file}"
}


cd "${project_directory}"

sync_env_file proxy anthos-proxy
sync_env_file database anthos-database
sync_env_file api anthos-api
sync_env_file app anthos-app

ensure_api_database_password
ensure_stream_signing_key
write_migrations_env

# A deployment backs up the database: better to find out before anything is touched
if ! can_encrypt_backups; then
    echo "To fix: ${BACKUP_ENCRYPTION_REQUIREMENT}"
    needs_review=true
fi

if [[ "${needs_review}" == true ]]; then
    echo "Review env/, then run the command again."
    exit 1
fi

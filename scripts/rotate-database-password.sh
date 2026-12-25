#!/usr/bin/env bash
# Changes the passwords of the database in PostgreSQL and in env/database/secrets/: the one of its
# owner and the one of the role of the API. Then restarts the API, which reads its password from there.

set -euo pipefail

project_directory="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
readonly project_directory

# shellcheck source=lib/env-file.sh
source "${project_directory}/scripts/lib/env-file.sh"


print_usage() {
    cat <<EOF
Utilisation : $(basename "$0") [-h] [nouveau_mot_de_passe]

À quoi sert ce script :
  Change les mots de passe de la base dans PostgreSQL et dans env/database/secrets/ :
  celui de son propriétaire et celui du rôle de l'API (${API_DATABASE_ROLE}).
  Redémarre ensuite l'API, coupée quelques secondes. La base doit être démarrée.

Arguments :
  nouveau_mot_de_passe  Le nouveau mot de passe du propriétaire, avec uniquement des
                        lettres et des chiffres. Généré s'il est omis, ce qui est
                        conseillé : un mot de passe donné ici reste dans l'historique
                        du terminal. Celui de l'API est toujours généré.

Options :
  -h                    Affiche cette aide.

Les mots de passe ne sont jamais affichés. Ils se lisent dans ${DATABASE_PASSWORD_FILE}
et ${API_DATABASE_PASSWORD_FILE}.
EOF
}


exit_with_error() {
    local message="$1"

    echo "Erreur : ${message}" >&2
    echo "Voir : $(basename "$0") -h" >&2
    exit 1
}


# The password goes unescaped in a connection URL and in the SQL statement below
check_password_format() {
    local password="$1"

    if [[ ! "${password}" =~ ^[A-Za-z0-9]+$ ]]; then
        exit_with_error "le mot de passe ne doit contenir que des lettres et des chiffres."
    fi
}


# Once PostgreSQL has changed, a file that cannot be updated would break the API
check_password_file() {
    local password_file="$1"

    if [[ ! -w "${password_file}" ]]; then
        exit_with_error "${password_file} n'existe pas ou ne peut pas être modifié."
    fi
}


# Sent through standard input: a command argument would be visible in the process list
change_password_in_postgresql() {
    local role="$1"
    local new_password="$2"

    printf "ALTER ROLE %s PASSWORD '%s';\n" "${role}" "${new_password}" \
        | docker compose exec -T anthos-database \
            sh -c 'psql --quiet -v ON_ERROR_STOP=1 -U "${POSTGRES_USER}" -d "${POSTGRES_DB}"'
}


# Only the API, which reads its password when it starts. PostgreSQL reads the file of the owner at
# its first start only, and anthos-migrate and anthos-api-role read the new files at the next
# deployment. Forced, because Compose does not detect a change in a mounted file.
restart_api() {
    docker compose up --detach --wait --no-deps --force-recreate anthos-api
}


while getopts ":h" option; do
    case "${option}" in
        h)
            print_usage
            exit 0
            ;;
        *)
            exit_with_error "option inconnue -${OPTARG}."
            ;;
    esac
done
shift "$((OPTIND - 1))"

if [[ "$#" -gt 1 ]]; then
    exit_with_error "trop d'arguments."
fi

owner_password="${1:-$(generate_database_password)}"
readonly owner_password

api_password="$(generate_database_password)"
readonly api_password

check_password_format "${owner_password}"

cd "${project_directory}"

check_password_file "${DATABASE_PASSWORD_FILE}"
check_password_file "${API_DATABASE_PASSWORD_FILE}"

# The API first: if its role does not exist yet, the script stops before changing anything.
# Restarted at once, so that a failure on the owner cannot leave it with an outdated password.
change_password_in_postgresql "${API_DATABASE_ROLE}" "${api_password}"
write_secret_file "${API_DATABASE_PASSWORD_FILE}" "${api_password}"
restart_api

change_password_in_postgresql CURRENT_USER "${owner_password}"
write_secret_file "${DATABASE_PASSWORD_FILE}" "${owner_password}"
write_migrations_env

echo "Mots de passe de la base changés. Ils se lisent dans ${DATABASE_PASSWORD_FILE} et ${API_DATABASE_PASSWORD_FILE}."

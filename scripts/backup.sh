#!/usr/bin/env bash
# Writes encrypted backups of Anthos to a folder, then removes the oldest ones:
#   - a compressed dump of the database;
#   - an archive of the music files, taken right after the dump, so that both describe
#     almost the same moment: the database tells which music files exist.
# Anthos runs on this machine, or on a server reached through SSH: the backups are encrypted
# there, and only a public key is on that machine. It can write backups, but not read them.

set -euo pipefail

readonly BACKUP_RETENTION_COUNT="${BACKUP_RETENTION_COUNT:-30}"

# Each backup of the music files is a full copy of them, as heavy as their volume: far fewer are kept
readonly TRACKS_BACKUP_RETENTION_COUNT="${TRACKS_BACKUP_RETENTION_COUNT:-2}"

# "false" backs up the database alone, as deploy.sh does. Any other value keeps the music files,
# so that a typing error never leaves them out.
readonly BACKUP_TRACK_FILES="${BACKUP_TRACK_FILES:-true}"

# With an explicit project name, Compose does not read the files of the repositories on
# GitHub, so a backup still works when GitHub is down
readonly COMPOSE_PROJECT="${COMPOSE_PROJECT_NAME:-anthos}"

# Without the privileges: they name the role of the API, which a new empty database does not have
# yet, so the restoration would fail. anthos-api-role grants them again at the next deployment.
# shellcheck disable=SC2016 # Expanded by the shell of the database container
readonly PG_DUMP_COMMAND='pg_dump --no-privileges -U "${POSTGRES_USER}" -d "${POSTGRES_DB}"'

# The music files and their covers, in the container of the API (volume anthos_track_storage).
# Docker builds the archive itself, as the image of the API has neither a shell nor tar.
# The final "/." puts the content of the folder at the root of the archive, so that it can be
# copied back into the volume. The uploads in progress come along: the API deletes them when it starts.
readonly TRACK_STORAGE_PATH="/app/storage/."

project_directory="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
readonly project_directory

# shellcheck source=lib/env-file.sh
source "${project_directory}/scripts/lib/env-file.sh"
# shellcheck source=lib/backup-helpers.sh
source "${project_directory}/scripts/lib/backup-helpers.sh"


print_usage() {
    cat <<EOF
Utilisation : $(basename "$0") [-h] [-p port] [-o dossier] [source]

À quoi sert ce script :
  Sauvegarde Anthos dans deux fichiers de même date, chiffrés avec la clé publique de
  env/backup-recipients.txt :
    - la base, compressée. Les ${BACKUP_RETENTION_COUNT} dernières sauvegardes du dossier sont gardées
      (BACKUP_RETENTION_COUNT pour changer ce nombre) ;
    - les fichiers de musique et leurs pochettes, juste après la base. Chaque sauvegarde en est
      une copie complète : seules les ${TRACKS_BACKUP_RETENTION_COUNT} dernières du dossier sont gardées
      (TRACKS_BACKUP_RETENTION_COUNT pour changer ce nombre).

  BACKUP_TRACK_FILES=false sauvegarde la base seule, comme le fait deploy.sh.

Source : le dossier anthos-wrapper où tourne Anthos.
  - Un chemin sur cette machine. Par défaut : ${project_directory}
  - Ou [utilisateur@]serveur:chemin, pour passer par SSH. Le chemin est absolu, ou relatif
    au dossier personnel. Les sauvegardes sont chiffrées sur le serveur : seule la version
    chiffrée passe par SSH, et age n'est pas nécessaire sur cette machine.

Options :
  -p port      Port SSH. Par défaut, celui de ~/.ssh/config, sinon 22.
  -o dossier   Où écrire les sauvegardes. Par défaut : ${project_directory}/backups
  -h           Affiche cette aide.

Exemples :
  $(basename "$0")
  BACKUP_TRACK_FILES=false $(basename "$0")
  $(basename "$0") -p 2222 -o ~/sauvegardes floris@app.anthos.florobart.fr:/srv/anthos-wrapper
EOF
}


backup_database() {
    local backup_file="${output_directory}/anthos_${backup_date}.sql.gz.age"

    write_backup_from_source "${backup_file}" \
        "docker compose --project-name ${COMPOSE_PROJECT@Q} exec -T anthos-database sh -c ${PG_DUMP_COMMAND@Q} \
            | gzip \
            | ${ENCRYPT_COMMAND}"

    remove_oldest_backups "${output_directory}" 'anthos_*.sql.gz.age' "${BACKUP_RETENTION_COUNT}"

    echo "Backup written: ${backup_file}"
}


# Not compressed: music files already are, and gzip would only spend time on them
backup_track_files() {
    local backup_file="${output_directory}/anthos-tracks_${backup_date}.tar.age"

    write_backup_from_source "${backup_file}" \
        "docker compose --project-name ${COMPOSE_PROJECT@Q} cp anthos-api:${TRACK_STORAGE_PATH@Q} - \
            | ${ENCRYPT_COMMAND}"

    # Not "anthos_": that prefix belongs to the backups of the database
    remove_oldest_backups "${output_directory}" 'anthos-tracks_*.tar.age' "${TRACKS_BACKUP_RETENTION_COUNT}"

    echo "Backup written: ${backup_file}"
}


parse_backup_arguments "${project_directory}" "$@"
require_backup_source

# The same date for both files, so that the music files of a dump are easy to find
backup_date="$(date +%Y-%m-%d_%H-%M-%S)"
readonly backup_date

backup_database

if [[ "${BACKUP_TRACK_FILES}" != false ]]; then
    backup_track_files
fi

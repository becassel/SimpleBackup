#!/bin/bash

# simplebackup.sh. A simple script for backing up and restoring data from named
# directories.
# Copyright (C) 2025 Benjamin Cassell
#
# This program is free software: you can redistribute it and/or modify it under
# the terms of the GNU General Public License as published by the Free Software
# Foundation, either version 3 of the License, or (at your option) any later
# version.
#
# This program is distributed in the hope that it will be useful, but WITHOUT
# ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS
# FOR A PARTICULAR PURPOSE.  See the GNU General Public License for more
# details.
#
# You should have received a copy of the GNU General Public License along with
# this program.  If not, see <http://www.gnu.org/licenses/>.


# Associative arrays, `declare -g` and `[[ -v array[key] ]]` all need Bash 4.3
# or newer.
if (( BASH_VERSINFO[0] < 4 || (BASH_VERSINFO[0] == 4 && BASH_VERSINFO[1] < 3) )); then
	echo "SimpleBackup requires Bash 4.3 or newer (found ${BASH_VERSION}). Not loading." >&2
	# shellcheck disable=SC2317
	return 1 2>/dev/null || exit 1
fi


SIMPLEBACKUP_CONFIG_DIR="${HOME}/.simplebackup"


################################################################################
# Internal helpers. These are not intended to be called directly.
################################################################################


# Print an error message to stderr.
_sbup_err() {
	echo "${*}" >&2
}


# Validate a key name. Keys become file names inside the configuration
# directory, so they are restricted to letters, digits, '.', '_' and '-', and
# may not start with '.' or '-'. This prevents keys like "../.bashrc" from
# escaping the configuration directory.
# Arguments:
#   $1 - The key to validate.
_sbup_validate_key() {
	local key="${1}"
	if [[ -z "${key}" ]]; then
		_sbup_err "Key not provided. Aborting."
		return 1
	fi
	if [[ ! "${key}" =~ ^[A-Za-z0-9_][A-Za-z0-9._-]*$ ]]; then
		_sbup_err "Invalid key \"${key}\". Keys may only contain letters, digits, '.', '_' and '-', and may not start with '.' or '-'. Aborting."
		return 1
	fi
}


# Make sure the configuration directory exists, creating it if needed.
_sbup_ensure_config_dir() {
	if [[ ! -d "${SIMPLEBACKUP_CONFIG_DIR}" ]]; then
		mkdir -p "${SIMPLEBACKUP_CONFIG_DIR}" || {
			_sbup_err "Error creating configuration directory \"${SIMPLEBACKUP_CONFIG_DIR}\". Aborting."
			return 1
		}
	fi
}


# Validate a key and make sure its configuration file exists.
# Arguments:
#   $1 - The key to check.
_sbup_require_key() {
	local key="${1}"
	_sbup_validate_key "${key}" || return 1
	if [[ ! -d "${SIMPLEBACKUP_CONFIG_DIR}" ]]; then
		_sbup_err "SimpleBackup configuration directory \"${SIMPLEBACKUP_CONFIG_DIR}\" not found. Add a key with sbup-add first. Aborting."
		return 1
	fi
	if [[ ! -f "${SIMPLEBACKUP_CONFIG_DIR}/${key}" ]]; then
		_sbup_err "Key \"${key}\" not found in SimpleBackup configuration. Aborting."
		return 1
	fi
}


# Ask the user a yes / no question. Returns 0 for yes, 1 for no or anything
# else.
# Arguments:
#   $1 - The prompt to display.
_sbup_confirm() {
	local yes_no
	read -p "${1} [Y/N]? " -n 1 -r yes_no
	echo
	case "${yes_no}" in
		y|Y) return 0 ;;
		n|N) return 1 ;;
		*)
			_sbup_err "Invalid option \"${yes_no}\". Please explicitly use [Y/N]."
			return 1
			;;
	esac
}


# Print the absolute form of a path, so that the stored configuration does not
# depend on the directory the commands are later run from. A leading "~" is
# expanded, in case it was quoted on the command line. The path does not need
# to exist.
# Arguments:
#   $1 - The path to resolve.
_sbup_abspath() {
	local path="${1}"
	# shellcheck disable=SC2088 # Matching a literal (quoted) tilde on purpose.
	if [[ "${path}" == "~" || "${path}" == "~/"* ]]; then
		path="${HOME}${path:1}"
	fi

	if [[ -d "${path}" ]]; then
		(cd -- "${path}" && pwd -P)
	elif realpath -m -- "${path}" 2>/dev/null; then
		:
	elif [[ "${path}" == /* ]]; then
		echo "${path}"
	else
		echo "${PWD}/${path}"
	fi
}


# Succeed if two absolute paths are the same, or if either one is inside the
# other. Syncing between such paths would either do nothing or have rsync copy
# (and --delete) the backup into itself.
# Arguments:
#   $1, $2 - The absolute paths to compare.
_sbup_paths_overlap() {
	# Strip a trailing slash so that "/" becomes "", which overlaps everything.
	local a="${1%/}"
	local b="${2%/}"
	[[ -z "${a}" || -z "${b}" || "${a}" == "${b}" || "${a}" == "${b}"/* || "${b}" == "${a}"/* ]]
}


# List the top level of a directory as rsync sees it, i.e. without anything
# excluded by the filters. The directory itself is always the first line, so a
# single line means there is nothing in there to sync.
# Arguments:
#   $1 - The absolute path of the directory to list.
#   $2 .. $n - The rsync exclude arguments to apply.
_sbup_list_dir() {
	local dir="${1}"
	shift
	rsync -dlD --list-only "${@}" "${dir}/"
}


# Copy files between the source and destination of a key. Shared by sbup-save
# and sbup-load.
# Arguments:
#   $1 - "save" (source to destination) or "load" (destination to source).
#   $2 .. $n - The key and any options (-n / --dry-run), in any order.
_sbup_sync() {
	local direction="${1}"
	shift

	# Options are accepted before or after the key. Anything unexpected is an
	# error rather than being ignored, since guessing wrong could delete files.
	local dry_run=0 options_done=0 arg
	local keys=()
	for arg in "${@}"; do
		if (( options_done )) || [[ "${arg}" != -* ]]; then
			keys+=("${arg}")
			continue
		fi
		case "${arg}" in
			-n|--dry-run) dry_run=1 ;;
			--) options_done=1 ;;
			*)
				_sbup_err "Unknown option \"${arg}\". Aborting."
				return 1
				;;
		esac
	done
	if (( ${#keys[@]} > 1 )); then
		_sbup_err "Expected a single key, but got ${#keys[@]}: ${keys[*]}. Aborting."
		return 1
	fi

	local key="${keys[0]}"
	sbup-loadconfig "${key}" || return 1

	if ! command -v rsync >/dev/null 2>&1; then
		_sbup_err "rsync is required but was not found. Aborting."
		return 1
	fi

	# Relative paths would be resolved against whatever directory we happen to
	# be in right now, which could point rsync --delete at the wrong place.
	local path
	for path in "${SIMPLEBACKUP_SOURCE}" "${SIMPLEBACKUP_DESTINATION}"; do
		if [[ "${path}" != /* ]]; then
			_sbup_err "Key \"${key}\" uses the relative path \"${path}\". Re-add it with sbup-add to store absolute paths. Aborting."
			return 1
		fi
	done

	# Both directories must exist at this point in time.
	if [[ ! -d "${SIMPLEBACKUP_SOURCE}" ]]; then
		_sbup_err "Source \"${SIMPLEBACKUP_SOURCE}\" is not a directory. Aborting."
		return 1
	fi
	if [[ ! -d "${SIMPLEBACKUP_DESTINATION}" ]]; then
		_sbup_err "Destination \"${SIMPLEBACKUP_DESTINATION}\" is not a directory. Aborting."
		return 1
	fi

	# Re-check for overlap using the real (symlink-resolved) locations, in case
	# anything changed since the key was added.
	local real_source real_destination
	real_source="$(cd -- "${SIMPLEBACKUP_SOURCE}" && pwd -P)" || return 1
	real_destination="$(cd -- "${SIMPLEBACKUP_DESTINATION}" && pwd -P)" || return 1
	if _sbup_paths_overlap "${real_source}" "${real_destination}"; then
		_sbup_err "Source \"${real_source}\" and destination \"${real_destination}\" are the same or nested inside one another. Aborting."
		return 1
	fi

	local from to verb
	if [[ "${direction}" == "save" ]]; then
		from="${SIMPLEBACKUP_SOURCE}"
		to="${SIMPLEBACKUP_DESTINATION}"
		verb="Saving"
	else
		from="${SIMPLEBACKUP_DESTINATION}"
		to="${SIMPLEBACKUP_SOURCE}"
		verb="Loading"
	fi

	# Turn the list of filters (i.e. each key in the associative array) into an
	# array of exclude arguments.
	local filters=("${!SIMPLEBACKUP_FILTERS[@]}")
	filters=("${filters[@]/#/--exclude=}")

	# If there is nothing to copy, the sync would only delete. That is far more
	# likely to be an unmounted drive or a wrong path than something the user
	# wants, so ask first. Failing to list a directory (no output at all) is
	# treated as the unsafe case.
	local from_listing to_listing
	from_listing="$(_sbup_list_dir "${from}" "${filters[@]}")"
	to_listing="$(_sbup_list_dir "${to}" "${filters[@]}")"
	if [[ "${from_listing}" != *$'\n'* ]] && [[ -z "${to_listing}" || "${to_listing}" == *$'\n'* ]]; then
		_sbup_err "Warning: \"${from}\" has no files to copy (is a drive not mounted?). ${verb} will delete everything in \"${to}\" that doesn't match a filter."
		if (( ! dry_run )) && ! _sbup_confirm "Continue anyway"; then
			_sbup_err "${verb} files for key \"${key}\" cancelled. Aborting."
			return 1
		fi
	fi

	local rsync_options=(-a --delete)
	if (( dry_run )); then
		rsync_options+=(--dry-run --itemize-changes)
		echo "Dry run: ${verb} files for configuration \"${key}\" (\"${from}\" -> \"${to}\"). Nothing will be modified."
	else
		echo "${verb} files for configuration \"${key}\" (\"${from}\" -> \"${to}\")."
	fi

	if ! rsync "${rsync_options[@]}" "${filters[@]}" "${from}/" "${to}/"; then
		_sbup_err "${verb} files failed. Aborting."
		return 1
	fi
}


################################################################################
# Configuration file handling.
################################################################################


# Create the SimpleBackup configuration directory. Running this is optional
# (sbup-add creates the directory on demand) and safe to repeat: existing keys
# are never touched.
sbup-config() {
	if [[ -d "${SIMPLEBACKUP_CONFIG_DIR}" ]]; then
		echo "SimpleBackup configuration directory \"${SIMPLEBACKUP_CONFIG_DIR}\" already exists."
		return 0
	fi
	echo "Creating SimpleBackup configuration directory \"${SIMPLEBACKUP_CONFIG_DIR}\"."
	_sbup_ensure_config_dir
}


# Write a configuration file for a specified key. Assumes that values have
# already been loaded for the following constants: SIMPLEBACKUP_SOURCE,
# SIMPLEBACKUP_DESTINATION, SIMPLEBACKUP_FILTERS.
#
# SIMPLEBACKUP_SOURCE is a path to the source folder that will be copied from
# during save and copied to during load.
#
# SIMPLEBACKUP_DESTINATION is a path to the destination folder that will be
# copied to during save and copied from during load.
#
# SIMPLEBACKUP_FILTERS are a list of rsync-patterned exclude filters that will
# be applied to the copy. It will prevent copying / deleting any files matching
# these filter patterns. This is stored as an associative array where each key
# is one of the filters (with a blank corresponding value).
#
# Arguments:
#   $1 - The key of the configuration to write out.
sbup-writeconfig() {
	local key="${1}"
	_sbup_validate_key "${key}" || return 1
	_sbup_ensure_config_dir || return 1
	local config_file="${SIMPLEBACKUP_CONFIG_DIR}/${key}"
	local temp_file="${SIMPLEBACKUP_CONFIG_DIR}/.${key}.tmp"

	# The `source` command makes variables local-only by default. That means
	# that the loadconfig command wouldn't actually load anything if the
	# variables didn't already exist as global. To avoid this, we save them
	# with alternate names, and then reset the global variables in loadconfig.
	local SIMPLEBACKUP_CONFIG_SOURCE="${SIMPLEBACKUP_SOURCE}"
	local SIMPLEBACKUP_CONFIG_DESTINATION="${SIMPLEBACKUP_DESTINATION}"
	local -A SIMPLEBACKUP_CONFIG_FILTERS=()
	local filter_key
	for filter_key in "${!SIMPLEBACKUP_FILTERS[@]}"; do
		SIMPLEBACKUP_CONFIG_FILTERS["${filter_key}"]="${SIMPLEBACKUP_FILTERS[${filter_key}]}"
	done

	# Write to a temporary file first and then move it into place, so that a
	# failed write never leaves a half-written configuration behind.
	if ! cat <<EOF > "${temp_file}"
#!/bin/bash
# Configuration values for the SimpleBackup script.

$(declare -p SIMPLEBACKUP_CONFIG_SOURCE)
$(declare -p SIMPLEBACKUP_CONFIG_DESTINATION)
$(declare -p SIMPLEBACKUP_CONFIG_FILTERS)

EOF
	then
		rm -f "${temp_file}"
		_sbup_err "Error while writing configuration file \"${config_file}\". Aborting."
		return 1
	fi

	if ! mv -f "${temp_file}" "${config_file}"; then
		rm -f "${temp_file}"
		_sbup_err "Error while writing configuration file \"${config_file}\". Aborting."
		return 1
	fi
}


# Load the configuration of a specified key into SIMPLEBACKUP_SOURCE,
# SIMPLEBACKUP_DESTINATION and SIMPLEBACKUP_FILTERS.
# Arguments:
#   $1 - The key of the configuration to load.
sbup-loadconfig() {
	local key="${1}"
	_sbup_require_key "${key}" || return 1
	local config_file="${SIMPLEBACKUP_CONFIG_DIR}/${key}"

	# shellcheck disable=SC1090
	if ! source "${config_file}"; then
		_sbup_err "Error while sourcing SimpleBackup configuration file \"${config_file}\". Aborting."
		return 1
	fi

	# The `source` command makes variables local-only by default. That means
	# that this command wouldn't actually load anything if the variables didn't
	# already exist as global. To avoid this, we save them with alternate
	# names, and then reset the global variables here.
	unset SIMPLEBACKUP_SOURCE
	unset SIMPLEBACKUP_DESTINATION
	unset SIMPLEBACKUP_FILTERS
	declare -g SIMPLEBACKUP_SOURCE="${SIMPLEBACKUP_CONFIG_SOURCE}"
	declare -g SIMPLEBACKUP_DESTINATION="${SIMPLEBACKUP_CONFIG_DESTINATION}"
	declare -gA SIMPLEBACKUP_FILTERS=()
	local filter_key
	for filter_key in "${!SIMPLEBACKUP_CONFIG_FILTERS[@]}"; do
		SIMPLEBACKUP_FILTERS["${filter_key}"]="${SIMPLEBACKUP_CONFIG_FILTERS[${filter_key}]}"
	done

	if [[ -z "${SIMPLEBACKUP_SOURCE//[[:space:]]}" ]]; then
		_sbup_err "No source found for key \"${key}\". Aborting."
		return 1
	fi
	if [[ -z "${SIMPLEBACKUP_DESTINATION//[[:space:]]}" ]]; then
		_sbup_err "No destination found for key \"${key}\". Aborting."
		return 1
	fi
}


# Show the configuration of a specified key.
# Arguments:
#   $1 - The key of the configuration to show.
sbup-showconfig() {
	local key="${1}"
	_sbup_require_key "${key}" || return 1
	cat "${SIMPLEBACKUP_CONFIG_DIR}/${key}"
}


################################################################################
# Key management.
################################################################################


# List all configured keys, along with their source and destination.
sbup-list() {
	if [[ ! -d "${SIMPLEBACKUP_CONFIG_DIR}" ]]; then
		echo "No keys configured."
		return 0
	fi

	local config_file key found=0
	for config_file in "${SIMPLEBACKUP_CONFIG_DIR}"/*; do
		[[ -f "${config_file}" ]] || continue
		key="${config_file##*/}"
		_sbup_validate_key "${key}" 2>/dev/null || continue
		found=1
		# Load in a subshell so listing doesn't change the currently loaded
		# configuration.
		(
			if sbup-loadconfig "${key}" 2>/dev/null; then
				echo "${key}: \"${SIMPLEBACKUP_SOURCE}\" <-> \"${SIMPLEBACKUP_DESTINATION}\" (${#SIMPLEBACKUP_FILTERS[@]} filter(s))"
			else
				echo "${key}: (invalid configuration)"
			fi
		)
	done

	if (( ! found )); then
		echo "No keys configured."
	fi
}


# Add a key to the SimpleBackup configuration. The source and destination are
# stored as absolute paths.
# Arguments:
#   $1 - The name of the key to add to the configuration.
#   $2 - The source directory to use for the key.
#   $3 - The destination directory to use for the key.
sbup-add() {
	local key="${1}"
	_sbup_validate_key "${key}" || return 1
	local config_file="${SIMPLEBACKUP_CONFIG_DIR}/${key}"

	if [[ -z "${2//[[:space:]]}" ]]; then
		_sbup_err "Source not provided. Aborting."
		return 1
	fi
	if [[ -z "${3//[[:space:]]}" ]]; then
		_sbup_err "Destination not provided. Aborting."
		return 1
	fi

	local source destination
	source="$(_sbup_abspath "${2}")" || return 1
	destination="$(_sbup_abspath "${3}")" || return 1

	# Abort if the source and destination are the same place or one is inside
	# the other. Note, we don't actually enforce that the source and
	# destination exist at this point in time.
	if [[ "${source}" -ef "${destination}" ]] || _sbup_paths_overlap "${source}" "${destination}"; then
		_sbup_err "Source \"${source}\" and destination \"${destination}\" are the same or nested inside one another. Aborting."
		return 1
	fi

	_sbup_ensure_config_dir || return 1

	# Check if the user wants to overwrite an existing key.
	if [[ -f "${config_file}" ]]; then
		if ! _sbup_confirm "SimpleBackup configuration for key \"${key}\" already exists. Overwrite"; then
			_sbup_err "Adding key \"${key}\" cancelled. Aborting."
			return 1
		fi
	fi

	# Set up env var context so write-config can print it out.
	unset SIMPLEBACKUP_SOURCE
	unset SIMPLEBACKUP_DESTINATION
	unset SIMPLEBACKUP_FILTERS
	declare -g SIMPLEBACKUP_SOURCE="${source}"
	declare -g SIMPLEBACKUP_DESTINATION="${destination}"
	declare -gA SIMPLEBACKUP_FILTERS=()

	sbup-writeconfig "${key}" || return 1

	echo "Key \"${key}\" added to SimpleBackup configuration (\"${source}\" <-> \"${destination}\")."
}


# Remove a key from the SimpleBackup configuration.
# Arguments:
#   $1 - The name of the key to remove from the configuration.
sbup-remove() {
	local key="${1}"
	_sbup_require_key "${key}" || return 1

	if ! rm -f "${SIMPLEBACKUP_CONFIG_DIR}/${key}"; then
		_sbup_err "Unable to remove configuration for key \"${key}\". Aborting."
		return 1
	fi
	echo "Key \"${key}\" removed from SimpleBackup configuration."
}


################################################################################
# Filters.
################################################################################


# Add one or more filters to a key's configuration. Filters use the same syntax
# as rsync's --exclude (because that's what we're passing it to under the hood,
# duh). Duplicate and empty entries are ignored.
# Arguments:
#   $1 - The name of the key to add filters for.
#   $2 .. $n - The filter expressions to add.
sbup-addfilters() {
	local key="${1}"
	sbup-loadconfig "${key}" || return 1

	# Bump out the key and then process all the remaining arguments as filter
	# expressions.
	shift
	local filter
	for filter in "${@}"; do
		if [[ -z "${filter}" ]]; then
			echo "Skipping empty filter."
			continue
		fi
		if [[ -v 'SIMPLEBACKUP_FILTERS[${filter}]' ]]; then
			echo "Skipping duplicate filter \"${filter}\"."
			continue
		fi
		SIMPLEBACKUP_FILTERS["${filter}"]=""
	done

	sbup-writeconfig "${key}"
}


# Remove one or more filters from a key's configuration. Non-present filter
# expressions are ignored.
# Arguments:
#   $1 - The name of the key to remove filters from.
#   $2 .. $n - The filter expressions to remove.
sbup-removefilters() {
	local key="${1}"
	sbup-loadconfig "${key}" || return 1

	# Bump out the key and then process all the remaining arguments as filter
	# expressions.
	shift
	local filter
	for filter in "${@}"; do
		if [[ -z "${filter}" ]] || [[ ! -v 'SIMPLEBACKUP_FILTERS[${filter}]' ]]; then
			echo "Skipping non-present filter \"${filter}\"."
			continue
		fi
		# Quoted so the subscript isn't glob-expanded, and so that filters
		# like "@" or "*" don't unset the whole array.
		unset 'SIMPLEBACKUP_FILTERS[${filter}]'
	done

	sbup-writeconfig "${key}"
}


################################################################################
# Saving and loading.
################################################################################


# Copy files from the configured source to the configured destination.
# Arguments:
#   -n, --dry-run - Optional. Show what would change without changing anything.
#     May be given before or after the key.
#   $1 - The key whose configuration will be used to save.
sbup-save() {
	_sbup_sync save "${@}"
}


# Copy files from the configured destination back to the configured source.
# Arguments:
#   -n, --dry-run - Optional. Show what would change without changing anything.
#     May be given before or after the key.
#   $1 - The key whose configuration will be used to load.
sbup-load() {
	_sbup_sync load "${@}"
}

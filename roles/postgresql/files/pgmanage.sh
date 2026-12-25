#!/usr/bin/env bash
# Lifecycle tool for the repmgr cluster. Run it on the node the command
# targets: init-primary on the primary, init-standby or register on a
# standby, switchover on the promotion target. It never deletes archive
# data; a stale timeline only prints commands. With automatic failover,
# init-primary and init-standby also manage repmgrd on the local node.
set -euo pipefail

if [[ "${EUID}" -ne 0 ]]; then
    echo "pgmanage: this script must run as root." >&2
    exit 1
fi

PGMANAGE_CONF="/etc/pgmanage.conf"
if [[ ! -r "${PGMANAGE_CONF}" ]]; then
    echo "pgmanage: ${PGMANAGE_CONF} is missing or not readable. Run the calopsys.databases.postgresql role." >&2
    exit 1
fi
# shellcheck source=/dev/null
source "${PGMANAGE_CONF}"

# An old pgmanage.conf has no FAILOVER.
FAILOVER="${FAILOVER:-manual}"

# postgres cannot read the caller's cwd, and every path in the script is absolute.
cd /

usage() {
    cat <<EOF
Usage: $(basename "$0") <command> [args]

Commands:
  status             Show repmgr, repmgrd, replication, and backup status.
  init-primary       Set up the local node as the cluster primary.
                     With automatic failover, also start repmgrd.
  init-standby       Clone the local node from backup as a standby.
                     With automatic failover, also start repmgrd.
    [--force]        Destroy the local data directory first.
  switchover         Promote the local standby to primary.
                     repmgr pauses repmgrd during the switchover.
  register           Push a priority change into repmgr.nodes on a standby.
EOF
}

as_pg() {
    runuser -u postgres -- "$@"
}

trim() {
    tr -d '[:space:]'
}

# tr on a here-string leaves a trailing space; an array join avoids that.
join_lines() {
    local line arr=()
    while IFS= read -r line; do
        [[ -n "${line}" ]] && arr+=("${line}")
    done <<< "$1"
    echo "${arr[*]}"
}

# A running repmgrd must not act on the local node while it is set up again.
stop_repmgrd() {
    if [[ "${FAILOVER}" == "automatic" ]]; then
        systemctl stop "${REPMGRD_UNIT}" || true
    fi
}

start_repmgrd() {
    [[ "${FAILOVER}" == "automatic" ]] || return 0

    local libs lib
    libs=$(as_pg psql -p "${PGPORT}" -XtAc "show shared_preload_libraries" 2>/dev/null) || libs=""
    local -a lib_list
    IFS=',' read -ra lib_list <<< "${libs}"
    for lib in "${lib_list[@]}"; do
        lib=$(trim <<< "${lib}")
        if [[ "${lib}" == "repmgr" ]]; then
            systemctl unmask "${REPMGRD_UNIT}" || true
            systemctl enable --now "${REPMGRD_UNIT}"
            return 0
        fi
    done
    echo "pgmanage: warning: PostgreSQL does not load the repmgr library. Restart PostgreSQL, or add repmgr to shared_preload_libraries in a custom template. ${REPMGRD_UNIT} is not started." >&2
}

# A non-terminal run cannot answer the prompt, so it must stop here.
confirm() {
    local prompt="$1"
    if [[ ! -t 0 ]]; then
        echo "pgmanage: this command needs a terminal." >&2
        exit 2
    fi
    local reply
    read -r -p "${prompt}" reply
    if [[ ! "${reply}" =~ ^[Yy]$ ]]; then
        echo "pgmanage: aborted."
        exit 1
    fi
}

# Runs a scalar query against the local server; exits the whole script on
# failure instead of letting set -e kill it with the tool's bare exit code.
query_local() {
    local context="$1" sql="$2" out
    if ! out=$(as_pg psql -p "${PGPORT}" -tAc "${sql}" 2>&1); then
        echo "pgmanage: ${context}: ${out}" >&2
        exit 1
    fi
    trim <<< "${out}"
}

# Exits the whole script on failure like query_local, but reaches a named node instead of the local one.
query_remote() {
    local context="$1" host="$2" sql="$3" out
    if ! out=$(as_pg psql "host=${host} port=${PGPORT} user=${REPMGR_USER} dbname=${REPMGR_DB} connect_timeout=5" -tAc "${sql}" 2>&1); then
        echo "pgmanage: ${context}: ${out}" >&2
        exit 1
    fi
    trim <<< "${out}"
}

# A connection failure counts as "not primary" rather than a fatal error,
# so callers can probe a node without aborting the script.
is_registered_primary() {
    local host="$1" result
    if ! result=$(as_pg psql "host=${host} port=${PGPORT} user=${REPMGR_USER} dbname=${REPMGR_DB} connect_timeout=5" -tAc "select (to_regclass('repmgr.nodes') is not null) and not pg_is_in_recovery()" 2>/dev/null); then
        return 1
    fi
    [[ "$(trim <<< "${result}")" == "t" ]]
}

# An id pinned in REPMGR_CONF must still match repmgr.nodes on the primary,
# or standby register fails with "node ... exists already".
check_node_id() {
    local primary="$1" local_id
    if [[ ! -r "${REPMGR_CONF}" ]]; then
        echo "pgmanage: ${REPMGR_CONF} is missing." >&2
        exit 1
    fi
    # repmgr itself accepts spaces around "=" and an optional quoted value;
    # the last node_id= line wins, matching how repmgr re-reads its config.
    local_id=$(sed -n "s/^[[:space:]]*node_id[[:space:]]*=[[:space:]]*'\?\([0-9]\+\).*/\1/p" "${REPMGR_CONF}" | tail -n 1)
    if [[ -z "${local_id}" ]]; then
        echo "pgmanage: no node_id in ${REPMGR_CONF}." >&2
        exit 1
    fi

    local remote_id
    remote_id=$(query_remote "check_node_id" "${primary}" "select node_id from repmgr.nodes where node_name = '${NODE_NAME}'")
    if [[ -n "${remote_id}" ]] && [[ "${remote_id}" != "${local_id}" ]]; then
        echo "pgmanage: repmgr.nodes on ${primary} holds ${NODE_NAME} as node_id ${remote_id}, but ${REPMGR_CONF} says ${local_id}." >&2
        echo "pgmanage: fix node_id of ${NODE_NAME} in calopsys_postgresql_repmgr_nodes, run the playbook, then retry." >&2
        exit 1
    fi

    local taken_by
    taken_by=$(query_remote "check_node_id" "${primary}" "select node_name from repmgr.nodes where node_id = ${local_id} and node_name <> '${NODE_NAME}'")
    if [[ -n "${taken_by}" ]]; then
        echo "pgmanage: node_id ${local_id} already belongs to ${taken_by} in repmgr.nodes." >&2
        exit 1
    fi
}

# NODES holds node addresses, not roles. A node counts as primary only
# when repmgr.nodes exists there (only "repmgr primary register" creates it)
# and it is not in recovery: after a fresh Ansible run every node still runs
# its own unregistered throwaway cluster and answers "not in recovery".
find_primary() {
    local node primary="" count=0
    for node in "${NODES[@]}"; do
        if is_registered_primary "${node}"; then
            primary="${node}"
            count=$((count + 1))
        fi
    done
    if [[ "${count}" -eq 0 ]]; then
        echo "pgmanage: no registered primary found among ${NODES[*]}. Run init-primary first." >&2
        return 1
    fi
    if [[ "${count}" -gt 1 ]]; then
        echo "pgmanage: more than one registered primary found. Stop the stale one first." >&2
        return 1
    fi
    echo "${primary}"
}

# Prints the primary's current timeline; a standby must never follow a
# newer one that a failed promotion left behind in the archive.
primary_timeline() {
    local host="$1"
    query_remote "primary_timeline" "${host}" "select timeline_id from pg_control_checkpoint()"
}

# Sets BACKUP_COUNT; returns non-zero on a pgbackrest failure. A count is
# never printed on stdout, because $(backup_count) would hide a failure
# behind the command substitution and let set -e miss it.
backup_count() {
    local json
    if ! json=$(as_pg pgbackrest --stanza="${STANZA}" info --output=json 2>&1); then
        echo "pgmanage: pgbackrest info failed: ${json}" >&2
        return 1
    fi
    BACKUP_COUNT=$(python3 -c '
import json, sys
data = json.load(sys.stdin)
matches = [e for e in data if e.get("name") == sys.argv[1]]
print(len(matches[0].get("backup") or []) if matches else 0)
' "${STANZA}" <<< "${json}")
}

# Sets ARCHIVE_IDS (oldest to newest); never printed, same rule as backup_count.
archive_ids() {
    local json
    if ! json=$(as_pg pgbackrest --stanza="${STANZA}" info --output=json 2>&1); then
        echo "pgmanage: pgbackrest info failed: ${json}" >&2
        return 1
    fi
    local ids
    ids=$(python3 -c '
import json, sys
data = json.load(sys.stdin)
matches = [e for e in data if e.get("name") == sys.argv[1]]
archives = (matches[0].get("archive") or []) if matches else []
for a in archives:
    print(a["id"])
' "${STANZA}" <<< "${json}")
    ARCHIVE_IDS=()
    local id
    while IFS= read -r id; do
        if [[ -n "${id}" ]]; then
            ARCHIVE_IDS+=("${id}")
        fi
    done <<< "${ids}"
    if [[ "${#ARCHIVE_IDS[@]}" -eq 0 ]]; then
        echo "pgmanage: no archive id found for stanza ${STANZA}." >&2
        return 1
    fi
}

# restore_command and pgbackrest both default to the newest timeline, which can be a stale one.
stale_timelines() {
    local primary_tl="$1"
    if [[ ! "${primary_tl}" =~ ^[1-9][0-9]*$ ]]; then
        echo "pgmanage: the primary timeline is unknown. Refusing to touch the archive." >&2
        return 1
    fi
    if [[ -z "${ARCHIVE_IDS+x}" ]] || [[ "${#ARCHIVE_IDS[@]}" -eq 0 ]]; then
        echo "pgmanage: archive_ids did not run. Refusing to touch the archive." >&2
        return 1
    fi

    local id json hex h tl
    local -A seen=()
    for id in "${ARCHIVE_IDS[@]}"; do
        if ! json=$(as_pg pgbackrest --stanza="${STANZA}" repo-ls "archive/${STANZA}/${id}" --output=json 2>&1); then
            echo "pgmanage: pgbackrest repo-ls failed: ${json}" >&2
            return 1
        fi
        hex=$(python3 -c '
import json, re, sys
data = json.load(sys.stdin)
for key in data:
    if re.fullmatch(r"[0-9A-F]{8}\.history", key):
        print(key[:8])
' <<< "${json}")
        while IFS= read -r h; do
            [[ -z "${h}" ]] && continue
            [[ "${h}" =~ ^[0-9A-F]{8}$ ]] || continue
            tl=$((16#${h}))
            if [[ "${tl}" -gt "${primary_tl}" ]] && [[ -z "${seen[${tl}]:-}" ]]; then
                seen[${tl}]=1
                echo "${tl}"
            fi
        done <<< "${hex}"
    done
}

# Detects a stale timeline and prints the pgbackrest commands to clean it up by hand.
refuse_stale_timelines() {
    local primary_tl="$1" stale stale_tl info_json backups label hex8 tl id json entries key etype hex8tl
    local -A expire_sets=()
    stale=$(stale_timelines "${primary_tl}") || return 1
    if [[ -z "${stale}" ]]; then
        return 0
    fi
    echo "pgmanage: the archive holds timelines $(join_lines "${stale}") newer than the primary's timeline ${primary_tl}. A standby can follow them and never attach." >&2
    echo "pgmanage: clean the archive by hand as postgres on the primary, then retry:" >&2
    if ! info_json=$(as_pg pgbackrest --stanza="${STANZA}" info --output=json 2>&1); then
        echo "pgmanage: pgbackrest info failed: ${info_json}" >&2
        return 1
    fi
    backups=$(python3 -c '
import json, sys
matches = [e for e in json.load(sys.stdin) if e.get("name") == sys.argv[1]]
for b in ((matches[0].get("backup") or []) if matches else []):
    start = (b.get("archive") or {}).get("start") or ""
    if start: print("%s\t%s" % (b["label"], start[:8]))
' "${STANZA}" <<< "${info_json}")
    while IFS=$'\t' read -r label hex8; do
        [[ "${hex8}" =~ ^[0-9A-F]{8}$ ]] || continue
        tl=$((16#${hex8}))
        while IFS= read -r stale_tl; do
            if [[ "${tl}" -eq "${stale_tl}" ]]; then
                # An incr or diff label is the parent set label plus a suffix.
                expire_sets["${label%%_*}"]=1
            fi
        done <<< "${stale}"
    done <<< "${backups}"
    for label in $(printf '%s\n' "${!expire_sets[@]}" | sort); do
        echo "  pgbackrest --stanza=${STANZA} expire --set=${label}" >&2
    done
    for id in "${ARCHIVE_IDS[@]}"; do
        if ! json=$(as_pg pgbackrest --stanza="${STANZA}" repo-ls "archive/${STANZA}/${id}" --output=json 2>&1); then
            echo "pgmanage: pgbackrest repo-ls failed: ${json}" >&2
            return 1
        fi
        entries=$(python3 -c '
import json, sys
for key, value in json.load(sys.stdin).items():
    if key != ".": print("%s\t%s" % (key, value.get("type", "")))
' <<< "${json}")
        while IFS=$'\t' read -r key etype; do
            while IFS= read -r stale_tl; do
                hex8tl=$(printf '%08X' "${stale_tl}")
                if [[ "${etype}" == "file" ]] && [[ "${key}" == "${hex8tl}.history" ]]; then
                    echo "  pgbackrest --stanza=${STANZA} repo-rm archive/${STANZA}/${id}/${key}" >&2
                elif [[ "${etype}" == "path" ]] && [[ "${key}" == "${hex8tl}"* ]]; then
                    echo "  pgbackrest --stanza=${STANZA} repo-rm --recurse archive/${STANZA}/${id}/${key}" >&2
                fi
            done <<< "${stale}"
        done <<< "${entries}"
    done
    if [[ "${#expire_sets[@]}" -gt 0 ]]; then
        echo "pgmanage: expire removes a backup set with its dependents. If the only full backup is on a stale timeline, run a full backup on the primary first." >&2
    fi
    return 1
}

# Tails the service log so a standby timeout explains itself without a
# second manual step.
show_pg_log() {
    echo "pgmanage: last 20 lines of ${PG_LOG}:" >&2
    if [[ -r "${PG_LOG}" ]]; then
        tail -n 20 "${PG_LOG}" >&2
    else
        echo "pgmanage: ${PG_LOG} is not readable." >&2
    fi
}

# A fresh standby can take a while to catch up, so this waits up to WAIT_TIMEOUT before giving up.
wait_for_streaming() {
    local primary="$1"
    echo "pgmanage: waiting for ${UNIT} to come up as a standby and stream from ${primary} (timeout ${WAIT_TIMEOUT}s)."
    local waited=0 last_report=0
    until as_pg pg_isready -q -p "${PGPORT}" && [[ "$(as_pg psql -p "${PGPORT}" -tAc 'select status from pg_stat_wal_receiver' 2>/dev/null | trim)" == "streaming" ]]; do
        if [[ "${waited}" -ge "${WAIT_TIMEOUT}" ]]; then
            echo "pgmanage: timed out waiting for ${UNIT} to stream from ${primary}." >&2
            show_pg_log
            echo "pgmanage: once it catches up, run: repmgr -f ${REPMGR_CONF} standby register --force" >&2
            exit 1
        fi
        if [[ "$((waited - last_report))" -ge 10 ]]; then
            local lsn
            lsn=$(as_pg psql -p "${PGPORT}" -tAc 'select pg_last_wal_replay_lsn()' 2>/dev/null | trim) || lsn=""
            echo "pgmanage: still waiting after ${waited}s${lsn:+; last replay LSN: ${lsn}}."
            last_report="${waited}"
        fi
        sleep 2
        waited=$((waited + 2))
    done
}

# /var/lib/postgresql also holds .pgpass, .ssh, and the pgbackrest lock, so only PGDATA's own entries are cleared.
wipe_pgdata() {
    install -d -o postgres -g postgres -m 0700 "${PGDATA}"
    as_pg find "${PGDATA:?}" -mindepth 1 -delete
}

cmd_status() {
    echo "PostgreSQL ${PGVER} status for stanza ${STANZA}."
    echo "== repmgr cluster show =="
    as_pg repmgr -f "${REPMGR_CONF}" cluster show || echo "pgmanage: warning: repmgr cluster show failed." >&2

    if [[ "${FAILOVER}" == "automatic" ]]; then
        echo ""
        echo "== repmgr service status =="
        as_pg repmgr -f "${REPMGR_CONF}" service status || echo "pgmanage: warning: repmgr service status failed." >&2
    fi

    echo ""
    echo "== replication status =="
    local in_recovery
    in_recovery=$(as_pg psql -p "${PGPORT}" -tAc "select pg_is_in_recovery()" 2>/dev/null || echo "")
    in_recovery=$(trim <<< "${in_recovery}")
    if [[ "${in_recovery}" == "f" ]]; then
        as_pg psql -p "${PGPORT}" -x -c "select client_addr, state, sent_lsn, replay_lsn, pg_wal_lsn_diff(sent_lsn, replay_lsn) as lag_bytes from pg_stat_replication" \
            || echo "pgmanage: warning: could not read pg_stat_replication." >&2
    elif [[ "${in_recovery}" == "t" ]]; then
        as_pg psql -p "${PGPORT}" -x -c "select now() - pg_last_xact_replay_timestamp() as replay_lag" \
            || echo "pgmanage: warning: could not read replay lag." >&2
    else
        echo "pgmanage: warning: could not reach local PostgreSQL to read recovery state." >&2
    fi

    echo "== pgbackrest (latest backup) =="
    local info_json
    if info_json=$(as_pg pgbackrest --stanza="${STANZA}" info --output=json 2>&1); then
        python3 -c '
import datetime, json, sys
data = json.load(sys.stdin)
matches = [e for e in data if e.get("name") == sys.argv[1]]
if not matches:
    print("no data for stanza %s" % sys.argv[1])
    raise SystemExit
stanza = matches[0]
print("stanza %s: %s" % (stanza["name"], stanza.get("status", {}).get("message", "unknown")))
backups = stanza.get("backup", [])
if backups:
    last = backups[-1]
    stop = datetime.datetime.fromtimestamp(last["timestamp"]["stop"]).strftime("%Y-%m-%d %H:%M:%S")
    size = last.get("info", {}).get("size")
    size_txt = "%.1fMiB" % (size / 1048576) if isinstance(size, (int, float)) else "?"
    print("latest backup: %s (%s), finished %s, size %s, backups kept: %d"
          % (last["label"], last["type"], stop, size_txt, len(backups)))
else:
    print("no backup")
for archive in stanza.get("archive", [])[-1:]:
    print("wal archive: %s -> %s" % (archive.get("min"), archive.get("max")))
' "${STANZA}" <<< "${info_json}"
    else
        echo "pgmanage: warning: pgbackrest info failed: ${info_json}" >&2
    fi

    local primary
    if primary=$(find_primary 2>/dev/null) && archive_ids 2>/dev/null; then
        local tl stale
        tl=$(primary_timeline "${primary}" 2>/dev/null) || tl=""
        if [[ -n "${tl}" ]]; then
            stale=$(stale_timelines "${tl}" 2>/dev/null) || stale=""
            if [[ -n "${stale}" ]]; then
                echo "pgmanage: warning: stale timelines in the archive: $(join_lines "${stale}")" >&2
            fi
        fi
    fi
}

cmd_init_primary() {
    if [[ "${NEVER_PRIMARY}" == "true" ]]; then
        echo "pgmanage: ${NODE_NAME} is configured as never primary. Refusing init-primary." >&2
        exit 1
    fi

    if ! systemctl is-active --quiet "${UNIT}"; then
        echo "pgmanage: ${UNIT} is not active. Start it first." >&2
        exit 1
    fi

    local in_recovery
    in_recovery=$(query_local "init-primary" "select pg_is_in_recovery()")
    if [[ "${in_recovery}" != "f" ]]; then
        echo "pgmanage: local node is in recovery. Run init-primary on the primary node." >&2
        exit 1
    fi

    local archive_mode
    archive_mode=$(query_local "init-primary" "show archive_mode")
    if [[ "${archive_mode}" != "on" ]]; then
        echo "pgmanage: archive_mode is not on. Run Ansible in repmgr mode, then restart ${UNIT}." >&2
        exit 1
    fi

    local node
    for node in "${NODES[@]}"; do
        if [[ "${node}" != "${NODE_ADDRESS}" ]] && is_registered_primary "${node}"; then
            echo "pgmanage: ${node} is already a registered primary. Refusing init-primary to avoid two primaries." >&2
            exit 1
        fi
    done

    stop_repmgrd

    as_pg pgbackrest --stanza="${STANZA}" stanza-create
    as_pg pgbackrest --stanza="${STANZA}" check

    if ! backup_count; then
        exit 1
    fi
    if [[ "${BACKUP_COUNT}" -eq 0 ]]; then
        echo "pgmanage: no backup exists for ${STANZA}. Running the first full backup."
        as_pg pgbackrest --stanza="${STANZA}" backup --type=full
    fi

    # cluster show exits 25 on any node warning, so check membership directly
    # against repmgr's own metadata instead of parsing its exit code.
    local registered=""
    if registered=$(as_pg psql -p "${PGPORT}" -d "${REPMGR_DB}" -tAc "select 1 from repmgr.nodes where node_name='${NODE_NAME}'" 2>/dev/null); then
        registered=$(trim <<< "${registered}")
    fi
    if [[ "${registered}" == "1" ]]; then
        echo "pgmanage: ${NODE_NAME} is already registered."
    else
        as_pg repmgr -f "${REPMGR_CONF}" primary register
    fi

    start_repmgrd
}

cmd_init_standby() {
    if [[ $# -gt 1 ]]; then
        echo "pgmanage: init-standby accepts only --force." >&2
        usage >&2
        exit 2
    fi
    local force=false
    case "${1:-}" in
        "") ;;
        --force) force=true ;;
        *)
            echo "pgmanage: init-standby accepts only --force." >&2
            usage >&2
            exit 2
            ;;
    esac

    if [[ "${force}" == "false" ]] && [[ -f "${PGDATA}/PG_VERSION" ]]; then
        echo "pgmanage: ${PGDATA} already holds a data directory. Pass --force to destroy it and rebuild." >&2
        exit 1
    fi

    # Pre-flight before any destructive step: a missing backup or an
    # unreachable primary must abort before the local unit is stopped.
    if ! backup_count; then
        exit 1
    fi
    if [[ "${BACKUP_COUNT}" -lt 1 ]]; then
        echo "pgmanage: stanza ${STANZA} has no backup. Run init-primary on the primary node first." >&2
        exit 1
    fi

    local primary
    if ! primary=$(find_primary); then
        exit 1
    fi

    # find_primary can return our own node address during a split view of the
    # cluster; refuse rather than let pgbackrest restore over a live primary.
    if [[ "${primary}" == "${NODE_ADDRESS}" ]]; then
        echo "pgmanage: ${NODE_NAME} is the current primary. init-standby refuses to run here." >&2
        exit 1
    fi
    # An unregistered throwaway cluster also reports "not in recovery", so
    # only a registered primary blocks the wipe.
    local local_primary=""
    if local_primary=$(as_pg psql -p "${PGPORT}" -d "${REPMGR_DB}" -tAc "select (to_regclass('repmgr.nodes') is not null) and not pg_is_in_recovery()" 2>/dev/null); then
        local_primary=$(trim <<< "${local_primary}")
    fi
    if [[ "${local_primary}" == "t" ]]; then
        echo "pgmanage: local PostgreSQL is a registered primary. Refusing to overwrite it." >&2
        exit 1
    fi

    check_node_id "${primary}"

    archive_ids
    local tl
    tl=$(primary_timeline "${primary}")
    refuse_stale_timelines "${tl}"

    stop_repmgrd

    systemctl stop "${UNIT}"

    if [[ "${force}" == "true" ]]; then
        wipe_pgdata
    fi

    as_pg pgbackrest --stanza="${STANZA}" restore --type=standby \
        --recovery-option="primary_conninfo=host=${primary} port=${PGPORT} user=${REPMGR_USER} application_name=${NODE_NAME}"
    systemctl start "${UNIT}"

    wait_for_streaming "${primary}"

    as_pg repmgr -f "${REPMGR_CONF}" standby register --force

    start_repmgrd
}

cmd_switchover() {
    if [[ "${NEVER_PRIMARY}" == "true" ]]; then
        echo "pgmanage: ${NODE_NAME} is configured as never primary. Refusing switchover." >&2
        exit 1
    fi

    local in_recovery
    in_recovery=$(query_local "switchover" "select pg_is_in_recovery()")
    if [[ "${in_recovery}" != "t" ]]; then
        echo "pgmanage: local node is not a standby. Run switchover on the promotion target." >&2
        exit 1
    fi

    local cluster_show
    if ! cluster_show=$(as_pg repmgr -f "${REPMGR_CONF}" cluster show); then
        echo "pgmanage: repmgr cluster show reports a cluster problem. Fix it before switchover." >&2
        echo "${cluster_show}" >&2
        exit 1
    fi

    local primary
    if ! primary=$(find_primary); then
        exit 1
    fi

    local receiver_status receiver_host
    receiver_status=$(query_local "switchover" "select status from pg_stat_wal_receiver")
    receiver_host=$(query_local "switchover" "select sender_host from pg_stat_wal_receiver")
    if [[ "${receiver_status}" != "streaming" ]] || [[ "${receiver_host}" != "${primary}" ]]; then
        echo "pgmanage: local node is not streaming from ${primary} (status=${receiver_status:-none}, sender_host=${receiver_host:-none})." >&2
        echo "pgmanage: primary_conninfo must use host=<address> of the primary." >&2
        exit 1
    fi

    echo "pgmanage: running switchover dry run."
    as_pg repmgr -f "${REPMGR_CONF}" standby switchover --siblings-follow --dry-run

    confirm "Proceed with switchover? [y/N] "

    as_pg repmgr -f "${REPMGR_CONF}" standby switchover --siblings-follow
    # Informational only: a post-switchover transient can make this exit 25
    # even though the switchover itself succeeded.
    as_pg repmgr -f "${REPMGR_CONF}" cluster show || true
}

cmd_register() {
    local in_recovery
    in_recovery=$(query_local "register" "select pg_is_in_recovery()")
    if [[ "${in_recovery}" != "t" ]]; then
        echo "pgmanage: local node is not a running standby. Run register on a standby." >&2
        exit 1
    fi

    local primary
    if ! primary=$(find_primary); then
        exit 1
    fi
    check_node_id "${primary}"

    as_pg repmgr -f "${REPMGR_CONF}" standby register --force
}

main() {
    local cmd="${1:-}"
    if [[ -z "${cmd}" ]]; then
        usage >&2
        exit 2
    fi
    shift

    case "${cmd}" in
        status)
            if [[ $# -ne 0 ]]; then
                echo "pgmanage: status takes no arguments." >&2
                usage >&2
                exit 2
            fi
            cmd_status
            ;;
        init-primary)
            if [[ $# -ne 0 ]]; then
                echo "pgmanage: init-primary takes no arguments." >&2
                usage >&2
                exit 2
            fi
            cmd_init_primary
            ;;
        init-standby) cmd_init_standby "$@" ;;
        switchover)
            if [[ $# -ne 0 ]]; then
                echo "pgmanage: switchover takes no arguments." >&2
                usage >&2
                exit 2
            fi
            cmd_switchover
            ;;
        register)
            if [[ $# -ne 0 ]]; then
                echo "pgmanage: register takes no arguments." >&2
                usage >&2
                exit 2
            fi
            cmd_register
            ;;
        *)
            echo "pgmanage: unknown command '${cmd}'." >&2
            usage >&2
            exit 2
            ;;
    esac
}

main "$@"

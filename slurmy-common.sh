# slurmy-common.sh — shared code for jupy-slurmy.sh and visual-slurmy.sh (sourced, not run). See README.md.

die() { echo "$*" >&2; exit 1; }

# Print the ascii.txt banner (next to the scripts) when a script starts; skip it if missing.
BANNER_FILE="$(dirname -- "${BASH_SOURCE[0]}")/ascii.txt"
[[ -f "$BANNER_FILE" ]] && cat -- "$BANNER_FILE"

# Split the command line: --config FILE, --dir DIR, --env NAME; everything else goes to sbatch.
parse_args() {
  SBATCH_ARGS=()
  CLI_WORKDIR=""
  HAS_CLI_WORKDIR=""
  CLI_CONDA_ENV=""
  while (($#)); do
    case "$1" in
      --config)   (($# >= 2)) || die "--config needs a file"; SLURMY_CONF="$2"; shift 2 ;;
      --config=*) SLURMY_CONF="${1#*=}"; shift ;;
      --dir)      (($# >= 2)) || die "--dir needs a path"; CLI_WORKDIR="$2"; HAS_CLI_WORKDIR=1; shift 2 ;;
      --dir=*)    CLI_WORKDIR="${1#*=}"; HAS_CLI_WORKDIR=1; shift ;;
      --env)      (($# >= 2)) || die "--env needs a conda env name"; CLI_CONDA_ENV="$2"; shift 2 ;;
      --env=*)    CLI_CONDA_ENV="${1#*=}"; shift ;;
      *)          SBATCH_ARGS+=("$1"); shift ;;
    esac
  done
}

# Load [common] and [SECTION] from slurmy.conf; environment variables win over the file.
# Usage: load_config SECTION EXTRA_KEY...
load_config() {
  local section="$1"; shift
  local keys=(MASTER PARTITION CPUS MEM TIME CONDA_ENV POLL JOBNAME LOCAL_PORT "$@")
  local script_dir k v f
  script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)

  if [[ -z "${SLURMY_CONF:-}" ]]; then
    for f in "$HOME/.config/slurmy.conf" "$script_dir/slurmy.conf"; do
      [[ -f "$f" ]] && { SLURMY_CONF="$f"; break; }
    done
  fi
  [[ -f "${SLURMY_CONF:-}" ]] || die "Config file not found: ${SLURMY_CONF:-~/.config/slurmy.conf or $script_dir/slurmy.conf}"

  local -A from_env=()
  for k in "${keys[@]}" WORKDIR GRES; do [[ -n "${!k+x}" ]] && from_env[$k]=1; done

  while IFS=$'\t' read -r k v; do
    [[ " ${keys[*]} WORKDIR GRES " == *" $k "* ]] || { echo "Warning: unknown key '$k' in $SLURMY_CONF" >&2; continue; }
    [[ -n "${from_env[$k]:-}" ]] || printf -v "$k" '%s' "$v"
  done < <(awk -v want="$section" '
    /^[[:space:]]*([#;]|$)/ { next }
    /^[[:space:]]*\[/ { s = $0; gsub(/[][[:space:]]/, "", s); sec = s; next }
    sec == "common" || sec == want {
      i = index($0, "="); if (!i) next
      k = substr($0, 1, i - 1); v = substr($0, i + 1)
      gsub(/^[[:space:]]+|[[:space:]]+$/, "", k); gsub(/^[[:space:]]+|[[:space:]]+$/, "", v)
      if (v ~ /^".*"$/ || v ~ /^'\''.*'\''$/) v = substr(v, 2, length(v) - 2)
      print k "\t" v
    }' "$SLURMY_CONF")

  [[ -n "$CLI_CONDA_ENV" ]] && CONDA_ENV="$CLI_CONDA_ENV"
  for k in "${keys[@]}"; do [[ -n "${!k:-}" ]] || die "Missing '$k' in $SLURMY_CONF"; done
  WORKDIR="${WORKDIR:-}"
  GRES="${GRES:-gpu:1}"
  [[ -n "$HAS_CLI_WORKDIR" ]] && WORKDIR="$CLI_WORKDIR"
  return 0
}

# Open one shared SSH connection to the master and arrange cleanup on exit.
# PREFIX names the job's log (~/PREFIX-JOBID.log) and info file on the master.
connect_master() {
  SOCK=$(mktemp -u "/tmp/$PREFIX-XXXXXX")
  JOBID=""
  trap cleanup EXIT INT TERM
  echo "Connecting to $MASTER ..."
  ssh -fN -M -S "$SOCK" -o ControlPersist=yes "$MASTER"
}

rssh() { ssh -S "$SOCK" "$MASTER" "$@"; }

cleanup() {
  trap - EXIT INT TERM
  echo -e "\nCleaning up..."
  declare -F on_cleanup >/dev/null && on_cleanup
  if [[ -n "$JOBID" ]]; then
    rssh "scancel $JOBID; rm -f ~/.$PREFIX-$JOBID.info" 2>/dev/null || true
    echo "Job $JOBID cancelled (log: ~/$PREFIX-$JOBID.log on the master)."
  fi
  ssh -S "$SOCK" -O exit "$MASTER" 2>/dev/null || true
}

# Absolute path of WORKDIR on the cluster (default: home) -> REMOTE_DIR
resolve_workdir() {
  local q
  case "$WORKDIR" in
    ""|"~") q='"$HOME"' ;;
    "~/"*)  q='"$HOME"/'$(printf '%q' "${WORKDIR#\~/}") ;;
    *)      q=$(printf '%q' "$WORKDIR") ;;
  esac
  REMOTE_DIR=$(rssh "cd -- $q 2>/dev/null && pwd") || die "Directory '${WORKDIR:-~}' not found on $MASTER"
  echo "Folder: $REMOTE_DIR"
}

# Print the GRES to request, if any. The QOS of the gpu partition rejects jobs that do not ask for
# a GPU (QOSMinGRES), so GRES is added there unless the CLI sbatch args already request GPUs.
default_gres() {
  local partition="$PARTITION" prev="" a
  for a in ${SBATCH_ARGS[@]+"${SBATCH_ARGS[@]}"}; do
    case "$prev" in -p|--partition) partition="$a" ;; esac
    case "$a" in
      --gres|--gres=*|--gpus|--gpus=*|--gpus-per-*|-G*) return 0 ;;
      --partition=*) partition="${a#*=}" ;;
      -p?*)          partition="${a#-p}" ;;
    esac
    prev="$a"
  done
  [[ "$partition" != gpu ]] || echo "$GRES"
}

# Submit a job whose body is read from stdin. The body runs in REMOTE_DIR, with the conda env
# active, and must write "HOST PORT" to ~/.PREFIX-$SLURM_JOB_ID.info. CLI sbatch args win.
submit_job() {
  local cmd="sbatch --parsable" a gres
  gres=$(default_gres)
  [[ -z "$gres" ]] || cmd+=" --gres=$(printf '%q' "$gres")"
  for a in ${SBATCH_ARGS[@]+"${SBATCH_ARGS[@]}"}; do cmd+=" $(printf '%q' "$a")"; done
  JOBID=$({
    cat <<HEADER
#!/bin/bash -l
#SBATCH --job-name=$JOBNAME
#SBATCH --partition=$PARTITION
#SBATCH --cpus-per-task=$CPUS
#SBATCH --mem=$MEM
#SBATCH --time=$TIME
#SBATCH --output=$PREFIX-%j.log
conda activate $CONDA_ENV
cd -- $(printf '%q' "$REMOTE_DIR")
PORT=\$(python -c 'import socket; s=socket.socket(); s.bind(("",0)); print(s.getsockname()[1])')
echo "\$(hostname) \$PORT" > ~/.$PREFIX-\$SLURM_JOB_ID.info
HEADER
    cat
  } | rssh "$cmd")
  JOBID=${JOBID%%;*}
  [[ "$JOBID" =~ ^[0-9]+$ ]] || { local msg="$JOBID"; JOBID=""; die "Submission failed: $msg"; }
  echo "Submitted job $JOBID. Waiting for it to start..."
}

# Wait until the job runs and its log contains READY_PATTERN, then set NODE and PORT.
wait_for_server() {
  local ready="$1" state
  while true; do
    state=$(rssh "squeue -h -j $JOBID -o %T" 2>/dev/null || true)
    if [[ -z "$state" ]]; then
      echo -e "\nJob ended unexpectedly. Last log lines:"
      rssh "tail -n 30 ~/$PREFIX-$JOBID.log" || true
      exit 1
    fi
    [[ "$state" == RUNNING ]] && rssh "grep -q '$ready' ~/$PREFIX-$JOBID.log 2>/dev/null" && break
    printf "\r  state: %-12s" "$state"
    sleep "$POLL"
  done
  echo
  read -r NODE PORT < <(rssh "cat ~/.$PREFIX-$JOBID.info")
}

# localhost:LOCAL_PORT -> NODE:PORT through the master
forward_port() { ssh -S "$SOCK" -O forward -L "$LOCAL_PORT:$NODE:$PORT" "$MASTER"; }

open_url() {
  if command -v xdg-open >/dev/null; then xdg-open "$1" >/dev/null 2>&1 || true
  elif command -v open >/dev/null; then open "$1" || true
  fi
}

# Keep running until the job ends (Ctrl+C cancels it through cleanup).
wait_until_job_ends() {
  echo "Press Ctrl+C to stop the job and close the tunnel."
  while [[ -n "$(rssh "squeue -h -j $JOBID" 2>/dev/null)" ]]; do sleep 30; done
  echo "Job $JOBID finished."
  JOBID=""
}

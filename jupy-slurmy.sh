#!/usr/bin/env bash
# jupy-slurmy.sh — JupyterLab on an HPC compute node via Slurm, opened locally. See README.md.
set -euo pipefail
source "$(dirname -- "${BASH_SOURCE[0]}")/slurmy-common.sh"

PREFIX=hpcjl
parse_args "$@"
load_config jupy TUNNEL

case "$TUNNEL" in
  direct) BIND_IP="0.0.0.0" ;;
  jump)   BIND_IP="127.0.0.1" ;;
  *)      die "TUNNEL must be 'direct' or 'jump'" ;;
esac
TOKEN=$(openssl rand -hex 24)

connect_master
NODE_SOCK="$SOCK.node"
on_cleanup() { ssh -S "$NODE_SOCK" -O exit dummy 2>/dev/null || true; }
resolve_workdir

# Token via environment, not argv: other users on the node can read command lines with ps
submit_job <<JOB
export JUPYTER_TOKEN=$TOKEN
exec jupyter lab --no-browser --ip=$BIND_IP --port=\$PORT \\
  --ServerApp.port_retries=0 \\
  --LabApp.extension_manager=readonly \\
  --LabApp.news_url=None \\
  --LabApp.check_for_updates_class=jupyterlab.NeverCheckForUpdate
JOB
wait_for_server 'is running at'

if [[ "$TUNNEL" == direct ]]; then
  forward_port
else
  NODE_TARGET="$NODE"
  [[ "$MASTER" == *@* ]] && NODE_TARGET="${MASTER%@*}@$NODE"
  ssh -fN -M -S "$NODE_SOCK" -o ExitOnForwardFailure=yes \
      -o "ProxyCommand=ssh -S $SOCK -W %h:%p $MASTER" \
      -L "$LOCAL_PORT:localhost:$PORT" "$NODE_TARGET"
fi

# Wait until the server answers through the tunnel before opening the browser
if command -v curl >/dev/null; then
  printf "Waiting for JupyterLab to answer through the tunnel"
  for _ in $(seq 1 60); do
    curl -fs -o /dev/null --max-time 5 "http://localhost:$LOCAL_PORT/api/status?token=$TOKEN" && break
    printf "."; sleep 1
  done
  echo
fi

URL="http://localhost:$LOCAL_PORT/lab?token=$TOKEN"
echo "JupyterLab running on $NODE:$PORT (job $JOBID)"
echo "Open: $URL"
open_url "$URL"
wait_until_job_ends

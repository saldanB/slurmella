#!/usr/bin/env bash
# visual-slurmy.sh — VS Code (code-server, in the browser) on an HPC compute node via Slurm. See README.md.
set -euo pipefail
source "$(dirname -- "${BASH_SOURCE[0]}")/slurmy-common.sh"

PREFIX=vscsl
parse_args "$@"
load_config visual

# The server listens on all interfaces of a shared node, so it is protected by a password
PASSWORD=$(openssl rand -hex 16)

connect_master
resolve_workdir

submit_job <<JOB
command -v code-server >/dev/null || { echo "code-server not found in conda env '$CONDA_ENV' (see README.md)"; exit 1; }
export PASSWORD=$PASSWORD
exec code-server --bind-addr 0.0.0.0:\$PORT --auth password --disable-telemetry --disable-update-check .
JOB
wait_for_server 'HTTP server listening'
forward_port

URL="http://localhost:$LOCAL_PORT/"
echo "VS Code (code-server) running on $NODE:$PORT (job $JOBID)"
echo "Open:     $URL"
echo "Password: $PASSWORD"
open_url "$URL"
wait_until_job_ends

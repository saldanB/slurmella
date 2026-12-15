# slurmella

<p align="center">
  <img src="slurmella_icon.png" alt="slurmella icon" width="420">
</p>

Run JupyterLab or VS Code on an HPC compute node through Slurm, and use it from the browser on your own computer.

| Script | What it starts | Opens |
|---|---|---|
| `jupy-slurmy.sh` | JupyterLab | `http://localhost:8888/lab?token=...` |
| `visual-slurmy.sh` | VS Code ([code-server](https://github.com/coder/code-server)) | `http://localhost:8080/` (password printed in the terminal) |

Each script:

1. opens one SSH connection to the master node (you type your password once);
2. submits a Slurm job that starts the server on a compute node;
3. waits for the job to start;
4. forwards a local port to the node through the master;
5. waits for the server to answer on that port;
6. waits a bit longer to make sure the server is ready for you;
7. waits more to make sure YOU are ready for the server too;
8. almost done, just relax;
9. opens the page in your browser.
10. "Apri tutto! Slurmella!"

Press **Ctrl+C** to stop: the job is cancelled and the tunnel closed. The job also ends at its time limit and you can go home.

**CRAZY:** compute nodes do not need to accept SSH cause everything runs inside the Slurm job and is reached through the master.

**IMPORTANT:** master node is only a gateway to the compute nodes; it does not host the server, it does not host the kernel, it does not run vscode.

## Files

| File | Purpose |
|---|---|
| `jupy-slurmy.sh` | JupyterLab launcher |
| `visual-slurmy.sh` | VS Code launcher |
| `slurmy-common.sh` | Code shared by both scripts (not run directly plz, why would you?) |
| `slurmy.conf` | Default settings for both scripts |

Keep the four files in the same folder.

## 1. Set up the environment on the master node (only once)

Use any conda environment you already work in or just create a new one: just add the tools to it.

```bash
ssh <your-id>@your.master.node.ip
conda activate <your-env-name>
conda install -c conda-forge jupyterlab code-server   # only the ones you need
pip install jupyterlab-slurm                          # optional
```

- `jupyterlab` (4 or later): for `jupy-slurmy.sh`.
- `code-server`: for `visual-slurmy.sh`.
- [`jupyterlab-slurm`](https://github.com/NERSC/jupyterlab-slurm) (optional): a JupyterLab fancy panel to see, submit and cancel Slurm jobs; check that its version supports your JupyterLab.
- `python` of course is also needed (any env with JupyterLab has it).

## 2. Set up your own computer (once)

Set your defaults in `slurmy.conf` (all keys are listed in [Configuration](#configuration)). At least:

```ini
MASTER = <your-id>@master.node.ip
CONDA_ENV = <your-env-name>
```

Adjust `PARTITION`, `CPUS`, `MEM`, `TIME`, ... to what you usually need. These are only defaults: any of them can be changed for a single run, without editing the file:

```bash
./jupy-slurmy.sh --env other-env                     # conda env
./visual-slurmy.sh --mem=64G --time=08:00:00         # sbatch options
./visual-slurmy.sh --dir /scratch/me/project         # start folder
PARTITION=long ./jupy-slurmy.sh                      # any config key, as an environment variable
```

PS: if you're lazy just ask claude how to generate an SSH key for the master node so that you don't have to type your password every time.

## 3. Use

```bash
./jupy-slurmy.sh
./visual-slurmy.sh
```

Options (same for both scripts):

| Option | Meaning |
|---|---|
| `--dir DIR` | Folder on the cluster to start in (default: your home) |
| `--env NAME` | Conda environment to activate (default: `CONDA_ENV`) |
| `--config FILE` | Use another config file |
| anything else | Passed to `sbatch` as is, and overrides the config |

**Examples:**

```bash
# more resources for this run
./jupy-slurmy.sh --cpus-per-task=16 --mem=64G --time=08:00:00

# start in a project folder
./visual-slurmy.sh --dir /scratch/myfloder/myproject

# '~' must be quoted, just don't ask me why (if unquoted, it is expanded on your computer, not on the cluster)
# btw if you wanna be sure, just use the full home path
./visual-slurmy.sh --dir '~/projects/myproject'

# another partition?
./jupy-slurmy.sh --partition=cpu

# GPU partition: one GPU is requested by default, ask for more with --gres
./jupy-slurmy.sh --partition=gpu
./jupy-slurmy.sh --partition=gpu --gres=gpu:2

# JupyterLab and VS Code at the same time: they use different local ports already
./jupy-slurmy.sh &
./visual-slurmy.sh
```

Try to not run two sessions of the same tool at once, but if you must, give the second one another local port manually, e.g. `jupy-slurmy.sh --port=8889` or `visual-slurmy.sh --port=8081`. I don't check if the port is already in use.

## Configuration

`slurmy.conf` holds the defaults. `[common]` applies to both scripts; `[jupy]` and `[visual]` override it for one script.

| Key | Section | Meaning | Suggestion
|---|---|---|---|
| `MASTER` | common | `user@address` of the master node | Set it once in the config file since it's not gonna change.
| `PARTITION` | common | Slurm partition (`short`, `long`, `cpu`, `gpu`) | If you're here you're testing or developing so you wanna use the `short`  partition. 
| `GRES` | common | GPUs requested, e.g. `gpu:1` (the default) or `gpu:TYPE:1` | Only used on the `gpu` partition, which rejects jobs that don't request a GPU (`QOSMinGRES`). On other partitions use the `--gres` option.
| `CPUS` | common | CPUs requested | -
| `MEM` | common | Memory requested, e.g. `32G` | -
| `TIME` | common | Time limit, e.g. `04:00:00` | -
| `CONDA_ENV` | common | Conda environment activated in the job (see step 1) | Set to the environment you will use the most; you can always specify another one with the `--env` option.
| `POLL` | common | Seconds between checks while the job is pending | -
| `WORKDIR` | common | Default start folder on the cluster (empty = home) | If you're usually working on your scratch folder, set it here; otherwise leave it empty and specify the folder with `--dir` when you run the script.
| `JOBNAME` | jupy / visual | Slurm job name | -
| `LOCAL_PORT` | jupy / visual | Local port the page is served on | 6767
| `TUNNEL` | jupy | `direct` (default) or `jump` | use `direct` since `jump` requires the compute node to accept SSH connections; I left this option not to forget :')

Format: `KEY = value`, one per line; lines starting with `#` or `;` are comments; values may be quoted.

Which value wins, highest first:

1. command-line options: `sbatch` options (`--mem=64G`), `--dir`, `--env`;
2. environment variables (`MEM=64G ./jupy-slurmy.sh`);
3. the config file.

Which config file is used, the first one found:

1. `--config FILE` or `SLURMY_CONF=FILE`;
2. `~/.config/slurmy.conf`, a personal copy (useful when the scripts are installed in a shared folder);
3. `slurmy.conf` next to the scripts.
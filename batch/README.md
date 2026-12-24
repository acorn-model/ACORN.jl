# Batch runs on SLURM clusters and AWS

A batch is a set of ACORN jobs. Each job is one combination of run, variant, climate scenario and weather year, and
makes one call to `src/FULL_SIMULATION.jl`. The same container image and the same job script run on a cluster and on
AWS; only the launcher differs.

| Step | File | What it does |
|---|---|---|
| Spec | `examples/*.toml` | names the runs, variants, climates and years |
| Manifest | `manifest.py` | expands a spec into one CSV row per job, after checking each job |
| Job | `job.py` | stages one job's inputs to scratch, runs the year, packs and stores the results |
| Pack | `pack_results.py` | copies the results, gzips large CSVs, and can store `results.nc` as 32-bit floats |
| Status | `collect.py` | lists done, failed and missing jobs, the indices to resubmit and a table of summaries |
| Image | `Dockerfile`, `.github/workflows/batch-image.yml` | Julia 1.12.6 with the Manifest precompiled, plus Python |
| SLURM | `slurm/submit.sh`, `slurm/job.sbatch`, `sites/*.env` | array jobs on a SLURM cluster |
| Progress | `slurm/status.sh` | the step each task of an array has reached, and which are stuck starting |
| AWS | `aws/stack.yaml`, `aws/submit.sh` | AWS Batch on Spot instances, with S3 for inputs and results |

A variant changes options, series or the solver. A job's row number in the manifest is its array index.

## Spec and manifest

```
python batch/manifest.py batch/examples/test_run.toml        # writes batch/examples/test_run.csv
```

`manifest.py` needs Python 3.11 or later. Where the system's Python is older, run it with
`uv run --no-project --python 3.12 python batch/manifest.py ...`.

A spec names the batch, the years, the climates, the runs and the variants. This one is part of
`examples/test_run.toml`:

```toml
name = "test_run_options"
years = [1983]
climates = ["historical"]
solver = "site"
series = ["time_series/{climate}"]

[[runs]]
name = "test_run"

[[variants]]
name = "base"

[[variants]]
name = "dynamic_ratings"
series_add = ["time_series/ratings/{climate}"]
options = { transmission_ratings = "dynamic" }
```

A variant's `options` replace keys of the run's `simulation.json`, `series_add` adds a series folder, and `solver`
picks the solver. `manifest.py`'s docstring lists every spec key.

### What a job reads

Each job reads:

- `runs/<run>/config/` and `runs/<run>/simulation.json`;
- the fuel price file that `simulation.json` names;
- the `*_<year>.csv` files of its series folders.

Later series folders replace earlier files of the same name. A variant can therefore swap one input, such as
`tie_limits_<year>.csv`, by adding a folder.

A job whose `overlap_days` is above 0 also copies the `*_<year - 1>.csv` and `*_<year + 1>.csv` files of the same
folders, which the simulation reads for the overlap ([`overlap_days`](../docs/options.md#overlap_days)). The value
comes from the job's options, or else from `simulation.json`.

Paths are relative to the data root. The data root can be:

- a checkout of this repository on a cluster;
- its copy on S3;
- another repository that holds its own `runs/` and series folders. Set `DATA_ROOT` to that repository and, on a site
  that runs jobs without the container, `CODE_ROOT` to a checkout of this one.

Series folders that are not in git have to be made on the cluster or copied there.

### The check

Before it writes the manifest, `manifest.py` checks every job with `scripts/check_inputs.jl`, in one Julia process.
For each job it checks the options, merged as `job.py` merges them. It then looks for every input file the job would
read among the files that `job.py` would stage from the data root (`--data-root`, default the current folder).

If any job fails, `manifest.py` prints each failing job's error or missing files and writes no manifest.

The check needs Julia (`JULIA_CMD`, default `julia`) and a local data root. With an `s3://` data root, `manifest.py`
skips it and says so. `--no-check` skips it in any case, for example on a login node without Julia.

## Results

Each job writes to `<RESULTS_ROOT>/<batch>/<run>/<variant>/<climate>/<year>/`, where `<batch>` is the spec's `name`
(for example `current_policy`). The folder holds the files that [Outputs](../docs/outputs.md) describes:

- `zonal.nc`, the hourly results by zone, in every job.
- `results.nc`, only for a job whose options set `results_detail` to `"full"`: PowerSimulations' tables, one
  compressed, lossless (time × component) array per table.
- ACORN's own outputs as CSV (`unserved_*`, `ties`, `interfaces`, `curtailment_*`, `co2_*`, `zone_flows`, ...),
  gzipped above 5 MB, with `optimizer_stats.csv`, `timing.json` and `status.json`.

A full year of a 2040 portfolio (about 240 generating and storage units) took 16 MB for the CSV files and 37 MB for
`results.nc`, packed from 738 MB of CSV. With `PACK_FLOAT32=1`, which keeps about 7 significant digits, `results.nc`
took 18 MB. `batch/pack_results.py` also packs the CSV tables that older results hold.

```python
import xarray as xr
ds = xr.open_dataset("zonal.nc")
ds["generation_mw"].sel(zone="J").to_pandas()                    # time x type
ds = xr.open_dataset("results.nc")                               # results_detail "full"
ds["ActivePowerVariable__ThermalStandard_UC"].to_pandas()        # time x component
```

A job adds three records of its own:

| File | Contents |
|---|---|
| `job.json` | the manifest row, site, host, solver, image, where each series file came from, and timings |
| `log.txt.gz` | the job's log |
| `DONE` or `FAILED` | how the job ended, below |

`job.json` also records memory and disk:

| Field | Meaning |
|---|---|
| `julia_peak_memory_gb` | Julia's peak memory |
| `scratch`, `scratch_free_gb` | the scratch folder, and its file system's free space at the start |
| `inputs_gb` | the size of the inputs staged there |
| `overlap_years_found` | with `overlap_days`, the neighboring years that had series files |

`DONE` is written last, with the objective, unserved energy, Julia's peak memory and the simulation's staging folder
at its largest. `FAILED` holds one of:

- Julia's exit code, run status and peak memory, then the last 40 log lines, when the simulation fails;
- the Python error, when staging or packing fails;
- `Terminated`, when the scheduler stops the job (time limit, `scancel`, Spot reclaim).

A job killed outright for exceeding its memory leaves neither file, and `collect.py` counts it as not finished. Its
scratch folder also stays behind, in `SCRATCH`. With scratch in memory, the folder holds that memory until it is
deleted.

A job whose `DONE` exists is skipped. After failures you can resubmit the whole manifest or, once the batch has
finished, only the indices that `collect.py` prints:

```
python batch/collect.py --manifest <manifest.csv> --results <RESULTS_ROOT> --table summary.csv
```

## Solver

`solver = "site"` uses the site's `SOLVER_DEFAULT`: Gurobi in `sites/slurm-singularity.env`, HiGHS in the other sites
and in the AWS job definition. A spec, run or variant can set `"highs"` or `"gurobi"` instead.

- `sites/slurm-singularity.env` loads Gurobi as a module (`gurobi/13.0.0`), whose license has to allow as many
  sessions at once as the batch runs jobs. The image's Gurobi is 13.0.2, the same major version.
- `sites/slurm-apptainer.env`: no Gurobi license is assumed.
- AWS: Gurobi's free academic WLS license allows two sessions at once, which rules it out for large arrays.

HiGHS needs no license, so a HiGHS batch can run as many jobs at once as THROTTLE and the cluster's fair-use limit
allow. `examples/solver_timing.toml` runs one year with each solver to compare their run times.

## The image

`.github/workflows/batch-image.yml` builds the image when a `batch-image-*` tag is pushed or when run by hand from the
Actions tab. It pushes `ghcr.io/acorn-model/sienna_ny-batch:<commit>` and `:latest`.

Make the package public in its GitHub settings so that clusters and AWS can pull it without credentials. On a
cluster, convert it once, to the file that `SIF` names in the site file:

```
module load singularity/3.7.1        # or the Apptainer module, with apptainer in place of singularity below
singularity build <SIF> docker://ghcr.io/acorn-model/sienna_ny-batch:<commit>
```

## SLURM clusters

A site file in `sites/` holds the modules to load, the container runtime, the partition, CPUs and memory per job, the
throttle, the image and the data, results and log folders. The environment can override any of its values.

| Site file | Container runtime | Solver | Scratch | Partition |
|---|---|---|---|---|
| `sites/slurm-singularity.env` | Singularity | Gurobi | in memory (`/dev/shm`) | set in the file |
| `sites/slurm-apptainer.env` | Apptainer | HiGHS | `$TMPDIR` or the node's `/tmp` | none by default |

From the data root:

```
batch/slurm/submit.sh slurm-singularity batch/examples/test_run.csv
batch/slurm/submit.sh slurm-singularity batch/examples/test_run.csv --array=1      # one job again
PARTITION=<partition> batch/slurm/submit.sh slurm-apptainer batch/examples/test_run.csv
```

To run without the image, set `CONTAINER_RUNTIME=none` in the environment or in the site file. Jobs then use your own
Julia 1.12 (from juliaup) and uv on the cluster.

### Memory, time and disk

A job asks for 8 GB and 8 hours. In tests of a full year with `thermal_formulation: "full_load_dispatch"`, `price_duals`
and `overlap_days: 7`, Julia peaked at:

| Neighbors | Peak memory |
|---|---|
| fixed-price trade | 3.9 to 4.5 GB |
| modeled neighbors | 4.3 to 5.2 GB |

With `SCRATCH` in memory, add the job's scratch folder at its largest: `inputs_gb` in `job.json` plus `staging_gb` in
`timing.json`. In a test of 72 full years on one node with Gurobi, jobs with scratch in memory peaked at up to 5.8 GB.

Scratch in memory is faster where a node's disk is slow. In that test, writing the results to `/dev/shm` instead of
the node's disk cut a year from 50-68 minutes to 18-35, with the same objectives.

Jobs use about 0.8 GB of scratch each. With `results_detail: "full"` they copy about 53 MB to `RESULTS_ROOT`, 37 MB of
it `results.nc`.

Every job repeats some overhead: loading packages, compiling, building the model and packing. On a laptop, without
the image, a one-day job took 6.6 minutes, 1.2 of them in the simulation step.

### CPUs and throttle

`sites/slurm-singularity.env` asks for 2 CPUs, one physical core where SLURM counts each core as two CPUs. Set
`CPUS_PER_TASK=1` where it counts cores.

THROTTLE (30 by default) caps the jobs that run at once. Check the cluster's fair-use rules before raising it.

### Starting a batch

Where the data, the Julia packages and the runs' inputs are on one shared file server, hundreds of jobs that start at
once can saturate it and stall the jobs while they load their modules. To keep a batch from stalling the file
server:

1. Don't start a batch while other jobs are reading heavily from the file server. Pass `submit.sh` a dependency
   instead, so that the batch's first array waits until those jobs have ended:

   ```
   batch/slurm/submit.sh slurm-singularity manifest.csv --dependency=afterany:<job id>
   ```

2. Leave the stagger on. Each of an array's first THROTTLE tasks waits *i* × STAGGER seconds before loading its
   modules, where *i* is its task number; STAGGER is 2 by default. `STAGGER=0` turns the stagger off.

3. Check the first tasks a few minutes after they start:

   ```
   batch/slurm/status.sh slurm-singularity <array job id>
   ```

With THROTTLE = 380 the stagger spreads the first wave over about 13 minutes, and with THROTTLE = 30 over about a
minute. Later tasks start as earlier ones finish.

`status.sh` counts the tasks at each step that `job.sbatch` logs: its start line, the stagger wait, `modules loaded in
N s`, `job.py`'s `job <i>:` line, then `done` or `FAILED`. It lists the tasks that have spent more than STALL minutes
(default 5) starting up.

If the first tasks are stuck, cancel the array with `scancel <array job id>`. With a large THROTTLE, the first tasks
can be found stuck while most of the wave is still waiting, so cancelling then spares the file server the rest of the
wave's startup.

## AWS

`aws/stack.yaml` (not yet deployed) creates:

- a Spot compute environment that scales to zero, on AMD m7a and r7a instances, where a vCPU is a physical core;
- a queue;
- a job definition with 1 vCPU and 6 GB per job, retried when Spot reclaims an instance.

A retried job starts its year again from the beginning. A full year took 74 minutes on a laptop, and AWS advises
against Spot for jobs of an hour or more. If reclaims are frequent, deploy with `Pricing=EC2` (on-demand).

Copy the inputs to the bucket, then submit:

```
aws s3 sync runs/ s3://<bucket>/data/runs/ --exclude "*/output/*"
aws s3 sync time_series/ s3://<bucket>/data/time_series/
batch/aws/submit.sh batch/examples/test_run.csv s3://<bucket>
python batch/collect.py --manifest batch/examples/test_run.csv --results s3://<bucket>/results
```

## On a laptop

To run one job on a laptop without a container (it needs uv and juliaup's Julia 1.12), use `sites/local.env`:

```
SITE_NAME=local BATCH_DIR=$PWD/batch MANIFEST=<manifest.csv> SLURM_ARRAY_TASK_ID=0 bash batch/slurm/job.sbatch
```

# Sustainable Flowshop Scheduling with Shared I/O and Variable Batching

MILP model, BEDD heuristic and Gantt visualization for a 4-machine smartphone
refurbishment flowshop in which machine M1 is a shared bottleneck (loading and
packaging) and machines M2–M4 allow family-based batching to cut setup energy.

Assignment 2 — Industrial Systems Optimization, University of Genoa, 2026.
Author: **Federico Gossetti**.

## Problem

| Stage | Machine | Operation |
|-------|---------|-----------|
| 1 | M1 (In)  | Diagnostic loading |
| 2 | M2       | Laser decapping (family-specific calibration) |
| 3 | M3       | Ultrasonic cleaning (high setup energy) |
| 4 | M4       | Micro-soldering (temperature stabilization per family) |
| 5 | M1 (Out) | Final testing and eco-packaging |

Constraints: M1 is a single-unit resource, so a loading task and a packaging
task can never overlap; a setup energy penalty on M2–M4 is paid only when the
machine switches device family; batch size is capped by machine capacity.

Objective: minimize `sum(Tardiness) + Weight * sum(Setup Energy)`, with
`Weight = 5.0`.

## Repository layout

```
.
├── src/
│   ├── milp_flowshop_scheduling.m   # Tasks 1–4: DB query, MILP, BEDD, Gantt
│   └── db_config.m.example          # template for local DB credentials
├── docs/
│   └── assignment_brief.pdf         # original assignment text
├── results/
│   ├── gantt_chart_10min.png        # optimal schedule, Gantt chart
│   └── gantt_report.png             # annotated schedule report
├── LICENSE
└── README.md
```

## Requirements

- MATLAB R2021b or newer
- Optimization Toolbox (`optimproblem`, `intlinprog`)
- Database Toolbox
- MySQL 8.x server
- MySQL Connector/J (JDBC driver jar)

## Setup

1. Create the MySQL schema `industrialAutomation` with three tables:

   - `Orders` — `OrderID`, `FamilyID`, `Proc_M1_In`, `Proc_M2`, `Proc_M3`,
     `Proc_M4`, `Proc_M1_Out`, `DueDate`
   - `FamilyGroups` — `FamilyID` (`FA`, `FB`), `FamilyName`
   - `SetupCostMatrix` — one row per machine M1–M4, sorted by machine:
     `SetupTime_min`, `SetupEnergy_kWh`, `MaxBatch_units`

2. Copy the config template and fill in your own credentials and driver path:

   ```sh
   cp src/db_config.m.example src/db_config.m
   ```

   `src/db_config.m` is gitignored, so credentials never reach the repository.

3. Run from the `src` directory:

   ```matlab
   cd src
   milp_flowshop_scheduling
   ```

## What the script does

1. **Task 1 — Database.** Queries `Orders` joined with `FamilyGroups` plus the
   setup cost matrix, and exports the resulting batching strategy to
   `Optimized_Batch_Sequence.csv`, showing which jobs share a batch.
2. **Task 2 — MILP.** Builds the model: assignment variables `x(j,k)`, setup
   triggers `z(k,m)`, start/completion times `S(k,m)`/`C(k,m)`, tardiness
   `T(k)`, and `y_overlap(k,q)` for M1 in/out disjunction. Constraints cover
   assignment, flowshop precedence, machine sequencing with setup times,
   maximum batch windows, M1 bottleneck sharing and tardiness.
3. **Task 3 — BEDD vs MILP.** Runs the Batch-Earliest-Due-Date heuristic
   against the MILP on random instances of N = 10, 20, 40 jobs, with a 120 s
   solver time limit, and prints a comparison table of objective and runtime.
4. **Task 4 — Gantt chart.** Draws the optimal schedule with setup blocks in
   gray and the two device families in distinct colors, showing the M1
   in/out interleaving. See `results/`.

## Results

![Gantt chart of the optimal schedule](results/gantt_chart_10min.png)

The MILP is exact but scales poorly: beyond roughly 20 jobs it hits the time
limit, while BEDD returns a schedule in milliseconds at the cost of a worse
objective. The comparison table printed by Task 3 quantifies the gap.

## License

MIT — see [LICENSE](LICENSE).

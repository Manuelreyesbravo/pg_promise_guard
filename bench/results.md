# bench/scan_cost.sh results

What one scan costs, on a catalog of a known size. Method: the script builds 1,000 tables in
schema `app`, each with a primary key, a UNIQUE index, a CHECK constraint, a foreign key and a
trigger, plus one breach (a disabled trigger) and one gap (a NOT VALID CHECK); then it times 20
calls inside one `DO` block, three times per function, on a throwaway server. Each figure is
the median of 12 rounds of the script (one round: the middle of its three timings), with its
95% confidence interval, and it counts only if a second run of 12 rounds, started a minute or
more later, has its median inside that interval.

- Date: 2026-11-28
- Code: pg_promise_guard 0.2.12 (5726055; later commits change text only);
  `bench/scan_cost.sh` as committed in 2000d63.
- PostgreSQL 19.0, built from `REL_19_STABLE` 8efc01ba3ec, `CFLAGS=-O2`, no assertions,
  `initdb` defaults. The data directory was on tmpfs: the scan only reads the catalog, and
  the disk was shared with other work at the time.
- Catalog: 5,425 `pg_class` rows, 4,197 constraints, 5,000 triggers, 3,164 indexes. (More
  constraints than on PostgreSQL 13: since 18, NOT NULL constraints are in `pg_constraint`.)
- Machine: AMD Ryzen AI 9 HX 370, 30 GiB RAM, Fedora, Linux 7.3.3; a desktop, with the run
  pinned to four Zen 5 cores (and their SMT siblings) that other jobs were kept off. A fixed
  CPU loop was timed before and after every round, and a round where it ran more than 8%
  slower than at idle was discarded.
- Command: `PGHOST=<socket dir> PGPORT=<port> bash bench/scan_cost.sh`, 12 times per run

| call | per call, median of 12 (95% CI) | second run |
|---|---|---|
| `check_promises('app')` | 16.79 ms (16.55-16.92) | 16.76 ms |
| `promises_kept()`, a breach present | 16.85 ms (16.67-17.15) | 16.69 ms |

This backs the README's "cheap enough to run every minute". 0.2.11, measured the same way,
moved between 15.3 and 16.6 ms from one run to the next, so a difference with 0.2.12 is no
larger than that drift. These replace figures taken on 2026-11-12 on PostgreSQL 13.23 with
0.2.10, three repetitions each and no pinning: about 10 ms per call. One machine's numbers on
one catalog: re-run the script on yours.

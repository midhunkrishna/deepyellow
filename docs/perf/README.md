# dy-perf

Times each analysis and layout phase on one generated tree (`ScaleTree`, never the real disk).

    swift build -c release --product dy-perf
    .build/release/dy-perf --files 1000000 [--seed 7] [--repeat 3] [--json]

Each row is the best of `--repeat` runs, in milliseconds. `[bg]` phases run off the main thread in the app today;
`[main]` phases run on it. The tree is built once, so "tree build" is a single run. Below the table: node count,
resident bytes per node after the build, peak resident memory, and anything that could not be measured.

Run it from the repo root so `rules/` is found, or set `DEEPYELLOW_RULES` to a rules folder.

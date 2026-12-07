# Command line

The `deepyellow` command reads a folder and prints what the app would show. **It is read-only and has no delete command, by design.** Nothing you can type to a subcommand changes a file, and the commands that suggest cleanups only print them.

## Setting it up

The command and the app are one binary: `DeepYellow.app/Contents/MacOS/DeepYellow` serves both. `Contents/Resources/bin/deepyellow` is a small script that follows its own symlink and runs the binary in command mode. The name `deepyellow` is a symlink since `DeepYellow` and `deepyellow` would collide on a case-insensitive disk.

Link it with **DeepYellow > Install Command Line Tool...** (it asks first, and offers `~/.local/bin`, which needs no administrator rights) or with the [one-line installer](install.md#route-2-the-one-line-installer). To check that it works, run this:

```
deepyellow --version
```

## Commands

```
deepyellow <path>                        open the app on a folder (works when already running)
deepyellow --demo                        open the app on the sample disk
deepyellow <path> --read-only            open the app on a real scan where nothing can be moved
deepyellow things <path> [--min 100mb] [--top N] [--json]
deepyellow reclaim <path> [--json]
deepyellow spectrum <path> [--json]
deepyellow dupes <path> [--min 1mb] [--json]
deepyellow shape <path> [--json]
deepyellow sql <path|--demo> "<query>" [--json | --csv] [--top N]
deepyellow --version | --help
```

### Open the app

`deepyellow <path>` opens DeepYellow on the folder, and uses the running app if there is one. The same thing works from Finder, because folders are registered as documents: `open -a DeepYellow <path>`, dropping a folder on the Dock icon, and Open With all work.

`deepyellow --demo` opens the built-in sample disk, which is made up and doesn't touch your files. A demo always starts a new instance, so it does not take over a window that is already scanning something real.

**`--read-only` is the natural way to try the app on a real disk without risking anything.** Both `deepyellow <path> --read-only` and `deepyellow --read-only <path>` do a real scan, so the sizes, the map and the advice are real, and in that mode nothing can be moved to the Trash.

`deepyellow --print-open-args <path>` (it can be combined with the other open flags) prints what would be launched, which app, which folder, which arguments and whether a new instance would be used, and launches nothing. It is meant for scripts and tests.

### `things`

This prints a ranked list of the biggest [Things](views.md#things) under a path. Files and folders are peers, and the list is cut at a size threshold so that it is disjoint and adds up to the total.

| Option | Meaning |
|---|---|
| `--min <size>` | Threshold, for example `100mb` or `1gb`. Without it the threshold is chosen to give about 25 rows. |
| `--top <N>` | Show only the largest N rows. **This truncates the list, so a truncated list does not add up to the total.** The header still shows the whole total. |
| `--json` | Machine-readable output |

Sizes use decimal units, `b kb mb gb tb`.

```
$ deepyellow things ~/Downloads --min 1mb --top 5
Things under ~/Downloads  ·  47.2 MB total  ·  cut at 1.00 MB  ·  5 rows

  ████████████████████    13.6 MB     29%  Install macOS.pkg
  ████████████▎           8.39 MB     18%  Xcode_15.2.zip
  █████████▎              6.29 MB     13%  Ubuntu-24.04.iso
  █████████▎              6.29 MB     13%  old-backup.zip
  █████████▎              6.29 MB     13%  design-handoff/Ubuntu-copy.iso
```

*The output above is real, from a small made-up folder with names like the demo disk.* The header gives the total, the threshold used, and the number of rows shown. Each row has a bar, the size, the share of the total, and the path relative to the folder.

### `reclaim`

This groups what it finds by [safety tier](safety-and-accounting.md#tiers) using the [built-in rules](reclaim-rules.md), and then prints the worklists: forgotten large things, leftovers of apps that look gone, and the largest things you have not decided about. Where a rule has an official cleanup command, it is printed and never run. Duplicates are not read here, so use `dupes` for those.

```
$ deepyellow reclaim ~/Downloads
Reclaim under ~/Downloads  ·  47.2 MB scanned

Safety groups
  none of the built-in rules match here

Worklists
  Largest, undecided: 47.2 MB in 8 items
      The 8 biggest things you haven't decided on, 47.2 MB in all.
        13.6 MB  Install macOS.pkg
        8.39 MB  Xcode_15.2.zip
        6.29 MB  Ubuntu-24.04.iso
        6.29 MB  old-backup.zip
        6.29 MB  design-handoff/Ubuntu-copy.iso
  Duplicates: not read here. Run `deepyellow dupes <path>`.
```

(The sample folder is not under a place any rule knows about, so no safety group matches. On a real home folder the groups appear first.)

### `spectrum`

This prints the [Spectrum](views.md#spectrum), which shows how many files and how many bytes fall in each size range, with three ranges per decade.

```
$ deepyellow spectrum ~/Downloads
Spectrum of ~/Downloads  ·  8 files  ·  47.2 MB

  size range                    files   bytes
  1.00 MB to 2.00 MB                1   ▉                        1.05 MB
  2.00 MB to 5.00 MB                2   ████▋                    5.24 MB
  5.00 MB to 10.0 MB                4   ████████████████████████ 27.3 MB
  10.0 MB to 20.0 MB                1   ████████████             13.6 MB

The 5 largest files hold 80% of the bytes.
```

### `dupes`

This lists exact duplicates, which means the same size, the same head and tail, and the same SHA-256. Hard links and clones of the same data are not duplicates, and iCloud placeholders are skipped and never downloaded. Files are read and never changed. `--min` sets the smallest file considered and defaults to `1mb`.

```
$ deepyellow dupes ~/Downloads --min 1mb
Duplicates under ~/Downloads  ·  6.29 MB wasted in 1 sets  ·  13.0 MB read

  ██████████████    6.29 MB wasted  2 copies of 6.29 MB
      Ubuntu-24.04.iso
      design-handoff/Ubuntu-copy.iso
```

### `shape`

This prints counts and distributions that describe the shape of a folder tree: files, folders, depth, how many entries folders hold, file sizes by power of ten, hard link and clone copies and unreadable folders. It then prints the scan time, files per second, peak memory and the number of cores. It prints **no file or folder names, and no path except the one you typed**, so you can send the output to the developer when the app is slow on your disk. It is read-only.

```
deepyellow shape ~/Projects
deepyellow shape ~/Projects --json
```

### `sql`

This runs one [SQL](sql.md) statement against a scan of the path, or against the sample disk with `--demo`, so the examples don't need a real path. It is read-only like everything else here, and statements that write are refused.

```
deepyellow sql --demo "SELECT kind, human(SUM(size)) AS total, COUNT(*) AS files FROM files GROUP BY kind"
```

| Option | Meaning |
|---|---|
| `--top <N>` | Rows shown in the table, default 200. The rest are summarised as "N more rows". |
| `--json` | Every row, as JSON, written as it is produced |
| `--csv` | Every row, as CSV, written as it is produced |
| `--schema` | Print the `nodes` columns, the functions and the examples, then stop |

- The `nodes` table, the `files` and `dirs` views and the functions are the same as in the app. There are no views to drive on the command line, so `id` and `ids(id)` columns are just columns.
- **`mark` is always NULL**, because the command line has no decisions. **`safety` is computed only when the query text mentions it**, so queries that do not use it do not pay for the safety scan.
- A refused or invalid statement prints a message on standard error and exits 65.

## Colour, piping and `NO_COLOR`

- On a terminal you get truecolor bars.
- When output is piped or redirected, or when `NO_COLOR` is set, no colour codes are written. The bars are still drawn with block characters, so the text reads the same.
- `--json` prints one JSON document on standard output.

## JSON

Every subcommand takes `--json`. Keys are written in a stable order and sizes are integer bytes. Each subcommand's own `--help` gives its shape:

```
things    {"path", "total", "thresholdBytes", "things": [{"path", "name", "bytes", "files",
          "kind": "item" | "rest", "items"?}]}
          A "rest" row stands for the smaller items inside "path".
reclaim   {"path", "total", "groups": [{"id", "title", "tier", "bytes", "reclaimableBytes",
          "files", "items", "cleanupCommand"}], "worklists": [{"kind", "title", "why", "bytes",
          "files", "items", "top": [{"path", "bytes"}]}]}
spectrum  {"path", "totalFiles", "totalBytes", "filesHolding80PercentOfBytes",
          "bins": [{"lower", "upper", "files", "bytes"}]}
shape     {"path", "shape": {counts, histograms and percentiles; no names}, "run": {"scanSeconds",
          "filesPerSecond", "peakResidentBytes", "cores"}}
dupes     {"path", "bytesHashed", "wastedBytes", "sets": [{"size", "copies", "wastedBytes",
          "paths": [...]}]}
```

Here is the real output of `things --json --top 2` on the same folder:

```
{
  "path" : "~/Downloads",
  "things" : [
    {
      "bytes" : 13631488,
      "files" : 1,
      "kind" : "item",
      "name" : "Install macOS.pkg",
      "path" : "~/Downloads/Install macOS.pkg"
    },
    {
      "bytes" : 8388608,
      "files" : 1,
      "kind" : "item",
      "name" : "Xcode_15.2.zip",
      "path" : "~/Downloads/Xcode_15.2.zip"
    }
  ],
  "thresholdBytes" : 1000000,
  "total" : 47185920
}
```

## Exit codes and errors

| Code | Meaning |
|---|---|
| `0` | Success |
| `2` | The path does not exist or is not a folder. A message goes to standard error. |
| `64` | Bad arguments: an unknown option, a missing or extra path, an invalid size. A message goes to standard error. |
| `65` | `sql` only: the query is invalid or was refused (for example a `DELETE`). A message goes to standard error. |

## Examples

To list everything over 1 GB as JSON and pass it to `jq`:

```
deepyellow things ~ --min 1gb --json | jq '.things[].path'
```

To write a report with no colour:

```
NO_COLOR=1 deepyellow reclaim ~ > reclaim-report.txt
```

## Permissions

A scan from a terminal can only read what macOS allows that terminal to read. macOS usually applies the permission of the terminal application, so if protected folders such as parts of `~/Library` are reported as unreadable, grant Full Disk Access to your terminal app. Unreadable folders are counted and reported, and they aren't hidden. See [Full Disk Access](install.md#full-disk-access).

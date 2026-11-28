# The benchmark

`make bench` compares the Release build of Base with Google Chrome on the Mac it runs on, prints a table and
writes every run to a JSON file in `build/bench/`. This file says how each figure is taken, so that a number
in the table can be trusted for what it is and no more.

```sh
make release                         # build what you want measured
make bench                           # launch, memory, idle cost: about 12 minutes, behind your windows
make bench ARGS="--quick"            # a two-minute pass to see it work
make bench ARGS="--speedometer"      # also Speedometer 3.1: takes the screen for a minute or two
make bench ARGS="--help"             # every option
```

## How the browsers are run

- **Base**: `build/Build/Products/Release/Base.app` (or `--base-app`), with `BASE_SUPPORT_DIR` set to a new
  empty folder, so its tabs, history and cookies are its own.
- **Chrome**: `/Applications/Google Chrome.app` (or `--chrome-app`), with `--user-data-dir=<new empty folder>
  --no-first-run --no-default-browser-check --use-mock-keychain`. A Chrome you already have open is another
  process with another folder; the two don't meet.
- **Arc** can't be started on an empty profile. If it is open, its memory and process count are read as they
  are and shown in a row marked as not comparable (it has your tabs, not the test pages). It is never started,
  driven or quit.

Every browser is started through macOS as a new copy, in the background (your window keeps the keyboard), on
a new profile each time. The profile folder's path is among the arguments of every process a browser starts;
the benchmark measures and stops only processes that carry it. Whatever way the run ends (finished, failed,
Ctrl-C), the wrapper script stops the browsers it started, its web server, and removes its temporary folder.
Nothing needs sudo.

Base's settings are shared between every copy of Base on the Mac, so the benchmark writes none. The ones that
matter are given as launch arguments, which hold for that process only: `-suspendAfterMinutes 0` (every page
stays loaded, whatever your own setting is; Base's default is an hour, far longer than a run) and
`-setupCompleted YES` (the first-run assistant stays closed). Base's window opens at the size yours had last,
and Chrome's is sized so that the page area inside it is the same; both sizes are in the notes under the table.

## What is measured

**Launch.** The time from asking macOS to start the browser until a small page served from this Mac has
fired its `load` event, which the page reports to the benchmark's server. Five launches each by default, taking
turns, with the median and the range. Files can't be dropped from memory without sudo, so only the first
launch of each browser is anywhere near a cold start (the table shows it separately); the rest are warm.

**Memory.** Four pages are opened at once, and 30 seconds after the last has loaded the memory of the whole
browser is added up: its main process and every helper it started. The figure is *physical footprint*, the
one Activity Monitor shows and `footprint` and `vmmap --summary` print, read from each process's own
accounting. Resident size (RSS) is not used: it counts memory shared between processes once for each of them.
A second table says where the memory is (the app itself, graphics, pages, extensions, services). Memory the
system holds for a browser outside its processes (the window server, graphics drivers) isn't counted, for
either browser.

**Idle cost.** With the same pages open and nobody touching anything, the processor time every process used
over 60 seconds, from the difference of two readings; shown as seconds of CPU per minute and as a share of one
core. Also how often the processes woke a sleeping processor, the average of `top`'s POWER column over the
period (the figure Activity Monitor's Energy Impact is built from), and the processor energy macOS charged to
the processes, as milliwatts. None of the energy figures include the screen.

**Page speed** (`--speedometer`). Speedometer 3.1's score. A browser slows a page nobody can see, so each
window has to be in front and uncovered for the run (under a minute each): the script says so and counts down
before it takes the screen, and hands the screen back afterwards. A page on another site can't be read from
outside, and Base has no remote-control port to ask through, so Speedometer's files are fetched from
browserbench.org (once; they are kept in `build/bench/cache`) and served from this Mac with one short script
added (`pages/speedometer-reporter.js`) that sends the score back when the run ends. That script also counts
the seconds the page was hidden or its window not in use, and a score with any is marked NOT VALID, with
the name of whatever was in front instead. A question from macOS that nobody has answered (a permission
prompt, say) stays in front of every window and does exactly this; the note then says so.
`--speedometer-background` runs it without bringing windows forward, to check that it works; those scores
are always marked not valid.

Each measurement is repeated (`--launch-runs`, `--runs`) and the table shows the median and the lowest and
highest value. The JSON file has every run and every process.

## The pages

The four pages are in `pages/`, served from `127.0.0.1` on a free port by the benchmark itself, so every run
loads the same bytes and the network plays no part:

| Page | What it is |
| --- | --- |
| `text.html` | A long read: forty chapters of made-up prose (300 KB of HTML), tables and lists. This is the page left showing. |
| `images.html` | Twelve pictures of 1600 × 1067 pixels, all loaded at once. |
| `animation.html` | CSS animations, a canvas redrawn every frame, intervals of 100 ms and 1 s, a chain of timeouts. |
| `app.html` | A small app: 20,000 records in memory, a table drawn from them, and a feed that changes 150 of them every second and redraws. |

Everything in them is made up or drawn for the purpose (the prose from a word list, the pictures from a seed),
and everything they do is seeded, so every run does the same work. `beacon.js` is how a page tells the
benchmark that it loaded, how big its page area is, and whether it believes it is on screen. `launch.html`
is the page the launch test waits for.

`--sites https://a.example,https://b.example` opens real sites instead. They change from visit to visit and
can't report that they loaded (the benchmark waits a fixed 20 seconds), so those figures are for curiosity,
not for comparing one day with another.

## What isn't even, and what the table says about it

- **Tabs in the background.** A browser tells every tab but the one showing that it is hidden; the page then
  slows its timers and stops animating. The pages report whether they were told, and the notes say how many
  in each browser still believed they were on screen. A browser that doesn't tell them pays for it in the
  idle figures, and it should: that is what leaving those tabs open costs in it.
- **Letting tabs go.** Base can suspend idle tabs and Chrome has Memory Saver. Base's is switched off for the
  run; Chrome's is left as a new profile has it, and acts only after a tab has been unused for much longer
  than a run lasts. The notes give the number of page processes before and after the idle period: a drop
  means pages were let go.
- **Housekeeping on a new profile.** In its first minutes on a new profile Chromium fetches its components
  (certificate and safety lists, the media decryption module: tens of megabytes). Base's Chromium does this as
  Chrome's does, about a minute after launch, which is inside the idle period. It is in both sets of figures,
  and a profile that has been used for a while costs less than the table says.
- **Windows in the background.** Both browsers are measured as a browser left open behind other work. With a
  window in front and a page animating in it, both cost more.
- **The rest of the Mac.** Other work on the Mac makes launch times and CPU figures noisy. The header gives
  the load average, and the notes say so when it is high, when the Mac is on battery or in Low Power Mode.
  For figures to keep, run it on mains power with little else open.
- **Versions.** The header gives macOS, the Mac, both browsers' versions and the Chromium each is built on
  (as its own pages report it).

## Files

- `bench.sh`: the wrapper `make bench` runs. Builds the tool, makes the temporary folder, cleans up.
- `Sources/`: the tool (Swift, built into `build/bench/basebench`): the web server, starting and stopping
  browsers, reading processes, the three tests, the table.
- `pages/`: the test pages and the two scripts that report back.

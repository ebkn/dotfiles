# warm-up-device

Keep a cold laptop warm with a steady, moderate CPU load.

```
warm-up-device              6 cores for 60 minutes
warm-up-device 8            8 cores
warm-up-device -t 20m 4     4 cores for 20 minutes
warm-up-device -t 0         until stopped
warm-up-device --battery    keep going on battery power
```

Ctrl-C stops it. A duration is `30s`, `20m` or `2h`; a bare number is minutes.

## Why a fixed number of cores

An aluminium case sits at room temperature in winter, and it is cold to rest
the hands on. A full-tilt job (an image batch, a build) warms it, but goes
past the point where the fans start. A fixed number of busy cores holds the
machine below that point: the heat is constant, so the case reaches a steady
temperature instead of cycling.

The right number depends on the room and the machine, so it is the argument.
Tried by hand on an 18-core Apple silicon laptop: 4 cores warmed the case
without fan noise and left room to go higher, which is where the default of 6
comes from. `WARM_UP_DEVICE_CORES` changes the default. Judge a new number
after 10–15 minutes; the case lags the load.

More cores than the machine has are refused: the extra loops add no heat,
only contention, and the likely cause is a typo.

## What stops it

- **Ctrl-C**, a `SIGTERM` or a hangup.
- **The time limit**, 60 minutes unless `-t` says otherwise. A heater left
  running in a forgotten tab costs battery health for nothing, so running
  without a limit has to be asked for (`-t 0`).
- **Going onto battery power**, checked with `pmset -g batt` at start and
  every 30 seconds after. `--battery` turns the check off. A power source
  that cannot be read is an error, not "mains": the check exists to stop a
  battery draining unnoticed, and a guess would defeat it. So off macOS,
  where there is no `pmset`, it runs only with `--battery`.

## Workers stop with the command, even a killed one

Each worker is a busy loop in a subshell, not `yes >/dev/null`, so that it can
check between spins that the command is still alive. The command's trap kills
the workers on every exit it sees — but a `SIGKILL` runs no trap, and a
worker left behind would heat the machine until someone noticed the fans.

The trap is still there because it is immediate, and the check is not: a
worker looks only between spins.

## Environment

| Variable | Default | |
| --- | --- | --- |
| `WARM_UP_DEVICE_CORES` | 6 | number of cores when no argument is given |
| `WARM_UP_DEVICE_POLL` | 30 | seconds between checks of the power source and the clock; the suite sets it small |

## Testing (`warm-up-device.test.sh`)

`pmset` and `getconf` are stubs: CI is Linux and has no `pmset`, and the CPU
count must not depend on the runner. The `pmset` stub reads the power source
from a file, so a case can pull the plug while the command runs.

Workers are counted as the command's child processes other than its `sleep`.
The `pmset` call is a child too for the instant it runs, so the count is
polled until it matches, never read once.

The suite covers:

- the number of workers: 6 by default, the argument, `WARM_UP_DEVICE_CORES`,
  and the argument winning over the variable;
- no worker is left after a `SIGTERM`, after the time limit, after going
  onto battery, and after a `SIGKILL` of the command;
- on battery it refuses to start, and starts with `--battery`;
- a failing `pmset` is an error, and is not consulted under `--battery`;
- a core count of 0, a word, or more than the CPUs is refused, and exactly
  as many as the CPUs runs;
- a bad duration, a `-t` with nothing after it and an unknown option exit 1.

Not covered:

- **That the workers are busy.** CPU use over a few milliseconds is not a
  stable observable, so a worker that slept would pass.
- **The trap, apart from the parent check.** With the trap removed the
  workers still end, through the check, so no case tells the two apart.

The `SIGKILL` case was confirmed red by mutation (the parent check replaced
with `:`).

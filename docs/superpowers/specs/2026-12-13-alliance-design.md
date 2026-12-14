# Alliance: Utopia on one machine works through Utopia on another

Design, 2026-12-13. Built for the Mac in Utopia 0.3.3.

## Why

One person keeps three apps (Toolbox, Heracles, Utopia) on macOS and on
Windows, with Linux to come. Each app stays native to its system. A Windows
version falls behind when nobody goes to the Windows machine and asks for the
port. The owner works on the Mac, in Utopia, and wants Utopia to show where
each port stands and to carry the port out on the other machine.

## Words

- **Prime**: the machine where the alliance is set up and driven from.
- **Worker**: a machine that accepts a prime. It runs Utopia too.
- **Alliance**: the link between one prime and its workers.
- **Counterpart**: the folder on a worker that matches a workspace on the
  prime (Heracles on the Mac, Heracles for Windows on the worker).
- **Lead** and **port**: the prime's repository and the counterpart's.

## What the owner sees

Alliance has a pane of its own and a menu in the menu bar, as Extensions has.

On the prime:

    Alliance                                    This Mac is the prime
    Workers
      ● Windows 11    connected       Utopia 0.3.3
      [ Add a worker… ]
    Counterparts                                              By itself
      Heracles   →  Windows 11 › Heracles for Windows   0.6.0, level   [✓]
      Toolbox    →  Windows 11 › Toolbox for Windows    0.6.3, level   [✓]
    Instruction for a run…

On the worker:

    Alliance                                    This PC is a worker
      [✓] Accept an alliance (port 8867)
      Prime: the Mac's name, connected
      Counterparts here: Heracles for Windows, Toolbox for Windows
      Running for the prime: Claude in Heracles for Windows   [ Stop ]
      [ Leave the alliance ]

**Forming it.** On the worker, switch on "Accept an alliance". On the prime,
choose "Add a worker…" and type the worker's name or address. Both screens
show the same six digits; click Allow on the worker. This happens once.
After that the prime connects by itself whenever both copies are open.

**Counterparts.** In a workspace on the prime, pick a worker and one of the
workspaces that worker lists. Each counterpart has its own "by itself"
switch.

**Where a port stands.** The status bar of a workspace with a counterpart
says one of:

| Status | Means |
| --- | --- |
| level | The port's newest published release has the lead's version |
| behind | The lead has a newer published release |
| working | A run is going on the worker |
| needs you | The run has printed nothing for 30 minutes and there is no draft |
| draft waiting | The port has a draft release with the lead's version, holding its files |
| stopped | The run's program ended and there is no draft |

**The pane "Claude on <worker>".** Claude Code running in the counterpart's
folder on the worker, shown and typed into on the prime like any terminal.

**A run.** When a workspace is behind, its switch is on and the worker is
connected and idle, the prime starts Claude Code in the counterpart with an
opening instruction (a text in the Alliance pane, the same for every
workspace). The default:

> {lead} has published version {version}. Bring this app level with it, as
> this repository's notes describe for a parity update, and test it. Then
> build the release and leave it on GitHub as a draft. Do not publish it.
> If you cannot finish, say what stopped you.

A run is the pane "Claude on <worker>" started with that instruction. It is
over when its draft is waiting or its program ends; the pane stays until the
owner closes it, so what Claude said can be read and answered. Closing it
asks whether to end the session on the worker too. A session left from one
version's run is ended when the next version's run starts.

The prime posts a notification when a run starts, needs the owner, has a
draft waiting or stops. The owner publishes the draft on GitHub; the status
then reads level.

There is one run by itself for a workspace and a version. After "needs you"
or "stopped" nothing starts again by itself; the row offers "Run Again". A
row whose switch is off offers "Start a Port Now" when it is behind.

The owner can also start "Claude on <worker>" by hand, with no instruction.
That is not a run. No run starts in a counterpart while a session the owner
started is still going. Showing the pane starts nothing by itself.

## Rules

- **Every copy of Utopia has Alliance, on every system, and can be a prime
  or a worker.** The owner chooses which, in the Alliance pane. A copy is
  one or the other at a time. The sketches above show a Mac as prime and a
  PC as worker only because that is the owner's first use.
- **One port, 8867 over TCP**, open on the worker only while "Accept an
  alliance" is on. The switch is off until the owner turns it on.
- **The worker agrees to its prime once.** Each copy of Utopia makes a key of
  its own. Forming the alliance records each side's key on the other. From
  then on every connection is encrypted and each end proves its key. A
  worker has one prime and answers nobody else. A worker that has a prime
  shows no request to form another.
- **What a prime may ask of a worker, and nothing more:** its name, system
  and version; its list of workspaces; a workspace's GitHub repository; to
  make a workspace a counterpart, or stop it being one; to start Claude Code
  in a counterpart, with or without an opening instruction; to carry that
  terminal's text both ways, resize it, end it, and pick it up again after a
  break.
- **Counterparts are set on the prime and kept on the worker.** The worker
  lists them in its pane and starts nothing for the prime anywhere else.
- **A run belongs to the worker.** It keeps going when the prime sleeps,
  quits or loses the connection. The prime picks it up on reconnecting, with
  the recent text. It ends if the worker's Utopia quits, which asks first.
- **The worker shows what runs for its prime** and can stop it.
- **One run at a time on a worker.** A worker is busy while a run on it is
  working or needs the owner. Another workspace that is behind waits.
- **Nothing is published by Utopia or by a run.** A run ends at a draft.
- **Work runs as whoever is signed in at the worker**, with that account's
  own Claude sign-in and keys. Utopia asks for no administrator rights. The
  system's firewall may ask once to allow the port.
- **Utopia adds nothing to the worker's Claude command.** A run uses the
  command in the worker's own Claude setting, so what Claude Code may do
  without asking is set there, by the owner. Where it asks, it waits, and
  the prime comes to say "needs you".
- **Where a port stands is read on the prime from GitHub**, with the owner's
  `gh` sign-in, which is what lets it see a draft: newest release that is
  not a draft or pre-release, tag `vX.Y.Z`, compared by number. Read at
  launch, every 15 minutes, more often during a run, and on "Check Now".

- **Forming is limited.** A caller can work out the six digits before the
  worker shows them, so it must not be able to ask again and again until
  they suit it. Every request that does not end in an alliance is counted;
  after three a worker takes no more until its switch is turned off and on.
  A code stays on show for five minutes at the most. (Added when the Mac
  version was reviewed.)

## Goals, and what it is not

Goals: the three Windows ports follow their Mac apps without the owner going
to the worker to ask; the owner sees the state of every port in Utopia; the
same thing works for a Linux worker later.

Not part of this: editing a worker's files from the prime, or its explorer,
search or git graph; copying files between machines; workers reached across
the internet; more than one prime for a worker; publishing; the move of
releases and updates to the Applications repository; the first port of
Utopia itself to Windows or Linux, which is done by hand.

Must never happen: a release published without the owner; someone who is not
the prime running anything on a worker; a run in a folder the owner did not
make a counterpart; the port open while the switch is off.

## Approaches

Where the automation lives:

- A repository of its own with a watcher program on each port machine.
  Turned down by the owner: one more repository, and its purpose was not
  plain.
- A script in each Windows repository. No new repository, but the same
  script kept in several, and nowhere to see the state.
- **A feature of Utopia (chosen, the owner's idea).** The editor already
  runs Claude Code in a pane and is where the owner works.

How a worker comes to trust the prime:

- **Allow once at the worker (chosen).** One click, once.
- First to connect. Nothing to do at the worker, but anything on the
  network could get there first.
- Ride SSH on port 22. Set up wholly on the prime, but the work would not
  run as the person signed in at the worker's desktop, and might not reach
  the signing key the Windows ports keep in that account.

The port:

- **8867 (chosen)**: "UTOP" on a phone keypad, unassigned in the official
  registry, needs no root on Linux.
- A low well-known number such as 70. It belongs to another service and
  needs root on Linux.

## How it is built

Decided:

- **The connection lives in the Rust core**: listening, connecting, the
  keys, forming an alliance, encryption and the messages. Every system's
  Utopia shares it.
- **Each system's own code does the rest**: the Alliance pane and menu, the
  status bar, notifications, and running the terminal on a worker (on the
  Mac, the terminal Utopia already has).
- **No cryptography of our own design.** Encryption and keys come from a
  maintained library. The six digits must be safe against someone in the
  middle who can try many keys, so they come from a published scheme for
  comparing short codes (each side commits before it reveals).
- **Private keys stay on their machine**, in the system's protected store.

Left to the builder: the library, the message names and framing, how often
the prime retries a worker, how much recent text a worker keeps for a
reconnect, how the opening instruction reaches Claude Code, and whether a
terminal bell on the worker becomes a notification on the prime.

Checking it without a second machine: two copies on one Mac, each with its
own `UTOPIA_SUPPORT_DIR`, one as prime and one as worker on `127.0.0.1`,
driven by `UTOPIA_RUN` steps. The core's part has `cargo test`s: an alliance
forms, a wrong key is refused, a worker with a prime refuses another.

## Order of work

1. The owner ports Utopia 0.3.0 to Windows by hand. Not part of this design.
2. Alliance is built in Utopia for the Mac and tried on one Mac. It is
   released, as 0.3.3, when the owner says. (Built and released on
   2026-12-14; the owner chose the number.)
3. 0.3.3 is ported to Utopia for Windows. This is the last port started by
   hand at the worker.
4. The alliance is formed and counterparts are set for Heracles, Toolbox and
   Utopia.
5. The first live run is the next Mac release of any of the three.

Linux: once Utopia itself has a first Linux port, a Linux machine is a
worker like any other.

## Outside Utopia

Each Windows repository needs two small changes, made there in the usual
way: its publish script gains a way to stop at the draft, and its notes say
that a run started by the alliance is the owner's standing request to commit
and push a parity update and to stop at a draft.

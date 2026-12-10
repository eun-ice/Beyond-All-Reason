# PR #9541: historical replay comparison branch

This branch is a validation companion for PR #9541. The December compatibility
changes are based on `b97173eff0`. It is tested as a backport onto the release recorded
in the replays, `2da8472e87`, using Recoil `2026.09.03`.

## Validation, 2026-12-10

The initial 26-replay batch on `6c437fee54` had 21 matching runs, two
divergences (`1c53186b` and `9675186b`), and three inconclusive runs with a
baseline Lua error or baseline desync. Keep those results tied to that revision.
The backport `fb5f7cb335` (`parityfix4`) matches the baseline through the
planned endpoints of both problem replays. All state and event samples agree
through frame 126,900 in `1c53186b` and 149,250 in `9675186b`. Both replay
pairs completed without engine desync warnings or Lua errors.

The allocation changes were tested on that backport with an instrumented
overlay. In the 626,526-command window of `9675186b` (frames 102,000 to
107,400), the sampled synced Lua peak dropped from 363.58 MiB to
232.63 MiB. The baseline measured 109.58 MiB. The optimized overlay and
baseline matched all 729 samples through the measurement endpoint at
frame 109,200, with zero engine desync warnings.

Two release-specific behaviors are emulated in the December runtime:

- `679ced3d48` tracks the release's old active-list index separately from the
  real active target when a list is replaced. The replay therefore performs the
  same release and Attack-target restore that the original index would trigger.
  In `9675186b`, this was traced to unit 12055 at frame 92,475.
- `b97173eff0` defers passive transitions during a slow validation pass to the
  per-unit sweep, preserving the order of issued engine calls. The affected
  releases were traced to frame 102,585 in `9675186b`.

The clean PR releases by active target identity and uses its own work queue.
The ordered engine calls matter to replay checksums even when the sampled
gameplay state agrees.

## Validation, 2026-10-21

The updated companion passes 843 Lua tests (one existing pending) and all 544
assertions in the isolated transfer engine fixture. These results replace no
historical full-replay claims: full replay equality has not been rerun.
The clean parent has a 512-entry Set Target cap. This companion deliberately
restores 128 for recorded single/area commands and leaves compact commands and
inherited lists uncapped. Tests distinguish those policies explicitly.

#9787 tracks the cursor when a live mouse gesture starts. Historical replay
comparison must continue to replay recorded network commands, not regenerate
commands by simulating mouse gestures. The widget fix remains in this branch;
this is a rationale for preserving recorded inputs, not a claim of verified
whole-replay parity. Alliance cleanup and allocation fixes also remain; a
replay exercising their changed behavior may require an explicit additional
compatibility delta, never a silent change to the baseline.

## Review the split

The clean PR includes shared lists/native batching, the review fixes and the
512-entry limit. The companion restores historical command limits and timing.
8192 remains a per-frame work budget, not a list-size limit.

The October companion introduced two runtime commits:

- `f66af828f0`: restore the 128-entry cap for old single/area commands. Compact
  commands and inherited builder lists remain uncapped. Tests assert the
  historical cap only on this branch.
- `bba90c747c`: restore the old 15-frame full sweep, slow-frame acquisition gap,
  deferred empty-list removal, synchronous transfer pruning, and lack of
  per-frame reassertion outside the acquisition chunk. These deliberately
  restore historical timing and its performance/behavior limitations. The
  corresponding budget/transfer/reassertion tests remain on the clean branch;
  this branch uses the historical timing expectations. Queue-index wrapping,
  validation-cursor preservation, shared-store cursor fixes, append deadlines,
  and builder inheritance coverage remain.

```sh
git diff e3dd33508a3bbfbfa6b48694c3154635cd170438 44040cfb5fd263d786e794cadabca3b413f10dfd -- luarules spec
```

Do not infer that all historical behavior is desirable, or that replay equality
proves the clean implementation incorrect. In particular, the companion's full
sweep is intentionally not bounded by the clean branch's validation budget.

## Archived validation, 2026-10-18 (pre-rebase revisions)

| Check | Old clean `9629ae3c1a` | Old compatibility `292125f07c` |
| --- | --- | --- |
| Full Lua suite, normal order | 782 passed, 1 existing pending | 776 passed, 1 existing pending |
| Full Lua suite, reverse file order | 782 passed, 1 existing pending | 776 passed, 1 existing pending |
| Transfer engine test | 544 assertions passed | 544 assertions passed |
| List rebuilt inside transfer callback | no | yes (historical behavior) |
| StyLua 2.5.2, changed files | passed | passed |

The existing pending test concerns turret aim in unit scripts (#7961).
The whole-tree type check used the locally installed EmmyLua 0.22.0, not CI's
0.24.0. Clean PR and unmodified upstream report the same three errors in
`AtlasOnDemand.lua` and `gui_pip.lua`; this is not a clean pinned-version gate.
The unmodified headless integration runner skipped all 20 tests, so its zero
exit status is not integration coverage. No new full historical replay parity
run or full-game player resign/take run is claimed for these SHAs.

## Reproduce the transfer test

Keep this directory outside a checkout you intend to switch, or invoke it from
a separate companion checkout. The source checkout must remain fixed throughout
the run. Supply development assets with map `Quicksilver Remake 1.24` and engine
`engine/recoil_2026.09.01/spring-headless`. Never point output at a production
installation. The output directory must not already exist.

```sh
python3 validation/pr9541/transfer.py \
  --source /path/to/checkout-at-the-tested-SHA \
  --assets /path/to/development-assets \
  --output /tmp/pr9541-transfer-clean

lx --lua-version 5.1 test
SPEC_ORDER=reverse lx --lua-version 5.1 test
```

Repeat with the compatibility checkout and a different output directory.
The runner records source SHA, gadget and harness hashes, invocation, exit
status, and engine log. Temporary game overlays link unchanged files and are
removed after execution. It creates 128 owners and 768 targets, shares 256,
captures/returns 32 owners, reassigns lists, and transfers the remaining 512.
Other gameplay gadgets are disabled after frame 1. This tests real engine
transfer callbacks, not lobby resign/take or whole-game replay determinism.

## Historical replay A/B protocol

Use the replay's recorded game revision and engine as the baseline, not current
master. Apply only the target-list/native-command runtime delta to a separate
copy of that recorded revision; resolve old gadget-handler APIs explicitly.
Use the compatibility runtime for the parity variant and record both the
source SHA and resulting backport SHA or patch hash. Do not change
unrelated unit definitions or balance to current master.

Run identical recorded packets, engine, map, RNG seed, observer and endpoint
for baseline and candidate. Compare sampled gameplay state and damage/death
events, require complete samples and clean Lua/engine completion, and record
actual multi-target command coverage. Run the clean variant separately and
report intentional cadence/limit differences. Replays do not rerun the LuaUI
packet sender; packet batching needs its own tests. Do not reuse older parity
results as evidence for these new SHAs, and do not compare performance as equal
workloads when gameplay diverges.

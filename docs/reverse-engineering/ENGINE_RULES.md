# Engine rules

What the original EV Nova CE executable does, rule by rule. Code comments and tests cite these
item IDs. Nothing decompiled is reproduced here.

Addresses refer to `EVNova.exe`, SHA-256
`4fd5d9b4b98a0ea8ae479a582e0c353f30d75cb86816d1435cedaf591ceaef32` (PE32, image base
`0x00400000`). One normalized tick is 1/30 s, so px/tick × 30 = px/s and px/tick² × 900 = px/s².

A "Re-read" paragraph wins over the text above it.

`scripts/reopen-progress.py` reads the `####` headings. An item without `**DONE**` counts as open.

Prefixes: `FL` flight, `WP` weapons and damage, `AI` NPCs and spawning, `EC` economy, government
and landed services, `MS` missions and story, `LD` loader, `OS` outfit special systems, `UI`
player-facing rules, saving and pilot state.

## Batch 0 — data decoding and parsing

#### MS-01 · mïsn Flags / Flags2 / RefuseText / AvailShipType offsets — **DONE**
`NovaResources_LoadMisnResourceDefs` 0x0043bbb0 reads Flags at +0x50 (80), Flags2
at +0x52 (82), RefuseText at +0x58 (88) and AvailShipType at +0x5a (90). Stock data agrees: +78
is 0 in all 791 mïsn and +86 is always 0.

#### MS-02 · NCB SET interpreter — moved from Batch 5 — **DONE**
`Mission_ExecuteMisnScriptEngine` 0x00449370 folds every byte to upper case.
Opcode letters arm a pending command and digits accumulate an operand. Any other byte is a
delimiter that executes the pending command. An opcode letter arriving while a command is
pending re-arms without executing, so `S862S863` runs only `S863`. `!NNN` (clear without `b`)
and `^NNN` (toggle) are valid. Each command has its own accepted operand range; control-bit
operands ≥ 10000 are ignored.

#### EC-01 · Commodity base prices come from STR# 4004 — **DONE**
The trade center 0x0048c730 reads base prices from STR# 0xfa4 (4004). Stock values
are `75, 350, 750, 900, 200, 550` (Food, Industrial, Medical, Luxury, Metal, Equipment).

#### LD-01 · Loader-side decodes and normalisations — **DONE**
The original loader `0x004bd3c0` normalises many fields at load time.
- gövt **SkillMult** at payload +0x30 (byte 48), × 0.01, with values < 1 → 1.0. It is consumed in FL-15.
- shïp **SkillVar** clamped to 1..50.
- gövt **MaxOdds** = int16 × 0.01, clamped to ≥ 0.01.
- sÿst **Person1–8 %Prob** at +0x7e (byte 126), clamped 0..100.
- përs **Aggress** clamped to {1, 2, ≥3 → 4}.
- oütf / shïp **BuyRandom** and **HireRandom** clamped 0..100, where **0 means never** (the Bible
says the opposite).
- Decode the unread shïp bits: Flags 0x0020/0x0040 (AI afterburner), Flags2 0x0001 (swarm),
0x0002 (standoff), 0x0100–0x2000 (cloak triggers), 0x0080 (ammo-out flee), Flags3 0x1/0x2
(miner), the EscortType field, and the class-capability blind-spot bits 0x1000/0x2000/0x4000.

#### LD-02 · Record zero-padding to fixed minimum sizes — from the coverage map — **DONE**
`Resource_GetByTypeAndId` 0x004ce250 with `Resource_ByteSwapAndPadRecordByType`
0x004ce700 and the descriptor interpreter 0x004ce660 (all unexplored by the decomp) zero-pad
every record to a fixed minimum size before any field is read. Sizes in bytes: mïsn 1970, shïp
1860, spöb 1118, oütf 1028, crön 822, jünk 676, nëbu 518, sÿst 428, përs 400, flët 306, öops
282, cölr 244, gövt 192, shän 192, ïntf 166, ränk 152, wëap 134, düde 88, röid 40, spïn 12,
bööm 6, chär 362 (plus ëbug 64, csüm 4). A short or old plug-in record therefore reads its
missing tail as zeros. The loader 0x004bd3c0 also ignores ids outside each type's slot range
(UI-16).

#### OS-01 · NPC capability probes read DefaultItems; stats do not — **DONE**
NPC max shield, armor, fuel capacity, speed, thrust, turn and regen use the class
base only: the outfit loop in 0x00463550 / 0x00463680 / 0x004638e0 / 0x00463a20 / 0x004640a0 /
0x004642e0 runs only for the player. Every *capability* probe, however, has an NPC arm that
walks the class's 8 DefaultItems (`class+0x14` ids, `class+0x24` counts):
- cloak and every cloak flag (0x00464b50, 0x00464c80, 0x00464db0, 0x00465090, 0x00464e30,
  0x00464f60, 0x004651a0, 0x00467e80);
- cloak-scanner reveal (0x004652a0), target-cloaked and target-untargetable scanners
  (0x0046ca60, 0x0046c930);
- fuel scoop (0x00463b30), mining scoop (0x0046cb90), fast jump (0x0046d080), multi-jump
  (0x0046cdd0), repair system (0x0046e540), jamming (0x00464810).

#### OS-09 · Outfit stacking quirks: once per owned def — **DONE**
Player jamming (0x00464810) adds each owned def's ModVal **once**, whatever the
count. Multi-jump depth (0x0046cdd0) is `max(1, 1 + Σ ModVal)` over owned ModType-32 defs, not
× count (OQ A3). ModType 45/46 (max guns/turrets, 0x004656a0) also add once per def (latent in
stock data).

#### UI-12 · Buoy message is read off by one — **DONE**
`System_ShowSystemEventMessage` 0x00467cf0 first tries `STR ` id+999, then
STR# 1000 entry `id`, which is **1-based**; shown for 0x1e0 raw calls (≈ 10 s). Message ≤ 0 shows
nothing.

#### UI-16 · Plug-in loading order and base-file precedence — **DONE**
`nv_LoadFilesInFolder` 0x0046f500 loads every top-level `*.rez` in `Nova
Plug-Ins` (fallback `Plug-Ins`, 0x0087265d), skipping subfolders, in FindFirstFileA order
(case-insensitive alphabetical on NTFS). Archives are prepended (0x004ff900) and lookups walk
head-first (0x004cdfa0), so the last file wins, by whole-resource replacement. `nv_WinMain`
0x004d2a80 opens `Nova.rez` before the Nova Files scan, so it is the *weakest* base archive.
The scenario loader 0x004bd3c0 keeps only ids inside fixed slot ranges (spöb/sÿst 0x800, oütf
0x200, wëap 0x100, shïp 0x300, düde 0x200, gövt 0x100, përs 0x400, flët 0x100, crön 0x200,
jünk 0x80, id = slot + 128). The registration gate on plug-ins is treated as always open (CE is
freeware).

## Batch 1 — flight, hyperjump, travel days, fuel, saving

#### FL-01 · Raw-call cadence — do first — **DONE**
`Frame_MeasureFrameTiming` 0x00432ea0 runs the loop at about 47.6 Hz (21 ms
floor) and publishes a normalized tick scale of 0.03 per ms. Most consumers scale by ticks, but
some run once per raw call: the afterburner push and cap decay, the disabled 0.995 damp, the
0.985 inertialess damp, rocket blending, bomb weathervane, jamming retarget odds, beam-record
ticks and particle life.

#### FL-02 · Base flight constants — **DONE**
Loader 0x004bd3c0, `Ship_ComputeShipEffectiveThrust` 0x004640a0 and
`Ship_ComputeShipEffectiveMaxSpeed` 0x004642e0 give max speed = Speed/100 px/tick, thrust =
Accel/10000 × 2.0 px/tick², and turn = Maneuver × 0.1 deg/tick. At 30 Hz: top speed = 0.30 ×
Speed px/s, thrust = 0.18 × Accel px/s², turn = 3 × Maneuver deg/s. Player outfits add ModType 8
(speed, ModVal/100) and ModType 7 (accel, ModVal/10000) before the multipliers. NPCs get
SkillVar × SkillMult (FL-15). Ionization multiplies thrust by `1 − min(I, 0.7)` (WP-11).

#### FL-03 · Strict Play pilot option — merges ui_rules B2 / C1 — **DONE** (Player Info row: UI-13)
Per-pilot flag `0x00596d2f`, set by the new-pilot dialog checkbox (`FUN_00489d70`,
DITL control 4, default **off**), saved at pilot block 2 +0x02 and read back as `== 1`
(0x004cb260). Its consumers:
- not strict: the player and ships whose squad leader is the player get ×1.5 top speed
  (0x004642e0), which also sets the hyperspace arrival speed (FL-13);
- strict: death without a pod deletes the pilot file (0x00489210 → `PilotFile_Delete`
  0x004cd040), skipped when the ship is class index 0x2ff (shïp 895, the pod);
- strict: the escape-pod respawn saves the pilot (0x0044aa70; OS-02), so a pod respawn cannot be
  undone by reloading;
- the Player Info Max Speed row shows speed × 2/3 when not strict (UI-13), cancelling the bonus.
- **There is no hyperjump-arrival save** (§1 correction; UI-01).

#### UI-01 · Save cadence — merges ui_rules B1 — **DONE**
`PilotFile_SaveGame` 0x004c7db0 has five call sites: new game (0x0048a747 /
0x0048a7d2), the spaceport launch tail (0x00456103, which also runs on quit while landed), and
the Strict-Play-only escape-pod respawn (0x0044da30 / 0x0044da53). There is no jump save and no
periodic save. Dying, or quitting in flight, rolls the pilot back to the last launch. The
restore point is the docked stellar; position and heading are not saved (the loader places the
ship at the stellar with a random heading).

#### UI-02 · Ammo and carried fighters persist — ui_rules B4 — **DONE**
Pilot block 1 +0x241a holds mounted counts and +0x261a loaded ammo per bank;
+0xe74e holds carried-fighter classes. Fired ammo and lost fighters stay spent across landing
and reload until bought again; plundered ammo adds to the saved count.

#### UI-03 · Other pilot-file state — ui_rules B8–B10, B14 — **DONE** (AI-owned counters: AI-13, AI-35)
- Shield (+0x10) is written but never read; shield and armor are recomputed at load, so a ship
  always loads at full. Only fuel (+0x12) is restored.
- Persistent counters: per-stellar domination days (block 2 +0x2086), per-system reinforcement
  cooldown (+0x3d90), escort group-order codes (+0x5d90), escort voice modes (block 1 +0xe8ce),
  released/upgrade flags, carried-fighter classes, DatePrefix/DateSuffix (+0x5ede/+0x5eee), the
  intro-seen latch (+0x3086).
- `PilotFile_LoadSave` 0x004cb260 repairs missing plug-in data: zeroes outfits, banks and junk
  whose defs are gone, replaces a TechLevel −9999 ship class with the first defined class,
  repairs a −1 jump destination, and returns −0x2e (autoresume refuses; Open Pilot warns with
  STR# 0x8c #0x34 and continues).

#### FL-04 · Player hyperjump sequence — **DONE**
(decomp `travel.cpp`):
1. **Brake** (0x0044F127 / 0x0044F275): turn to face opposite the velocity, damp 0.99203847 per
   tick (`0x005755f0`), and within `max(turn+1, 20)°` apply 1.0 × thrust backward. Ends when
   both `|trunc(v)| < 2` px/tick.
2. **Spin-up** (0x0044C528 / 0x0044C704): damp 0.98006866 per tick and turn to the map bearing.
   The jump timer must reach ≥ 30 ticks *and* the "Warp up" voice must have stopped. It plays
   `mult` times faster and is cut at `350 / mult` ticks, where mult is `max(scale × 1.3, 0.5)`
   and scale is 0.7 / 1.3 / 1.6 / 1.0 for shïp Flags 0x1 / 0x2 / 0x4 / none. With the stock
   sound that gives 6.41 / 3.45 / 2.80 / 4.49 s.
3. **Tunnel** (0x0044CCAF): progress = `elapsed60 × mult / (350 × 0.01) − 35/mult`. Once it is
   > 0 and the ship is aligned within `max(turn, 30)°`, the position (not the velocity) steps
   `min(progress, 50)` px per tick along the heading.
4. **Fire** once the Warp up voice has stopped (0x0044F3D0 / 0x0044F660); Warp out (snd 130,
   priority 0x32) plays only if no Warp out voice is sounding.
5. **Disabled collapse** (0x0044B037 / 0x0044B120): a disabled player's engaged jump collapses.

`Stellar_GetJumpSequenceDuration60Hz`
(0x0046efb0) is **always 350 ticks**: the preload 0x004b0740 seeds both entries with 350 and only
replaces them when its WAV/AIFF/VOC/Ogg file probe (0x004fc570) recognises the `snd ` 128/129
bytes, which a Mac `snd ` never does. The progress ramp uses 350, and 0x0044f3d0:368-381 cuts
the warp-up voice at `elapsed60 > 350 / multiplier`. The stock snd 128 (134016 frames at
22050 Hz = 364.7 ticks) is therefore always cut, so a plain hull fires 350 / 1.3 ticks ≈ 4.49 s
after spin-up starts. A plug-in's snd 128 changes the timing only when it is shorter than
350 ticks (the jump then fires at its end, but not before the 30-tick timer) and never changes
the ramp. `PlayerHyperjump.cueTicks60` is the constant; `soundTicks60` is the sound's own length.
The Warp up voice is a one-shot at the multiplier's speed (pitch rises with it), priority 32000,
started only when no Warp up voice sounds, stopped at the cut (`GameAudio.startWarpUp` /
`stopWarpUp`).

The original has **no streak pass**: nothing draws lines
from jump progress. The tunnel is only the ship's own position step (`min(progress, 50)` px per
tick, 0x0044d371 / 0x0044f3d0 and the NPC copy in `Ship_HandleShip` 0x00433050) plus the **20
ambient dust sprites** (`NovaEffects_QueuedAmbientStarParticles` 0x0046ebf0 seeds them: count
`trunc(width / 600 * 20)`, random frame, random spot in the viewport, parallax depth
`rand(35) × 0.01`, or 0 with the parallax pref off; `UpdateAmbientStarParticles` 0x0046ee50 shifts
each by the camera delta × depth, 0x00417600; `FUN_0042e590` wraps and draws them, haze level
`trunc(murk × 0.9)` clamped 2..29). Fast camera motion therefore only slides point sprites. The
boom at the fire (0x0044f3d0 / 0x0044d371, the `DrawContext_SetHyperspaceFlashColor` 0x00872384
site) fills the viewport once with the flash colour (white), re-seeds the 20 stars and starts the
arrival. `g_nv_noHyperspaceEffects` (the "Hyperspace Effects" pref, prefs +0x78) zeroes that
colour (a **black** fill, not no fill), skips the tunnel scalar `FLOAT_007354a0` and so the
Mac fade-in/out, and skips the per-frame fade function (0x00467d60 / 0x00467e60 is the Windows
stub). NPCs jumping out are simply deactivated when their 350-tick timer ends; NPCs jumping in
are spawned with a velocity (0x0041c710): neither has a flash, streak or sprite fade. The only
jump-related sprite fade is gate emergence/entry (`Ship_UpdateVisualState` 0x00428340): an
emerging ship (AI state 0x15, timer from 60) is hidden until the timer is <= 16, then its
fog-to-white level falls 32 -> 0 over those 16 ticks; a ship entering a gate (control mode 0x17)
runs level = clamp(32 - 2 × timer, 0, 32) toward white and is deactivated at timer < 1.

#### FL-05 · Travel days and calendar ticks — **DONE** (pod and DatePostInc days: OS-02, MS)
`Stellar_ComputeHyperspaceTravelDays` 0x00465550: 1 day if hull mass ≤ 99, 2 if
100–199, 3 if ≥ 200, plus (player only) Σ count × ModVal of ModType 22 outfits, with the
unsigned-16-bit wrap noted in §1, minimum 1. Arrival runs the daily update that many times,
taking the max over attached escorts. Other ticks:
- landing does **not** tick;
- launch ticks once (0x00455e10);
- an outfit transaction during the visit adds 1 tick, and a ship purchase adds 4 (§1);
- escort sell/upgrade adds `trunc((sold + upgraded)/2)` (0x004229d0): 1 escort = 0 days;
- an escape-pod respawn adds `rand(30) + 15` (0x0044d371, `push 0x1e` at 0x0044d856);
- a mission success or auto-abort adds its DatePostInc (0x00440410 / 0x00447d90);
- gate and wormhole transit add **0** (OS-06); trade, bar, BBS and refuel add 0.

Settled by OQ C2 / A3: one game day is one call of 0x00466cb0, which Ghidra misnames
`ShipClass_RerollShipClassAvailabilityChances` but which is the whole daily tick (date, crön,
deadlines, tribute, disasters, garrison, stock rerolls). Its seven callers are the complete list
of day costs above. The jump count is the max over the player and attached, **non-disabled**
escorts, computed once even for a multi-jump. The outfit and ship flags are cleared on entering
the spaceport and both apply in one visit (5 days), and either one also clears the nav target.
Whether a cancelled outfit buy still sets the outfit flag needs the oracle (Q-EC-12).

Escort payroll is charged per travel day (EC-20).

#### FL-06 · Jump-outfit semantics (ModType 37 fast jump, ModType 32 multi-jump) — **DONE**
Fast jump (`Ship_CheckSpecialLoadoutCapability` 0x0046D080: class Flags2 0x0020
or ModType 37) only skips the brake stop-gate and the 0.98 spin-up damp. The cue-timed spin-up
still runs.

Depth = `max(1, 1 + Σ ModVal)` over owned ModType-32
defs, once per def (OS-09); NPCs use DefaultItems (OS-01). It applies only in the jump-fire
block (0x0044f3d0) when the route head is the system being jumped to. The hop loop advances
along the plotted route `depth − 1 = Σ ModVal` systems **in total** (at least 1, clamped to the
route length), so ModVal 1 is an ordinary jump and ModVal 2 covers two route systems, firing
each intermediate system's region events; only the final system becomes discovered (level 1).
Fuel is debited **once** (−100), and travel days are computed **once** (FL-05). The ship heads
for the armed first hop. Latent original bug: if the route head stops resolving mid-loop, the
current system is stored as −1.

#### FL-07 · Fuel regeneration — **DONE**
0x00463b30 (exe-verified): `+1/FuelRegen` per tick when FuelRegen > 0 and (NPC
or hull Flags 0x0008); each ModType-18 outfit adds `count/ModVal` per tick. A negative ModVal
drains fuel ("fuel sucking").

NPCs add DefaultItems ModType-18 scoops (OS-01).

#### FL-08 · Afterburner — **DONE**
(decomp `spaceflight_movement.cpp`, 0x00451630 tail):
- Engages when held, ModType 15 is owned, the maneuver timer ≤ 0, and `0 < burn ≤ fuel`.
- Burn = the **last** owned afterburner's ModVal / 30 per tick, not multiplied by count
  (0x0046E060).
- The normal clamp widens to 1.8 × max (`0x00575610`) unless in a gravity pull.
- Each **raw call** adds thrust × 2.75 (`0x00575648`) per axis inside the 1.8× projection,
  otherwise it damps the axis ×0.99. This runs **without** the thrust key.
- After release, each axis cap decays by thrust × 0.4 per call (`0x00575680`).
- Frame-rate dependence is a known original bug; reproduce it at 47.6 calls/s via FL-01.

#### FL-09 · Reverse key — **DONE**
`PlayerTick_ReverseCommand` 0x0044FFF0: a non-inertialess ship turns to
`bearing(velocity) + 180°` one rounded turn step per tick, with no thrust and no damping, when
`|vx| ≥ 0.05 || |vy| ≥ 0.05`. An inertialess ship's scalar speed decays by thrust × ticks.

In 0x0044aa70 face-target runs first, then reverse, which
overwrites the desired heading whenever either velocity component exceeds 0.05; below that the
face-target heading drives the turn. Turn keys are ignored while either auto-turn is armed.
The auto-turn step is `trunc(turnDeg)` per tick (FL-10), with a 30° fallback.

#### FL-10 · Player turn-rate quantization — **DONE**
`Ship_ComputeShipMaxTurnRateDeg` 0x00463e70 returns an
unrounded float: Maneuver × 0.1, plus Σ ModType-9 `count × ModVal × 0.01`, floored to 1.0 when
the base is ≥ 1 and the sum < 1, × 0.333 when velocity-matched, × (1 − min(I, 0.7)) when
ionized, clamped ≥ 0. The player tick converts it with the compiler's FIST-and-correct idiom
(0x0044c8d7), which is **truncation**: Maneuver 25 → 2°/tick, 29 → 2. NPCs step the unrounded
rate × frame scale and snap when within one step. The decomp's `round` is wrong.

#### FL-11 · Inertialess flight; AI formations — **DONE**
Thrust adds `thrust × ticks` to scalar speed, clamped. There is **no idle decay**.
Velocity steps toward `heading × speed` by at most `thrust × 4.0 × ticks` per axis
(`Ship_SteerVelocityTowardShipHeading` 0x0043B020). NPCs are inertialess only with class Flags2
0x40 (not in control mode 0x0c).

#### FL-12 · Landing approach — **DONE**
0x00457580 (arrival gate) and 0x00459950 (clearance):
- The envelope is a square `|dx|, |dy| < R` with `R = round(spinFrameWidth × 1.75)` (75 with
  no sprite).
- Speed must be `|vx|, |vy| ≤ 0.75` px/tick (22.5 px/s per axis) with the maneuver timer ≤ 0.
- The stellar must first have been approached within ±250 px per axis, which arms the "Cleared
  to land" timer (0x2ee) and its cue. The selection expires at 0x7ff.
- Cloaked ships are refused (STR# 0x7d2 #0x49).

#### FL-13 · Player hyperspace arrival — **DONE**
`FireJump` (decomp `travel.cpp`): position = 1350 px from the system origin (0,0)
along `jumpBearing + 180°`, no shield/armor refill. **Settled (OQ A4):** velocity is zeroed,
then a polar velocity of `Ship_ComputeShipEffectiveMaxSpeed(player)` is added along
`trunc(heading)` (asm 0x0044f5e7–0x0044f660), so it **includes** the non-strict ×1.5 and
ModType-8 bonuses. An inertialess ship sets its scalar speed to that value instead. The decomp
omits the ×1.5.

#### FL-14 · No-jump zone — **DONE**
`Stellar_ComputeTravelRangeSq` 0x00465610 and 0x0044C18A: refused while
`x² + y² ≤ (1000 + Σ ModType-23 ModVal × count)²` measured from **(0,0)**, but only if the
system has at least one nav stellar with `(availability & 0x3000) == 0`. Fast jump does not
bypass it. The disabled player cannot engage (FL-04).

#### FL-15 · Skill variance, SkillMult, velocity-match and përs multipliers — **DONE**
At spawn, `scale = (rand(2p+1) + 100 − p) × 0.01` with p = SkillVar (clamped
1..50). It applies to **max speed and thrust, not turn**, followed by gövt SkillMult (LD-01) on
both (0x004640a0 / 0x004642e0; spawn 0x0046b870). The allocator draws variance from **class 0**
for fleet members, përs, defense ships and hired escorts. Only random dudes and mission ships
use their own class. A velocity-matched NPC gets thrust and top speed ×0.333 (§1). **Dropped (OQ A10):** përs slot 0x3ff's ×2 speed and thrust and +1 turn belong to the shareware
License Enforcer (`Registration_SpawnLicenseEnforcer` 0x0046ac50), which a registered copy
never spawns.

#### FL-16 · Asteroid field — **DONE**
0x004216b0 / 0x00421830 / 0x00421e60 / 0x00436910:
- A 16-slot pool; `min(count, 16)` rocks scattered around the **player's viewport**.
- Drift `(rand(400) − 200) × 0.01` px/tick per axis.
- Spin `(rand(41) + 80) × 0.01 × spinRate` with a random sign.
- Rocks leaving the window recycle to the far side, so the field travels with the player.
- Destruction (0x00462550): fragments `rand(frag) + floor(frag/2)`; frag = 1 gives 0, a quirk
  to keep.
- Yield `trunc((rand(101) + 50) × qty × 0.01)` **freeflight resource boxes** that must be
  scooped (0x0041f800 / 0x0041fb50 / 0x0042c1b0).
- `Asteroid_SpawnRecord` 0x00421e60 (röid record → yield and spawn parameters) is only 40 %
  ported in the decomp; read it in Ghidra before porting the yield side. The scooping side is
  OS-11.

#### FL-17 · Disabled drift damping — **DONE**
0x00433050: a disabled NPC's velocity × 0.995 per raw call (≈ 0.788/s).

#### FL-18 · Speed-cap shape — **DONE**
Thrust clamps each axis to its polar projection of max (0x0043B4E0); the final cap
is a per-axis box (0x0044D05B), so turning under thrust can leave net speed slightly above max.

#### FL-19 · Stellar gravity and crash immunity — merges outfits_special O12 — **DONE**
0x0043adb0 / 0x0046e2f0: `accel = gravity × ticks / max(d², 1)` toward each
stellar with gravity, for all 64 ships. A gravity pull disables the afterburner's 1.8×
widening. Immunity (`Stellar_ShipHasGravityShielding` 0x0046e120): shïp **Flags3 0x0020**, any
inertialess hull, or (player only) ModType 41. Crash immunity
(`Stellar_ShipImmuneToStellarCrash` 0x0046e210): Flags3 0x0020, or (player only) ModType 42.
No code reads Flags3 0x0010 ("ignores gravity" in the Bible): an original quirk to keep.

Re-read: The first pass listed the player's exemption as "ModType 38 or 41";
outfits_special reads 0x0046e120 as Flags3 0x20 / inertialess / ModType 41 only. Re-read
0x0046e120 before porting (Q-FL-14).

#### FL-20 · Launch placement and refill — **DONE**
`Stellar_RunDockAndLaunchSequence` 0x00455e10: velocity zeroed, position = the
stellar centre, heading = rand(360)°, shields and armor refilled free (see EC-06).

#### FL-21 · World wrap — **DONE**
`Ship_RecenterSpaceObjectsForWorldWrap` 0x0045BAA0: when the player passes
|x| or |y| > 15000 from the origin, the player and every ship, shot and effect within 15000 px
of the player shift by ∓25000 on that axis. Stellars stay put.

#### FL-22 · RNG algorithm and draw shape — **DONE**
One generator, `NovaRandom_Range` 0x004683b0,
the Mac Toolbox `Random()`: Park–Miller MINSTD, `seed = seed × 16807 mod (2^31 − 1)` on the u32
seed at 0x007ccdd8. The output uses only the low 16 bits: `u = seed & 0xFFFF`, with 0x8000
mapped to 0 (the stored seed is unchanged), and `Range(n) = (n × u) >> 16`, giving `[0, n)` with
0 very slightly over-weighted. `Range(0)` reseeds from the clock and the 60 Hz tick and returns
**garbage** (the caller's EBP); `NovaRandom_Reseed` 0x004ab970 is `Range(0)`, called once at
startup. There is no CRT `rand`. Any formula whose range truncates to 0 hits the reseed path,
so dynamic-range call sites (bribes, plunder) must be checked for their `max(1, …)` guards.
The decomp substitutes mt19937, so its sequences are not faithful.

#### FL-23 · Jump-engage and player-tick fragments — from the coverage map — **DONE**
The player-ship core (`Ship_HandlePlayerShipCore` 0x0044aa70, 47 % ported) and
its untagged fragments 0x0044bf50 / 0x0044ead0 / 0x0044c2e0 / 0x0044eed5 / 0x0044df50 hold:
- jump engage: a countdown at ship +0x50, and an escort taunt (STR# 2002 #160–163) when an
  escort's shïp lacks the hyperdrive flag 0x10 at class +0x9ea;
- the "cannot jump" overlays #30 / #31 / #36 / #42, cleared automatically once a jump becomes
  legal (UI-11);
- the arrival vector derived from the sÿst link geometry (FL-13);
- the tribble/perishable tick every 250 frames (EC-24).
`Ship_RunSpaceflightMode` 0x00489210 is only 12 % ported and
`PlayerTick_MouseTargetAndControlCommands` 0x0044e019 27 %.

#### OS-06 · Hypergate and wormhole transit — **DONE** (implemented 2026-10-13, built and tested 2026-10-14)
`Stellar_EnterHypergate` 0x00456480 clears player +0x6a and +0x6c, takes the first
hyperlink whose visible system equals the map pick, and emerges at the destination gate.
Heading is stellar +0x28, or `NovaRandom_Range(360)` when that angle is outside 0–359. Speed is
effective top speed times the float at 0x00575598 (both ports treat it as 0.5). No daily tick
runs on this branch (Q-OS-02, read in 0x00457580). `Stellar_EnterWormhole` 0x00456ca0 uses the
same emerge heading and speed and also adds no day.
- Linked: `FUN_0046ebb0` counts the eight HyperLink slots whose stellar id is in 0…2047. The
  count of those slots whose destination system resolves visible must be at least one, or
  travel fails with STR# 2002. Otherwise `NovaRandom_Range(8)` walks the raw slots until the
  chosen slot's destination stellar raw system field (+0x14) is not −1. A hidden system can be
  chosen, a duplicated slot weighs more, and the far stellar need not be a gate.
- Link-less: first count other available (byte +0x44) Flags2 0x2000 wormholes in a different
  system whose `FUN_0046ebb0` returns 0 and whose system resolves visible. Zero fails. Then one
  `NovaRandom_Range(0x800)` among available wormholes in other systems, linked or not. That hole
  is used only when it is itself link-less and its system is visible. Otherwise the ship stays put.

Re-read: `NovaGame.wormholeExitCandidates` and
`beginWormholeTransport` (the Apple container and the Godot `NovaWorld` path) do not match
`Stellar_EnterWormhole` 0x00456ca0. Hypergate arrival routing and the zero-day cost still match.

#### OS-11 · Mining scoop and resource boxes — **DONE**
Destroyed asteroids drop freeflight debris objects (FL-16). A ship with the scoop
latch (the player with ModType 31 and free cargo, or an NPC in AI state 0x11) collects **1 ton
per object** by pixel overlap (0x004374f0, 0x0046cb90); debris can also be junk (1000–1127).
The latch clears when cargo + junk ≥ fleet capacity. Hull Flags3 0x0002 only drives the AI miner
(AI-31), **not** the player scoop.

## Batch 2 — weapons, damage, disable, combat rating

#### WP-01 · Beams damage every tick of their lifetime — **DONE**
`Shot_UpdateBeamHitQueue` 0x0042f270: each queued beam record lives `Count`
ticks and applies mass + energy damage on every tick it stays in contact, plus `15 − Falloff`
extra ticks when Decay > 0. Beams re-queue every Reload, so Count > Reload stacks (the known
"auto machine-gun" bug).

Beam life is −1 per raw call (also on reduced x2-mode passes), and damage
is the full Mass/Energy per call, so a Count-N beam lasts N × 21 ms and its DPS is dmg × 47.62.

#### WP-02 · Disable is derived from armor, not latched — **DONE**
`Ship_IsShipDisabled` 0x004687b0 (exe-verified) evaluates
`armor × 100 < maxArmor × 33.333` (10.0 with hull Flags 0x10) every frame. A ship is also
disabled if its government has Flags 0x0800, or if it is an un-boarded rescue mission ship.
Destruction is `armor ≤ 0`. Armor just subtracts, so one hit can go straight from healthy to
destroyed. A disabled hulk keeps its real armor (up to 33 %).

A shot carries a non-lethal flag when wëap Flags2 0x1000
is set; or the shooter (an NPC) is locked on that target in AI state 0x0D, or state 4 with
control 0x0F (`Ship_IsShipLockedOnTarget` 0x004124f0; beams also need `param_6 ≠ 1`); or, for
projectiles, the shooter is in state 0x0D at all. `Ship_ApplyDamageToShip` also flags direct
hits when the attacker or its squad leader is in state 0x0D and targets this ship. Non-lethal
armor damage that would reach ≤ 0 sets armor to 1.0 instead (unless already ≤ 0).

#### WP-03 · The player can be disabled — **DONE**
On the transition (decomp `collision.cpp`), the game shows the "disabled" overlay
(STR# 0x7d2 #0x11f), arms a 300-tick recently-hit timer, and quick-fails missions with Flags
0x0004. While disabled, the player has no input except face-target turning, restricted-velocity
damping, and no shield/armor regen. Jump engage is refused and an engaged jump collapses
(0x0044B037). Pirates can board (AI-29).

#### WP-04 · Combat rating ×0.2, escort kills, exclusions — dedupes weapons #4 and economy D3 — **DONE**
`Frame_AddCombatRatingPoints` 0x0046f1e0 (exe-verified): `strength < 5` → +1;
else `rating = trunc(rating + strength × 0.2)`; at ≥ 10,000,000 the rating is set to
10,000,000. It is credited when the player **or a direct player escort** kills. Defense-fleet
ships, the Shareware-Enforcer përs (0x3ff) and derelict-government ships are excluded. Rank
thresholds 100 / 200 / … / 25600 already match.

#### WP-05 · Homing (mode 1) missiles — **DONE**
`Shot_UpdateShotGuidance` 0x00431530:
- Pure pursuit with bearing straight to the target, no lead.
- Turning starts only after shot age > 15 ticks.
- Turn = GuidedTurn × 0.1 deg/tick, and it holds rather than overshooting.
- It hits **only its recorded target** unless Flags2 0x0008
  (`Weapon_CanWeaponHitTarget` 0x00426ef0).
- If the target dies, the shot latches inert state 998.

Re-read: turning starts once the shot is older than `15 × frame scale` normalized ticks — 15 *raw calls*, ≈ 9.45 ticks (0.315 s) — not 15 ticks.

#### WP-06 · Blast-radius splash — **DONE**
0x00437780 (exe-verified; see §1): per-axis square, full raw damage and impact,
no government gate, NPC owner immune, player owner immune only with wëap Flags 0x0100. Splash
ionization is attenuated `points × (1 − d²/r²)` (0x0046f3f0).

#### WP-07 · Expiry blast needs wëap Flags 0x8000 — **DONE**
On expiry (`Shot_HandleShot` 0x00435830 arm), area damage runs only with Flags
0x8000, BlastRadius > 0 and no Flags2 0x0400; otherwise only the impact effect plays.

#### WP-08 · Submunitions — **DONE**
`Shot_SpawnLinkedShotsOnImpact` 0x00420d30 runs on a proximity-pass hit (the
direct sprite-contact pass passes "no linked shots"), and on expiry unless Flags2 0x0020. Mode 6
children inherit the parent's velocity; others start polar from rest. SubTheta < 0 fans the
children deterministically.

#### WP-09 · Jamming — **DONE**
0x00431530 and `Ship_GetShipJammingScore` 0x00464810. At launch each channel rolls
`lock[ch] = rand(JamVuln + 1)`. Each frame, if `jamScore[ch] > 100 − lock[ch]`, the turn rate is
0 (negated with Seeker 0x0010) and the target is kept. Seeker 0x8000 retargets the owner at
1/500 per raw call. The jam score is the class's **InherentGovt** InhJam plus jammer outfits
(the player's counted once per owned def, OS-09; an NPC's from its DefaultItems, OS-01),
halved for government Flags 0x80, clamped 0..100, and 0 when disabled. Jamming starts once the
shot's normalized age exceeds 15 × scale. A separate cloak-rules loss of lock retargets at
1/1000 per raw call (OQ B5).

#### WP-10 · Seeker 0x0008 interference, 0x0002 asteroid decoy — **DONE**
0x0008: at launch, `rand(100/frameScale) + 1 ≤ sÿst.Interference` latches state
999, a weave alternating ±GuidedTurn on a 300-call phase. 0x0002: on a 1/10 roll per raw call, an
asteroid within 200 px per axis and 16° steals the lock.

Re-read: the launch roll is `rand(trunc(100 / scale)) + 1 ≤ Interference` with the scale ≈ 0.63, i.e.

#### WP-11 · Graded ionization — **DONE**
Intensity `I = min(0.7, ionPoints / capacity)` (`Ship_GetIonizationIntensity`
0x0046c160; the 0.7 clamp is exe-verified in 0x004640a0).
- Thrust × (1 − I). Turning × (1 − I) only while not thrusting.
- Velocity damps toward (1 − I) × max at 0.025/tick.
- Points accumulate uncapped.
- Weapon Seeker 0x20 pins only at I ≥ 1.
- Decay = Deionize × 0.01 per tick (LD-01).

#### WP-12 · Negative shields; shield-piercing — **DONE**
0x004192d0 `Ship_ApplyDamageToShip`: `shield −= energy`. If `shield ≤ 0`,
`armor −= mass` and the shield floors at −10 % of max. With wëap Flags 0x0020 only armor damage
applies, with no shield flash.

#### WP-13 · Death hull blast and DeathDelay — **DONE**
`Ship_UpdateVisualState` 0x00428340: hulls ≥ 100 t blast
`radius = mass × 0.075 + 50` and `damage = mass × 0.0375 + 25` (to both shields and armor,
armor-only forced) across the square radius. DeathDelay frames drive the timer, ×3 for the
player.

Re-read: the blast is called with the non-lethal and "keep above the disable line" arms (param_9/param_10) and impact 750, not armor-only: it can neither kill nor disable (a ship pushed past the line is left at `max × 0.3333 + 1`).

#### WP-14 · Point defense — **DONE**
`Weapon_SelectTurretTargetWithinArc` 0x0043a310:
- Only the first ready mode-9/10 bank fires, once per call (known bug).
- Reach is range × 1.5 for mode 9 and BeamLength for mode 10; blind spots apply.
- Targets are mode-1 shots that are neither jammed nor decoyed, lack Flags 0x0080, and target
  this ship or its squad leader. With no such shot, a ship whose class has Flags2 0x0008 may be
  targeted.
- Mode 9 fires a real lead-aimed projectile. A mode-10 beam subtracts `mass + ceil(energy/2)`
  per tick from the shot's Durability.
- Cooldown `+= reload / mounted`.
- **Mode-9 projectiles (settled, OQ B1).** They live in their own sprite pool and collide only
  with Guidance-1 shots (and asteroids) through a bounding-rectangle callback (0x00438630).
  There is **no friend/foe check**, so a PD round destroys friendly missiles too. Each contact
  consumes the PD round; if the missile's durability is > 0 it loses `MassDmg +
  trunc(EnergyDmg/2)`, otherwise it dies (impact effect 0 at the PD round). A missile of
  Durability D therefore needs `ceil(D/dmg) + 1` contacts. PD rounds never hit ships by
  contact, only through a ProxRadius > 0 blast. The beam path uses the same truncating
  `trunc(EnergyDmg/2)` (×2 in x2 mode); the decomp rounds half up, which is wrong.

#### WP-15 · Quadrant turrets (modes 7/8) — **DONE**
The arc is < 46° from the nose (7) or tail (8).
- Player (0x00455150): mode 7 out of arc or without a target dumb-fires; mode 8 holds fire.
- NPC (0x00414550): out of arc both hold; without a target, 7 dumb-fires and 8 holds.
- NPC fire also needs `|dx|, |dy| < range + 32`.

#### WP-16 · Knockback and recoil — **DONE**
Impact pushes `impact / massTons` along the impact→target bearing, clamped per
axis to the class base speed and then to effective max. It is skipped for capability 0x400 hulls
and in hyperspace; a negative (tractor) impulse is zeroed within 50 px (0x0043b4e0). Recoil is
`kickback / mass` toward the hull's rear once per volley; the player only for > 0, NPCs for any
value except −1.

#### WP-17 · Projectile collision geometry — **DONE**
`Sprite_TestPixelMaskOverlap` 0x00475c80 tests opaque pixels of the shot frame
against the ship frame. It falls back to a strict `<` bounding circle summing both half-widths
when the frame is ≤ 0x20 wide or scaled ≥ 2.0 (0x00475be0). Proximity is
`trunc(ProxRadius + 0.333 × shipFrameWidth)`.

#### WP-18 · Asteroid damage — **DONE**
`integrity −= energyDamage` (× 10 with Flags2 0x8000); mass damage is ignored;
destroyed at `< 0`. A surviving rock is nudged by `impact / def.mass`, clamped ±2 px/frame.

#### WP-19 · Shot lifetime and launch velocity — **DONE**
`Shot_SpawnShotFromWeapon` 0x0041fd30: life = raw Count ticks; velocity = owner
velocity + polar(heading, speed) for every mode except 5/6.
- Player mode-5 bombs keep 0.8 × owner velocity and weathervane 1° per call.
- Player mode-6 rockets blend `v = (v × 95 + polar × 5) × 0.01` per raw call.
- NPC 5/6 shots get the full polar add.

#### WP-20 · Burst preload, reload floor, exclusive banks, burst ammo — **DONE**
`Weapon_InitShipWeaponBursts` 0x00413810 starts banks with BurstCount at
`cooldown = BurstReload`; this re-runs when a cloaked ship is attacked. Reload has no floor.
Exclusive (Flags3 0x20) raises the other banks to `cooldown + 2` ticks. The Flags3 0x0001 cost
is paid every BurstCount volleys.

#### WP-21 · Inaccuracy — **DONE**
Integer spread `rand(2s) − s`, applied before velocity except for mode 5 (after
velocity, sprite only). Beams redraw every tick except mode 10. Negative Inaccuracy is
"parallel launch": hull heading ± |s| **degrees** by muzzle side (class exit table +0xa42), no
random spread. **Settled (OQ B4):** there is no radians/degrees mix; ship heading is stored in
degrees, and the quirk is the decomp's own port bug. Do not copy it.

#### WP-22 · Stellar defense batteries — **DONE**
`Stellar_TickStellarDefenseBatteries` 0x0042d890 targets the nearest hostile in
range that is not cloaked past the threshold. It skips disabled hulls only for disable-only or
zero-mass weapons. The shot is ownerless, from the stellar centre, with zero velocity, and hits
only the target or its defense ships. Lead is one-step `t = dist/speed`
(`Shot_AimStellarBatteryShot` 0x0043ba30). A planet-type shot against a stellar uses the pixel
mask and destroys at strength < 0.

#### WP-23 · Turret blind spots and aim lead — **DONE**
`Weapon_IsTargetBearingInTurretBlindSpot` 0x0046b360: front < 46°, sides < 136°,
rear otherwise, forced on by shïp capability bits 0x1000/0x2000/0x4000. Lead is single-step
with relative velocity (`Ship_AimWeaponPredictive` 0x0043b740).

#### WP-24 · Hit particles — **DONE**
`Weapon_SpawnWeaponImpactParticleBurst` 0x004274d0: `count` one-pixel particles at
the **shot** position, speed HitPartVel × 0.01 px per call ± 20 % (beams ± 25 %), life
`[HitPartLife, round(HitPartLife × 1.25)]` calls.

#### WP-25 · Smaller weapon items — **DONE**


#### WP-26 · Turret tracking roll (modes 4 and 9) — settles Q-WP-02 — **DONE**
At spawn (0x0041fd30), a shot from a ship slot whose raw Guidance is 4
or 9 stores `roll = Rand(shooterRating) + 1` (`Rand(100) + 1` when the rating is < 1); every
other weapon stores −1. At hit (`Weapon_CanWeaponHitTarget` 0x00426ef0, used by sprite contact,
proximity detonation and nearest-target search), the shot **passes through** when
`targetRating < roll` and the target is not disabled. Rating comes from the class category:
shïp EscortType 0..3 if set, else inferred (InherentAI < 3 → freighter; mass < 50 fighter,
< 200 medium, else warship); fighter 80, medium 90, warship and freighter 100. Warship →
fighter misses 20 %, warship → medium 10 %, medium → fighter 11.1 %, nothing misses a warship
or freighter.

#### WP-27 · Secondary-weapon selection — from the coverage map — **DONE**
A player-tick fragment of 0x0044aa70 cycles the secondary selection over the
bank list, accepting banks whose wëap Flags has 0x0002 (secondary) and whose guidance is < 9 or
== 99, with a latch at 0x007cab42; per-bank cooldowns decay at ship +0xf8. "S" clears the
selection (UI-15).

#### OS-02 · Escape pods, eject and respawn — merges outfits_special O2 and ui_rules B3 — **DONE**
- **Eject** needs an owned ModType-11 outfit, or an ejectable bay (mode-99 bay whose carried
  class has shïp Flags 0x8000). Manual eject (Alt+X) works while disabled or destroyed.
  Destroyed: automatic only with a ModType-20 auto-eject outfit, once the death timer is
  ≤ DeathDelay × 0.5 or ≤ 30 ticks. The old hull stays as a derelict wreck and hostiles
  retarget it. The player flies the pod (shïp 895, class index 0x2ff, base shield/armor) for 350
  ticks, or the bay fighter at rand(50..79) % of base shield, armor and fuel (0x00451024).
- **Respawn** (`PlayerTick_TimedActionTransition` 0x0044d490 / 0x0044d570,
  `Ship_ResetPlayerShipState` 0x004b3350): abort **every** active mission; reset to class 0
  (shïp 128, ignoring chär; Q-UI-02) with its stock weapons and DefaultItems and run its
  OnPurchase; keep persistent outfits (Flags 0x0004), clear the rest with cargo and junk; move
  to `Stellar_FindValidRespawnStellar` 0x00467710 (DFS over visible, discovered neighbour
  systems for an available, travel-usable shipyard stellar passing MinStatus; never the death
  system; else system 0); run `rand(30) + 15` daily ticks; rename the ship "<class name> dddd"
  (digits 1–9); **reset every system's reputation to its government's InitialRec**
  (0x004b4220); refill armor with the max-*shield* value (original bug, 0x0044d83f); stay in
  flight and show dësc 13999; save only under Strict Play (FL-03).
- shïp PodCount (+0x4c) is cosmetic: the number of pod/debris puffs during an NPC's death.
  përs with Flags 0x0002 emit a pod unless the government has Flags 0x0100 (AI-20).

#### OS-03 · Carried fighters — **DONE**
Bay contents are the bank's loaded-ammo count (persisted, UI-02). A launched
fighter is behavior 5 (×1.333 max shield/armor and shield regen, AI-41). Launch
(`Ship_LaunchShipFromCarrierBay` 0x0040d9a0) needs an in-system target for an NPC carrier;
the player's trigger (`Weapon_FirePlayerWeaponBank` 0x00455150) spawns with none; cooldown is
`Reload / mounted` (mounted, not loaded: a quirk); the fighter starts at the carrier centre,
heading ± Inaccuracy, velocity `Speed/100` clamped to its max. Fighters return (state 5) when
the carrier stands down (0x00410d10), on escort command 3, or when the carrier jumps. Docking
(`Ship_RecoverCarriedShipToBay` 0x00415ea0) happens within 75 px per axis: ammo + 1, and an
empty bay's cooldown re-arms to Reload. On a player jump, deployed fighters whose class fuel is
< 100 are lost ("N fighter(s) abandoned", UI-11) and not refilled. Bay capacity is
`MaxAmmo × mounted` (0x004694a0).

#### OS-04 · Cloaking engine — **DONE**
- Fade progress 0..32 at 0.75 per tick (≈ 1.42 s), or 1.5 when the **hull** has Flags2 0x0001;
  the device's ModVal 0x0001 is never read (quirk; 0x00428340).
- "Cloaked" (no fire, no targeting, off radar) once progress > 24 while entering, until < 8
  while clearing, > 16 otherwise (`Ship_IsShipCloakVisibilityThresholdActive` 0x0046c7a0).
- Upkeep: drain = nibble × 1/30 per tick, first matching device only (0x00464db0 / 0x00465090);
  the player's shields are re-zeroed **every tick** with flag 0x0004 (NPCs only on activation);
  shield drain applies only while shields ≥ the rate, leaving the last 1–8 points (quirk).
- `Ship_CanMaintainCloakState` 0x00467e80: disabled drops the cloak; the cloak always needs
  fuel > 0 even for no-fuel devices, and the shield gate never fires (it reads the ModType word,
  not ModVal): both quirks. The player cannot hold a cloak during spin-up unless Flags2 0x0400.
- Damage decloaks only when the fade is complete or entering. Attacked NPCs with Flags2 0x4000
  re-cloak and reset bursts (WP-20, AI-27).
- Cloaked ships are engageable within 200 px per axis by ships with scanner bit 0x0002, and by
  the cloaker's own escorts (0x00464a90). Landing while cloaked is refused (FL-12).

#### OS-07 · Repair system (ModType 49) — **DONE**
`Frame_ShouldTriggerAutoRepairTick` 0x0046e540: player and NPC (via
DefaultItems), while disabled and after the 300-tick post-disable window, roll 1/500 per 30 Hz
tick (≈ 16.7 s mean); success sets armor to `maxArmor/3 + 1` (`/10 + 1` with hull Flags 0x10),
just above the disable line. The player gets the "repair systems engaged" overlay and sound
(STR# 2002 #287/#288). Surrender conversion piggybacks on the same roll.

Re-read: the overlay is STR# 2002 #37 (0x25); #287 is the disabled overlay and #288 "ship destroyed".

#### OS-12 · Untargetable ships — **DONE**
shïp Flags2 0x0004 ships cannot be targeted, cycled or auto-picked unless the
player has scanner bit 0x0004 (0x0046c930; decomp `targeting.cpp`, `ship_ai_weapons.cpp`).
NPC AI applies the same rule.

## Batch 3 — legal model, NPC fire control, hostility, spawning

#### EC-02 · Legal record is per system, with relation-laddered flood propagation — moved from Batch 4 — **DONE**
One signed int16 `system_reputation[system]` (±32000), with no per-government
record. `Government_ProcessFactionCombatEvent` 0x00466fc0 feeds
`Government_PropagateFactionCombatInfluenceToNearbySystems` 0x00467140. For each system the
delta comes from the event government's penalty table (`GovtDef + 0x48 + event × 2`), laddered
by the event faction's relation to *that system's* government:
- same → full;
- system independent → × 0.25 (−× 0.5 if the faction is xenophobic);
- faction independent → the system government's penalty × 0.5, signed by its flags;
- not allied → −penalty(sysgov) × 0.5;
- allied → full.

Then `rep = trunc(rep − delta)`, clamped to ±32000, applied to every system in the alias chain
(system +0xba/+0xb8). It recurses into all 16 links at × 0.65, visiting each system once, until
|delta| < 1. There is no fixed radius. Crimes also revoke non-permanent allied ranks (EC-10).
Mission CompReward, by contrast, is galaxy-wide with no decay (MS-10).

Re-read: Ghidra's call names in the relation block look swapped, so which
relation receives the + and which the − half-penalty is medium confidence. Pin it with the
oracle on a 3-government fixture before porting (Q-EC-13).

#### AI-02 · NPCs fire one AI-selected bank — dedupes weapons #6 and AI A2 — **DONE**
`Weapon_FireShipWeapons` 0x00414550 serves only `active_weapon_bank_slot`, chosen
by the selectors:
- direct fire (0x0040d470): the in-range bank with the highest EnergyDmg, else the highest
  MassDmg;
- guided (0x0040d220): the first mode-1 bank that can track with `dist² × 0.95 ≤ range²`;
- unguided and general fallbacks (0x0040d7e0 / 0x0040d910);
- turrets fire through `Weapon_FireTurretAtTarget` 0x0040ce00.

The firing envelope is `range + 32` per axis.

#### AI-03 · Rating-based NPC fire slowdown — dedupes weapons #5 and AI A3 — **DONE**
0x00414550 (exe-verified): when the target is the player, the cooldown is × 1.75 /
1.5 / 1.25 / 1.1 while rating < 200 / 800 / 1600 / 3200 (class-0 Strength 2 × 100/400/800/1600).
This is the original's new-pilot difficulty ramp.

#### AI-04 · Armed warships finish off disabled targets — **DONE**
0x00402e50 / 0x00403de0 (exe-verified): the target is dropped only if it is
inactive, destroyed, or disabled **and** the attacker has no lethal weapon
(`Weapon_HasAnyFireableNonSecondaryWeapon` 0x00415c10: MassDmg > 0 and not wëap Flags2 0x1000).
Acquisition admits disabled candidates when armed (0x0040eea0).

#### AI-05 · Player-hostility ladder — dedupes AI A7 and economy D14 — **DONE**
`Ship_AcquirePrimaryTargetForShip` 0x0040e020, using the player's **current
system** reputation `rep` and the ship government's CrimeTol:
- same as the system government: `rep + CrimeTol < 0` (strict);
- unowned system: only nosy (Flags 0x0002) and `rep + 2·CrimeTol < 0`;
- hostile to the system owner: `CrimeTol < rep` (known bug #132: a good record makes the
  owner's enemies attack);
- neutral: nosy only, with 2 × CrimeTol;
- allied: `rep < −1.5·CrimeTol`.

Further rules:
- Flags 0x0040 blocks all of the above.
- A 1-in-50 roll flags the player if the player hull's inherent government is hostile.
- Xenophobes (0x0001) flag the player unless they are in their own system with rep ≥ 1.
- Rank no-auto-attack and the IFF scrambler clear the flag.
- Acquisition box is `cadence × 600` px per axis (AI-21).
- Every candidate passes the MaxOdds filter (AI-08).

#### AI-06 · Provocation propagation; piracy police — **DONE**
When the player's shot hits its intended target (collision.cpp `suppress_retarget`
path), `Government_PropagateHostilityFromAttack` sets every active behavior-3/4 ship not already
in state 4 to attack the player. There is no distance gate; the whole 64-slot pool is scanned.
- Eligible responders are same-government or allied with the victim, or of a Flags-0x0002
  government, subject to the relation and rank exclusions.
- Victim Flags 0x0020 or 0x0800 suppresses propagation.
- A xenophobic victim gets same-government responders only.
- The victim adds the damage to its own and its squad leader's hostility.

NPC-vs-NPC intervention happens only through the ally-support scan in acquisition (0x0040e3c0):
allied, with `targetStrength ≤ ownStrength × MaxOdds`.

#### AI-07 · Grudge latch — **DONE**
Any player hit on a përs with Flags 0x0001 sets its grudge; acquisition forces
hostility only when `(flags & 1) && grudge`.

#### AI-08 · MaxOdds and perceived strength — **DONE**
`Ship_ComputePerceivedCombatStrength` 0x00411800 computes `Strength ×
clamp(shield/max, 0.25, 1)`, plus each allied/squad supporter's term, doubled if that supporter
is threatened. A candidate is rejected when `candidate > own × MaxOdds`.
`Ship_UpdateShipCombatOddsScore` 0x004133f0 counts the player's Strength ×
`clamp(rating / (2 × 0x1900), 1, 2)`.

#### AI-09 · Ambient population — **DONE**
`System_TickNpcSpawnMaintenance` 0x0041d6e0 runs each raw call. It counts every
active ship not attached to the player (fleets and hulks included). While the count is below
`AvgShips`, it tries the pinned-fleet roll (AI-10), otherwise
`Dude_SpawnRandomDudeShipInSystem` 0x0041c710. The initial fill makes exactly `AvgShips`
attempts. The cap is 64 slots minus an 8-slot reserve. Dude spawns with fuel capacity < 1 are
discarded. Unavailable hulls are excluded from the weights before rolling, and positive weights
are rescaled to 100.

Re-read: The dude attempt runs only when `Rand(500)` is 0,
or is 1 and the pinned-fleet roll fails; any other draw does nothing. So the system makes an
attempt every ~250 raw calls (about 5 s) and, with the përs and sweep shares, lands a dude ship
every ~340 (about 7 s) — not "within ticks". The decomp's "dude every tick" fallback is its own
bug.

#### AI-10 · Fleet selection and rate — **DONE**
Three separate paths:
- Pinned negative DudeTypes fleets spawn only via `rand(500) == 1 && rand(100) < Σ%Prob` per
  maintenance tick (0x0046b6d0).
- A LinkSyst sweep (0x00425280) runs on 6/49 of dude attempts and spawns def
  `rand(0x100)` if it is eligible and available (bands: −1; 128–9999 system; 10000+ government;
  15000+ allied; 20000+ not-that-government; 25000+ hostile).
- Reinforcements (AI-13).

No guaranteed initial fleet; no owned-system filter.

#### AI-11 · përs spawning and Person1–8 — **DONE**
`Pers_SpawnShipFromPersDef` 0x004235c0 runs on 1/7 of ambient and initial-fill
attempts.
- The eligible set: alive, AIType > 0, ActiveOn, LinkSyst band; maintenance also excludes
  derelict governments.
- It draws `slot = rand(0x3fe)` and spawns only if that slot is eligible.
- The ship is standalone, with the përs's own ShipType, Govt and AIType.
- Dedup is by first character plus name id (known bug #128).
- Person1–8 each roll `rand(100) + 1 ≤ prob` after ActiveOn, also in empty systems.
- Only four WeapType triples apply, and a duplicate id overwrites (does not add).
- përs Flags 0x0002 forces the afterburner; Flags2 0x0001 gives zero fuel.
- **No ±25 % credits at spawn (OQ C6).** PersDef +0x618 (përs Credits) is read only by
  boarding (EC-18); the spawner writes no credits.

#### AI-12 · Arrival geometry, gate emergence, planet launches — **DONE** (mission-ship gate hold open)
- Ordinary jump-ins start ≈ 2102.64 px from (0,0) (`1000 + Σ(50 − 1.16k)`), facing the origin,
  at 50 px/tick inward. State 8 raises the desired speed from −50 by 1.165 per tick, so ships
  settle near 1000 px.
- Fleet escorts start at lead ± 150.
- Gate emergence (0x004159e0 / 0x0046e9e0) happens only when the random adjacent-destination
  pick has availability 0x3000. It holds 60 ticks, takes its heading from the gate's CustSndID
  when 0–359 (else random), then enters state 8 at −30 px/tick (−15 for ships attached to the
  player), with thrust command −3.0. **Settled (OQ D7):** every caller passes a gate or
  wormhole, so the CustSndID heading never applies to an ordinary stellar. The player's own
  escorts arriving with the player take the player's heading and hold `Rand(20) + 15` ticks;
  ShipSyst −6 mission ships hold `Rand(50) + 100`.
- No planet-launch arrivals exist.

Re-read: the radius is 2098.004 px, not 2102.64 — the exe's brake constant is the double 1.165 (0x00575250); 2102.64 came from using 1.16.

#### AI-13 · Reinforcements and the flët Quote — **DONE**
`Government_TryTriggerGovtAssistanceEncounter` 0x00413610 is called (OQ D11)
from state 3 every frame while within 251 px per axis of the attacker and not jumping
(0x004066a5; allied-escort pairs drop to state 0 first), from state 4 right after the
carrier-bay launch (0x00406bdb), from brave traders entering state 3 (0x00402bd0), and from the
comm dialog with `(player, 1)`. It returns at once with no government or no system ReinfFleet.
All of these must hold:
- the system has a ReinfFleet, the countdown is ≤ 0 and the day delay is 0;
- odds > 0 and the fleet's government is allied;
- `MaxOdds × 0.5 < odds`.

When triggered:
- The countdown = ReinfTime **ticks**.
- Below 25 % of the countdown, a banner (STR# 2002 #306 + MediumName + #307) shows for 240
  frames with a sound.
- The lead spawns as behavior 4 with the Quote.
- The retrigger delay is `max(ReinfIntrval, 1)` game days; the ModType-44 inhibitor gives
  1 day.
- The Quote (random STR#, first `#` → 1–9, later `#` → 0–9, 360 frames) shows for swept,
  reinforcement and escalation fleets.

#### AI-14 · Mission ship placement (ShipStart, aux ships, rescue wrecks) — **DONE**
`Mission_SpawnMissionShipFromDudeDef` 0x0041cf40 and 0x0041af90:
- ShipStart 1 is a delayed jump-in after a 100–199 maintenance-tick rearm (30 for ShipBehav 1 +
  ShipGoal 3), on the previous-system bearing ± 256.
- ShipStart 2 is cloaked.
- ShipStart −1..−16 places the ship exactly at **this system's** nav stellar
  `[−1 − ShipStart]` (system +0x2a), with no scatter, after (and overriding) the ShipGoal-3
  scatter; heading and velocity are kept (settled, OQ D6; the decomp's comment is wrong).
- ShipGoal 3 ships are placed ± 256 px from the origin.
- Rescue wrecks get armor `base × 0.33 (0.1) − 1` and a random heading.
- Aux ships jump in after a rearm roll; with flag 0x0010 they respawn without limit.

#### AI-15 · Defense fleets and garrison persistence — **DONE**
`Stellar_SpawnDefenseFleetShip` 0x00421fd0 forces behavior 3 and spawns at the
stellar's exact position, moving at max speed on a random heading, hostile to the player. It
trickles at most one ship per maintenance tick while live < `DefCount % 10`. The garrison
persists across visits: survivors are credited back, and dominated stellars regain +1 per day
at 1/450.

#### AI-16 · Ambush përs and escalation fleets — **DONE**
- `Mission_TrySpawnMissionShipAmbush` 0x00426dd0 runs on every arrival and launch. If përs
  slot 0x3fe (përs 1150) is alive, it rolls 1/10 (one qualifying dominated planet) or 1/5
  (more than one) and force-spawns the përs hostile with its HailQuote. The slot is first set
  alive at the player's first domination.
- Escalation: Rand(30) + 30 maintenance ticks after arrival or launch, the cargo holds of the
  player's non-mission behavior-6 escorts with class AI < 3 are summed. ≥ 200 spawns flët 383
  and 50–199 spawns flët 382, as interceptors.

#### AI-17 · Spawn-time miscellany — **DONE** (cargo loot is EC-18)


#### OS-10 · IFF scrambler (ModType 48) and reinforcement inhibitor (ModType 44) latches — **DONE**
`Outfit_RecomputeOutfitDerivedState` 0x0046d4b0: owning one sets per-government
byte latches (+0x82 inhibited, +0x83 scrambled) that are **never cleared** in the session, so
they stick after selling. Scrambler ModVal −1 matches nothing (class −1 entries are excluded);
inhibitor ModVal −1 sets a global "inhibit all". The scrambler also suppresses stellar-battery
hostility and changes hail behaviour (UI-09, AI-44).

#### OS-13 · Destroyable stellars — **DONE**
A player shot that destroys a stellar fires 10 faction-combat events against
its government (EC-02). Live Strength persists across visits until regeneration (DeadTime: 0 =
next day, −1 = never). OnDestroy runs only on weapon destruction and OnRegen only on the DeadTime
countdown; NCB `Y`/`U` set state without running them (MS-18).

#### UI-17 · përs alive/dead rules — ui_rules B7 — **DONE**
Any destruction of a përs ship clears its alive flag (0x00428340) unless përs Flags
0x0002 (escape pod) is set; slot 0x3fe dies only 1 time in 8. Capture also consumes the përs
(0x00423fa0), as does accepting a hail-offered mission from a përs with Flags 0x0100
(0x00454910).

## Batch 4 — economy, landing, outfits, shipyard, escort commerce, comm dialogs

#### EC-03 · Commodity price formula, öops, junk rows, quantities — **DONE**
0x0048c730 (exe-verified; see §1): Low = trunc(base/scale), Medium = base,
High = trunc(base × scale), with scale 1.25 / 1.1 (governed, rep < 0) / 1.5 (dominated) and a
floor of 5.
- An active öops replaces the price with `base + delta` (floor 5). Tier and scale are ignored;
  the last match wins. `Stellar = −1` picks **one** random eligible stellar per activation;
  −2 and other values below 0x80 are inert (`System_UpdateDisasterStates` 0x00424f90).
- Junk: at most one BoughtAt-here junk (row 6, `trunc(base × scale)`) and one SoldAt-here junk
  (row 7, `trunc(base/scale)`); no floor. In each row the **highest-index** qualifying junk wins
  (OQ C7; the match `break` exits only the inner stellar loop). Each row also requires the
  junk's own availability condition (+0x328 / +0x427).
- A plain click moves `min(10, …)`; buy-max uses `lround(credits/price)`, which can overspend
  by under one unit (a quirk); cap 32000.

#### EC-04 · Landing access — **DONE** (implemented 2026-10-13, built and tested 2026-10-14)
MinStatus is stellar +0xc against `DAT_00733bc8` for the current system's
government. Pass when status ≥ min or min is −32767. Fail when min is 32767. The dominate byte
at stellar +0x46 forces a pass. Approach timer `DAT_00597a0e` > 0x2ed forces a MinStatus pass
(EC-25). A government Require mask can then force a fail. An active mission whose travel or
return stellar is the target forces a pass. `Government_HasRankPrivilege(govt, 1)` (AlwaysLand)
forces a pass. A refused gate uses STR# 2002 #0x51. Government id below 128 is not an automatic
pass, and a hostile owner is not an automatic fail.

Re-read: The planet ladder in `LandedServices.landingClearance`
largely matches. `SpobRes.playerMayUseGate` does not, and every wormhole returns true immediately.
`Stellar_HandleStellarEntryAndExit` 0x00457580 runs the same first-press ladder before both
`Stellar_EnterHypergate` and `Stellar_EnterWormhole`. There is no Flags2 0x2000 exemption.

#### EC-05 · Landing fee gate — **DONE** (implemented 2026-10-13, built and tested 2026-10-14)
Re-read: The planet fee matches. The same block in 0x00457580 runs before the
hypergate and wormhole calls. A positive fee, a body that is not dominated, and credits below
the fee refuse entry and clear the selection. Flags2 0x1000 only changes the message to #0x3e.
On a successful entry the fee is subtracted and credits are clamped at 0, including gates.

#### EC-06 · Free repair and refill on launch — **DONE**
`Stellar_Launch` (0x00456020 / 0x00455e10) refills shields and armor free on every
launch. No paid repair exists.

#### EC-07 · Outfit resale at half price — **DONE** (implemented 2026-10-13, built and tested 2026-10-14)
Units owned at open sell for `trunc(unscaledPrice × 0.5)`. Units bought in the
visit refund in full. The three refusals above are separate from that price. A one-credit
residual from the x87 half-price product is not a headline gap.

Re-read: Half price for units owned
when the outfitter opened, and a full refund for units bought in the same visit, match.
`sellOutfitUnit` still completes three sales that 0x0048ea70 refuses outright: a ModType 27
sale that would leave its target above `(expanders left) × target.Max`; a ModType 1 weapon
whose ammo, plus live non-mission non-disabled behavior-5 fighters of a mode-99 bay, would
exceed `MaxAmmo × launchers left`; and any sale from a ship whose free mass is already below 0.
`Ship_ComputeShipFreeMass` 0x00463470 clamps free mass at 0, so an over-mass ship cannot sell a
negative-mass expansion. `rawFreeMass` refuses only when unclamped free mass crosses from ≥ 0 to < 0.

#### EC-08 · Free mass includes the stock loadout — **DONE**
Loader 0x004bd3c0 raises the class FreeMass by the purchase mass of the stock
weapons, stock ammo and DefaultItems. With `Σ owned × mass` subtracted at runtime
(`Ship_ComputeShipFreeMass` 0x00463470), a stock hull shows exactly its resource FreeMass.

#### EC-09 · Ship price, trade-in and hire price — **DONE** (implemented 2026-10-13, built and tested 2026-10-14)
0x004b3350 copies class WeapType and ammo into the weapon banks and does not grant
them as owned outfits. 0x00492f30 adds DefaultItems to owned counts, then raises the banks to at
least the class arrays. When the outfitter opens, 0x00462ec0 promotes leftover bank counts onto
the first matching outfit, and only the first modifier slot. A completed purchase also
deactivates behavior-5 non-mission ships in slots 1…63, clears paint, and clears the
weapon-selection fields. Whether those bay fighters are still live ship records while docked
is medium confidence. The cancelled-purchase BuyRandom write is EC-11.

Re-read: Price scaling, the double-scaled trade-in
and the 10 % hire price match. `PilotEconomy.grantHullFittings` adds the class WeapType and
AmmoLoad to owned counts immediately, so they enter the 50 % trade-in and Contribute before
the first outfitter visit.

#### EC-10 · Rank effects: scope, stacking, revocation — **DONE** (implemented 2026-10-13, built and tested 2026-10-14)
Flags 0x0100 (won't attack) is rebuilt on every derived-state recompute for every
government allied with the rank's government (`Government_AreGovtsAllied` 0x0046bc90).
`Government_HasRankPrivilege` 0x0046e860 is privilege 0 at +0x84 (won't attack) and privilege 1
at +0x85 (always land). Landing (0x00457580), radar colour (0x00466030) and map colour
(0x00466260) all call it, so AlwaysLand spreads to the map and the radar as well as to landing.
Alliance: the same id is allied; if either side has Flags 0x0800 (derelict, starts disabled)
the result is not allied; otherwise any overlap in the 4×4 class slots, either way. Xenophobe
is Flags 0x0001 and is not this test.

Re-read: PriceMod as a product over allied ranks,
applied to ships, trade-ins and hire and not to commodities or outfits, matches. Crime
revocation matches. Flags 0x0100 and the consumers of Flags 0x0200 do not.

#### EC-11 · Daily stock rolls for outfits and ships — **DONE** (implemented 2026-10-13, built and tested 2026-10-14)
`ShipClass_RerollShipClassAvailabilityChances` 0x00466cb0 draws one roll per outfit
and per ship class per day, shared by every port. An item shows when BuyRandom ≥ 1 and the roll
≤ BuyRandom. Below 1 means never, for outfits and for ships (LD-01). Owning a visible item zeroes
its roll. Starting a ship purchase re-rolls that class whether or not the confirm is accepted.

Re-read: One roll per item per day,
shared by every port, and owning a visible outfit zeroing its roll, match. `PilotEconomy.buyShip`
calls `state.rerollStock` only after a successful buy. 0x00492f30 writes
`NovaRandom_Range(100) + 1` into that class's BuyRandom even when the confirm dialog is cancelled.
Comparing the daily FNV hash with the saved NovaRandom sequence, draw for draw, is not the headline.

#### EC-12 · RequireGovt band — **DONE** (implemented 2026-10-13, built and tested 2026-10-14)
`NovaLanded_CanBuyOutfit` 0x00491950, while docked and the stellar is not −1.
The bands are resource ids. 128–383 enforce the bits only at that government or an ally.
1128–1383 also enforce at an independent. 2128–2383 waive the bits at that government or an
ally and enforce them everywhere else, including an independent. 3128–3383 also waive at an
independent. Outside every band, and whenever the player is not docked, the bits are always
enforced. Inside a waived scope the bit test is skipped and the buy is allowed. Owning one
does not skip tech, Require or Availability.

Re-read: The Batch 4 Original paragraph is the inversion of 0x00491950.

#### EC-13 · Ammo purchase cap — **DONE**
`Outfit_ClampOutfitOwnedCountToCurrentLimits` 0x004656a0 caps ammo at
`MaxAmmo × mounted launchers`; with no launcher, no ammo can be bought.

#### EC-14 · Mass- and price-scaled outfits — **DONE**
Flags 0x0400: mass = `trunc(mass × hull × 0.01)`; Flags 0x0200: price =
`cost × hull`. Each is floored at the outfit's base value (0x0046e910 / 0x0046e950).

#### EC-15 · Contraband scan and penalties — **DONE**
`Ship_ScanPlayerForContraband` 0x00401800 needs a behavior-3/4 scanner, a
government SmugPenalty ≠ 0, the scanner within 100 px per axis (exe-verified), cloak rules, and
`rand(100) ≤ 75`. A scan is dropped once the player's jump is past the tunnel onset (Q-EC-11).
- The mission-cargo arm never fires faction event 0 (a quirk).
- Outfit and junk arms fire event 0.
- A mission with flag 0x20 fails; otherwise a warning or fine.
- Outfit fines are flat positive only. The percentage arm
  (`trunc(credits × −fine × 1e−4) × 100`, minimum 1) applies to mission and junk only.
- A junk item with any ScanMask suppresses the outfit arm.
- There is no CrimeTol gate.

#### EC-16 · Demand Tribute — **DONE**
0x00480030:
- Every demand fires faction event 3. If the player's reputation still meets MinStatus, it is
  first dropped to `MinStatus − 1`.
- `combat_rating < 12800` is laughed off.
- With no present or mounted garrison, the first press dominates immediately (five more event-3
  floods, then OnDominate).
- Otherwise five event-3 floods fire and a wave of `max % 10` (or the whole count) is mounted
  from the persistent garrison.
- Release reseeds the garrison, drops reputation the same way, and runs OnRelease.

#### EC-17 · Capture ship swap — **DONE**
`Player_ReplaceShipWithCapturedHull` 0x00423fa0: zero every non-persistent outfit;
the captured hull's live banks fill only empty player banks (ammo remapped by AmmoType); add the
class DefaultItems; run OnRetire (old) then OnCapture; the old hull becomes a behavior-6 escort.
The swap is refused if no ship slot is free.

#### EC-18 · Boarding loot, capture odds, panic self-destruct — **DONE**
`Boarding_BuildOptions` 0x00484230 and `NovaUi_RunBoardingPlunderWindow` 0x00482940:
- Credits (settled, OQ C6): with düde Booty 0x40, `v = trunc(Cost/1000) × 0.025`; if v > 2,
  `trunc((Rand(trunc(v)) + v) × 1000)`, else `trunc(v × 1000)`; floored at 1000. Without
  0x40, a përs uses `v = trunc(Credits/1000) × 0.5` (PersDef +0x618) with the same formula and
  **no** 1000 floor; any other ship has no credits option. Mission ships spawned from a düde use
  that düde's Booty. Credits < 1 → no option.
- Cargo: `rand((holds+1)/2) + (holds+1)/2` of one random booty commodity.
- Fuel: `rand(fuelMax/10) × 10`.
- Crew = player class crew + 0.1 × crew of non-mission AI > 2 escorts (§1) + positive marines.
- Odds = `trunc(crew / (targetCrew × 10) × 100)` + negative-marine %, + 10 when the strength
  accumulator exceeds 5 × the **player's** class strength, + `5 − rand(11)`, clamped [1, 75].
  Odds are 0 for derelict governments or at the escort cap.
- Panic is seeded `15 + rand(26)` and multiplied by × 2 / × 1.25 / × 1.5 per loot action; each
  loop rolls `rand(100) ≤ panic` to self-destruct. A successful capture has a 1/10 "Oops".
- An escort recruit gets armor = max × 0.5.
- A boarded hulk stays disabled (boarded latch).

#### EC-19 · Escort cap and hire availability — dedupes economy D16 and AI C8 — **DONE**
The cap is 6 non-mission behavior-6 escorts (0x00468920, exe-verified); at the cap,
capture odds are 0 ("You already have the maximum…"). Hire availability is one global roll per
class per day, `rand(100) + 1 ≤ HireRandom` (0 = never), redrawn on hire so the class drops off
that day's list. The price is EC-09.

#### EC-20 · Salary and escort payroll — dedupes economy D25 and AI C9 — **DONE**
- Salary is paid when `credits < cap || cap < 1`; afterwards a negative balance is clamped to 0
  (decomp `mission_world.cpp`).
- Escort upkeep (`Player_ProcessEscortPayroll` 0x004232d0) is `trunc(cost × 0.01)`, charged one
  period at every landing (the tail of 0x004229d0) plus `travelDays` periods per jump.
- It is charged in slot order, skipping disabled, ShipBehav-1 mission and captured escorts, with
  one message (STR# 0x7d2 0x12e/0x12f).
- A defector is deactivated with behavior 1; freighters transfer cargo first.

#### EC-21 · Freighter escorts pool cargo — dedupes economy D27 and AI C3 — **DONE**
Fleet capacity (0x00469760 / 0x0046a7c0) = player holds + holds of non-mission
behavior-6 escorts with InherentAI < 3, capped at 32000; the trade center uses it. Losing such an
escort removes cargo by `ratio = recipientHolds / fleetCapacity`
(`TransferCargoAndJunkToEscortByRatio` 0x00469810).

#### EC-22 · Escort sell and upgrade flow — **DONE**
`Player_ProcessEscortFleetAtStellar` 0x004229d0: sale and upgrade are **marks**,
processed on landing at a shipyard stellar (flag 0x8). The pass refills every escort and costs
`(sold + upgraded)/2` days. An upgrade requires UpgradeTo's availability expression. Release
transfers cargo and leaves the ship in system as an NPC with its default AI. Sell value is
EscSellValue, or `trunc(0.1 × cost)` when ≤ 0 (already matches).

#### EC-23 · Refuel service — **DONE**
The Refuel button (item 4 of 0x00491f30) does nothing at an
uninhabited stellar (runtime flags 0x20). Otherwise fuel is truncated to whole units, `need =
trunc(capacity − fuel)`, and at a non-dominated stellar `need` is clamped to credits and
charged at **1 cr per unit** (100 cr per jump), allowing partial fills. A dominated stellar
refuels free to capacity. No rank, government or Roadside Assistance waiver exists. The
ModType-19 auto-refueller (`Player_RefuelShipWithCredits` 0x004250f0) uses the same 1 cr/unit
partial fill, truncating, with no dominated waiver.

#### AI-42 · Bribe and Beg For Mercy on hostile ships — **DONE**
`NovaUi_RunTargetShipCommWindow` 0x0047e470. When the ship keeps pressing its
target, the assistance button reads "Beg For Mercy".
- A bribe is offered (never by defense ships) when the ship is faction-less, or its government
  has 0x2000 and behavior < 3, or 0x0200 and behavior > 2.
- Cost = `(rand(floor(credits × 5e−7)) × 1000 + 3000) × personality`. With government 0x8000
  it is `(rand(floor(credits × 1e−4)) × 1000 + 10000) × personality`.
- `personality = (rand(0x29) + 0x50) × 0.01`, then a 1/5 chance of −0.5, else a 1/5 chance of
  +0.5.
- Each `Rand` range is `max(1, trunc(…))` (truncated, not ceil). The result is capped at
  `trunc(credits × 0.333)`, floored to a multiple of 1000, and clamped [1000, 20000].
- përs slot 0x3fe and mission-linked ships whose mïsn +0xc == 0 are never bribable. The
  personality also picks the prompt (p < 0.8 → STR# 3000 #0x17; ≤ 1.2 → #0x12 bribe / #0x1c
  assist; else #0x18).
- If paid, the ship leaves (state 2, behavior 1). If refused, it turns hostile, and a refused
  roll raises the next price by 1000 for this comm session.
- Government flags_secondary 0x10 grants the request free.
- **Payment window (settled, OQ C8; replaces Q-AI-12).** `FUN_00482280` (DLOG 1008, PICT 0x2142),
  shared by ship bribes, Request Assistance and planetary bribes (EC-25), is interactive. At open
  it rolls `haggleOK = Rand(100) ≤ 35` (36 %). Pay accepts the current price. The haggle button
  succeeds once if `haggleOK` (price × 0.75, then `trunc(price × 0.01) × 100`; the window stays
  open with haggle spent), otherwise refuses and closes. Callers first test credits < price
  ("can't afford"). The decomp's automatic 35 % roll is not the original.

#### AI-43 · Greetings text — **DONE**
0x004819d0 picks one type uniformly from the set bits of düde +0x06:
- 0x1000: a trade tip;
- 0x2000: a disaster report;
- 0x4000: STR# (bits & 0xfff) + 7500;
- 0x8000: government `STR ` faction × 10 + 10010/10015 + random, falling back to STR#
  faction + 7000.

Short or `*` text falls back to STR# 3000 prompt 0x2e. A përs CommQuote overrides (Greetings
only). Keep-pressing or disliking ships answer "Stop wasting my time." Opening prompts come from
STR# 3000/3001 (`idx × 5 + rand(5) + 1`, 0x004828c0). Fleet ships and përs ignore generic
government quotes (known bugs #125/#126).

#### AI-44 · Hail eligibility — **DONE** (implemented 2026-10-13, built and tested 2026-10-14)
Re-read: `OriginalAIComms.hailCheck` beeps when `player.cloakLevel > 0`,
when the player is dead, or when `playerJump != nil`. 0x00454910 beeps when
`Ship_IsShipCloakVisibilityThresholdActive` 0x0046c7a0 is set, or the player is destroyed, or
the jump timer at ship +0x50 is > 0. The threshold is: fading in, past 24/32; fading out, until
under 8/32; at rest, past 16/32. `Ship.cloakHides` already implements 24/8/16 and is not what hail uses.

#### UI-09 · Stellar hail window — ui_rules A8 — **DONE**
`Ship_HandlePlayerTargetActionCommand` 0x00454910 (Alt forces the stellar
channel, UI-06): an uninhabited stellar (flags 0x20), a gate or wormhole (0x3000), an
unavailable stellar or an inactive sprite gets no window, just a beep and "No response." (#53).
The window (0x00480030 / 0x004812c0):
- header: name, class fragment (STR# 1100 entry `link_a_id + 1`, or `STR ` `link_a_id + 7000`)
  and "Status:" (#196) with "Uninhabited" (#170), "Owned" (#171) / "Dominated" (#172), or for
  a denied stellar "Hostile" (#174, red, rep < 0) / "Forbidden" (#173);
- opening text: STR# 3002 `rand(5) + 1` + name + "." when open or dominated; STR# 3000 #11–15
  when denied;
- buttons: Close Channel / Greetings **or** Offer Bribe (EC-25) / Demand Tribute **or** Release
  (always shown; Release when dominated); Greetings answers STR# 3000 #46–50.

#### EC-24 · Tribbles and perishable junk — settles Q-EC-03 — **DONE**
In flight only, every 250 frames of the 0..1024 wrapping frame counter
(5 events per 1025 frames, the last gap 25 frames), inside the player tick 0x0044aa70
(0x00451e6f / 0x00451f0f). Junk Flags 0x1 (tribbles; a junk with both bits counts as a tribble)
grows by **+1 ton per type per event** while fleet free space (computed once per event) is > 0,
so several tribble types can overfill by a ton each. Junk Flags 0x2 (perishable) loses 1 ton
per type per event, gated on the same free-space variable: perishables rot only while the hold
is not full. With no tribble aboard that variable is a stale stack slot (original bug; Q-EC-03
remains for the oracle).

#### EC-25 · Planetary bribe — settles Q-EC-06 — **DONE** (implemented 2026-10-13, built and tested 2026-10-14)
A successful confirm in 0x00480030 sets `DAT_00597a0e` to 0x2ef, `DAT_00597a10`
to the current stellar, and zeroes player +0x4c. The next Land press in 0x00457580 sees a timer
above 0x2ed and waives MinStatus for whichever body is selected. The timer check does not
compare `DAT_00597a10` first. Require can still refuse. The timer is then consumed. While the
selection is still that stellar, the timer is at least 0x2ee, +0x4c ≤ 0, and both |vx| and |vy|
are within the float at 0x00575640, that press docks without the ±250 arm. Coming within 250 px
rewrites the timer to 0x2ed and ends the waiver. The price, the per-jump offer latch, Flags
0x8000 and the haggle are the Batch 4 formula and still match.

Re-read: The price formula matches. A paid bribe does not
last until the next system.

#### EC-26 · Bar gambling — from the coverage map — **DONE** (implemented 2026-10-13, built and tested 2026-10-14)
0x0047c8e0 sets `DAT_007d17a8` to 0xffff every time the services window opens, so
the repeat-winner exclusion does not leave the visit. `FUN_0047dc50` wagers `min(credits, 1000)`,
or `min(credits, 10000)` with the modifier prompt. `NovaRandom_Range(4)`; a repeat of the previous
winner re-rolls until the roll is neither that winner nor the player's pick. A match pays 4×.

Re-read: The in-visit math matches.
Q-EC-14 is settled: the modifier cap is `min(credits, 10000)`. STR# 150's "Bet 5000" is a label.

#### EC-27 · Commodity overflow shrinks the six ordinary bins — **DONE** (implemented 2026-10-13, built and tested 2026-10-14)
`Outfit_RecomputeOutfitDerivedState` 0x0046d4b0. When fleet cargo capacity is
below the cargo-plus-junk total, the six ordinary commodity bins at player +0x7a are scaled by
capacity/total, using the executable's x87 round-and-correct idiom. Mission cargo and junk are
in the denominator and are not reduced. One pass. Negative bins and junk are then clamped to 0.
`transferCargoToEscort` 0x00469810 is a different function.

#### EC-28 · Chart, paint, amnesty and Flags 0x0010 last for the visit — **DONE** (implemented 2026-10-13, built and tested 2026-10-14)
In 0x00491950 a ModType 0x10 chart is refused for the rest of the visit once
`DAT_007d4c08` is set. ModType 0x15 (clean record) uses `DAT_007d4c09` the same way. During the
visit the chart is real inventory. The outfitter loop 0x0048ea70 zeroes Flags 0x0010 counts on
exit. Paint, ModType 43, is a global 5-bit RGB, not an owned outfit, and a ship purchase clears
it (0x00492f30).

#### OS-08 · Bombs (ModType 47 lethal, 50 nonlethal) — **DONE** (implemented 2026-10-13, built and tested 2026-10-14)
ModType 0x2f (47) is class 1. ModType 0x32 (50) is class 2 only when the class is
still below 1. Every derived-state recompute (0x0046d4b0) with class ≠ 0 and a timer at or below
the float at 0x00575744 (0.0) reseeds `NovaRandom_Range(100)`. `Ship_HandlePlayerShipCore`
0x0044aa70 adds the frame scale and detonates when the timer exceeds 300. Class 1 is lethal and
grants no pod. Class 2 removes the outfit and damages armor. Whether that armor damage is
clamped is still Q-OS-01.

Re-read: The two blast classes match the shape below. The timer
is not seeded once at acquisition, and it is not kept across a jump.

## Batch 5 — missions, ranks, crön, text

#### MS-03 · Rank activate/deactivate semantics — merges missions D4/D21 and economy D13 (cascade part) — **DONE**
- `Rank_Deactivate` 0x00427f40 (exe-verified) always clears an active rank. 0x0008 shields only
  siblings from the 0x0002 (same-government) and 0x0020 (lower-weight) cascades.
- `Rank_Activate` 0x00427df0: 0x0001 clears same-government siblings except permanent ones;
  0x0010 clears lower-weight siblings.

#### MS-04 · Completed missions can be re-offered — **DONE**
Eligibility (decomp `mission.cpp`) has no "completed" gate; the only duplicate gate
is "not currently active". AvailBits alone controls repeatability.

#### MS-05 · Every eligible bar mission is offered in sequence — **DONE**
`Mission_RunAvailLocOffers` 0x00448670 plus the bar loop: the first eligible
AvailLoc-matching mission is offered 15 ticks after entering. Accept or decline removes it, and
a `rand(0x1e) + 0x1e`-tick recheck offers the next, in DispWeight order. Declined offers stay
gone until the list is rebuilt.

Accepted and refused missions leave the lane list until the
next arrival. A mission closed without accepting, or whose activation failed (cargo space, no
free slot), only gets a per-context "shown" flag. Changing context clears all shown flags
except when the new context is the main spaceport (3); the main screen's periodic offer tick
sets the context to 3. So leaving the bar, letting the main-screen tick fire (≈ 0.5–1 s), and
re-entering re-offers an activation-failed mission; going straight back does not. Settle the
timer unit with the oracle if exactness matters (Q-MS-03).

#### MS-06 · Auto-abort (Flags 0x0001) resolution — **DONE**
When the objective first completes, the game shows ShipDone and runs OnShipDone,
then `Mission_ResolveMisnSlot` 0x00447d90 runs OnAbort, DatePostInc daily ticks, Flags 0x0008
`fuel −= 100`, and Flags2 0x0002 PayVal via 0x00440750. CompGovt is **not** applied (an
original omission).

#### MS-07 · Two-stage failure lifecycle — **DONE**
- Quick fail (`Mission_FailMissionSlotQuick` 0x00440bf0) runs OnFailure, marks the mission
  failed (0xA5 marker in the mission computer), and releases ships only if CanAbort — which
  also clears the slot (see the correction above).
- The deadline arm fails when the countdown < 1, showing the STR# 0x7d2 0x11d overlay (skipped
  for Flags 0x0400). It is suppressed while landed.
- Final resolution happens only on landing at ReturnStel (`Mission_ResolveMissionFailure`
  0x00440930): OnFailure runs **again**, CompReward/2 is subtracted across CompGovt systems,
  FailText shows with `[Error]` wildcards, and ships are released.

Re-read: that release also clears the slot's active latch, so an abortable (CanAbort) mission that quick-fails is dropped at once with its cargo and never reaches the landing resolution; only a non-abortable one keeps its failed slot.

#### MS-08 · Completion needs the travel leg; ReturnStel −1 means TravelStel — **DONE**
`Mission_ResolveMissionStellarTargets` 0x0043d240 resolves return −1 to
TravelStel. Success requires `travelReached && objectiveComplete` at ReturnStel. A resolved −1
return never succeeds.

#### MS-09 · PayVal codes and acceptance fee — dedupes economy D23 and missions D9 — **DONE**
`Government_ApplyReputationCreditDelta` 0x00440750:
- ≥ 1 adds credits; −9999..0 does nothing; ≤ −40100 does nothing.
- −10128-g / −20128-g / −30128-g set only **negative** reputation to 0, in systems of that
  government / its allies / sharing a class.
- −40001..−40099 takes `trunc(credits − credits × pct × 0.01)`.
- The acceptance fee runs **after** OnAccept as `max(0, credits − fee)`; offers are hidden when
  `credits < fee`.

#### MS-10 · CompGovt / CompReward and abort penalty — **DONE**
Success (0x00440410) walks **every system in the galaxy**, with no distance decay
and no clamp: full delta to systems owned by CompGovt, −delta/2 to systems of hostile/xenophobic
governments, +delta/2 to allied ones, independents unchanged (OQ D4). A manual abort from the mission
computer only (docked dialog 0x00446150) applies −5× with Flags 0x0040. Script `A` and
auto-abort apply nothing.

#### MS-11 · Ship-goal conditions — **DONE**
`Mission_HandleMissionOrSurrenderShipReaction` 0x00443c60:
- Disable goal: destroying the target (even after disabling it) fails the mission.
- Board/rescue: destroying an un-boarded target quick-fails.
- Escort: fails if any escort is destroyed **or disabled**.
- Observe: completes only when a mission ship is on screen (cloak rules).
- Chase-off: `counterE + counterA ≥ target`.

#### MS-12 · Cargo-space gate — **DONE**
Activation refuses when the resolved CargoQty exceeds total or free space.
Travel-stellar and boarding pickups re-check, showing STR# 0x7d2 0x165/0x166 (0x00440370). The
BBS hides missions only with Flags2 0x0001.

#### MS-13 · Deadlines — **DONE**
The countdown decrements per daily tick and the mission fails on the next flight
tick after it reaches 0. In practice the mission must finish by accept + N − 1 unless already
landed.

#### MS-14 · crön lifecycle details — **DONE**
`Mission_TickDailyCronEvents` 0x00439500 and the window check 0x0046c800:
- Month/day bounds apply every year, independent of year bounds.
- Duration 0 runs OnStart **and** OnEnd the same day, then OnEnd again the next day.
- PostHoldoff with PreHoldoff 0 never deactivates (crön 184, 185, 192 fire once per game).
- The iterative flags check Require + EnableOn before each run, cap 0x2711.
- The Random roll `rand(0..100) ≤ Random` happens before the gates.
- Duration < 0 marks the slot absent.

#### MS-15 · Random destinations and locator codes — **DONE**
`Mission_SelectMissionStellarByLocator` 0x0043d510 and
`Mission_IsStellarValidRandomDestination` 0x00468b50 reject the offering system, **any system
adjacent to it**, and stellars absent from any twin of their system.
- −2/−3 use stellar flags 0x10/0x20.
- 15000 = allied (the exact government excluded for Travel/Return); 25000 = hostile or
  xenophobic; 30000/31000 = class share (positional).
- The 5000–7047 adjacent-system family is supported.
- Same-system denial applies to direct TravelStel/ReturnStel.
- **No-candidate fallback (settled, OQ D3).** Every locator family returns its *anchor* when
  nothing qualifies (as do a bad literal 1..127 and locators −1/−4). Offer-time eligibility
  passes anchor −1, so the mission is **never offered**; acceptance (0x0043d240) passes the
  offering stellar (in flight: the system's first nav stellar), so the mission targets the
  offering stellar. Quirks to keep: the −2 arm validates the stale pre-scan index, so its
  adjacency gate is always true; and its pre-scan skips the visibility and 0x10 tests, so a
  galaxy whose only candidates fail them spins forever (guard with a loop cap and log).

#### MS-16 · Mission text wildcards — **DONE**
`Stellar_BuildTravelDestinationDescription` 0x004444f0:
- `<CQ>` = the rolled tonnage.
- `<CT>` = STR# 4001 entry type + 1 of the resolved type.
- `<PAY>` is comma-grouped (0x00465c10) with fee and percent forms.
- `<SN>` is rolled at accept; `<OSN>` = the speaking përs; `<RRK>` = the recently activated
  rank; `<PNN>`, `<REG>`.
- Unresolved tokens render `[Error]`.

#### MS-17 · Remaining eligibility gates — **DONE**
(decomp `mission.cpp` `CheckOfferingEligibility`):
- AvailRecord uses current-system reputation; negative values require `rep ≤ value`;
  −32000/−32001 mean dominated.
- Flags 0x2000/0x4000 test the player hull's AI type.
- Flags 0x0008 needs fuel for one jump.
- A PayVal credit gate; same-system denial.
- **AvailRecord (settled, OQ D4).** Gate in 0x00441b40 against the current system's int16
  reputation: 0 passes; positive needs `rep ≥ rec`; negative needs `rep ≤ rec` (equality
  passes both ways); −32000 = the landed stellar is dominated, −32001 = some available stellar
  is dominated, both only when landed (in flight they fall through and effectively never pass);
  values below −32001 always fail.
- **Duplicate `S` (settled, OQ D9).** `S` (operands 128–1127) takes the first free of 16 slots
  with no "already active" check and **no** eligibility chain; it resolves fresh targets, reruns
  OnStart and shows the briefing again. It fails silently with no free slot.
- AvailShipType value semantics: MS-24.
- AvailRandom is rolled once per mission on arrival or landing at a new stellar and zeroed on
  accept.
- përs LinkMission offers run the full chain with AvailLoc 2.

#### MS-18 · Other SET-op semantics — **DONE**
(0x00449370):
- `F` only latches failed.
- `T`/`Q` use a random STR# entry. `T` replaces `*` with the old name and keeps the name on an
  empty entry. `Q` expands wildcards into the pending-overlay buffer 0x007354d0 (settled,
  OQ D2): **in flight** it shows at the end of the same frame for 500 raw calls (≈ 10.5 s) with a
  sound, unless the player died that frame (then it is lost); **while landed** it force-closes
  the open sub-screen (BBS, trade, shipyard, outfitter) and shows at launch in place of the
  departure line (UI-11); a leftover from flight is discarded on docking.
- `Y`/`U` set the regen countdown and do not run OnDestroy/OnRegen.
- `R(!bN bM)` sets both bits (branch-0 skip quirk).
- `C`/`E`/`H` clamp counts and repair a disabled hull. `H` drops outfits lacking Flags 0x24.
- The `G`/`D` ranges and the `M`/`N` side effects are honoured.

#### MS-19 · Random cargo quantity — **DONE** (implemented 2026-10-13, built and tested 2026-10-14)
`Mission_ResolveMissionSpecialShipCount` 0x0043d4c0. Its only resolve caller is
0x0043d240 on `DAT_0077f636`, which 0x0043bbb0 loads from mïsn +0x12 (CargoQty). The ship-count
field at offset 32 does not use this function. A non-negative quantity is kept. −1 is 0. For a
magnitude n ≤ −2, the result is `NovaRandom_Range(n) + floor(n/2)`. CargoQty −5 is 2…6. Even
magnitudes agree with the ceil formula, so −10 is still 5…14. The same count is the tons, the
`<CQ>` text, and the accept cargo-space check.

Re-read: The negative formula is `floor`, and a −10 test cannot see it.

#### MS-20 · crön news — **DONE**
One body string. Per crön, the last allied NewsGovt string is "local";
IndNewsStr comes only from crons with no allied NewsGovt. Priority is local > independent >
disaster > generic STR# 0x1FA5, shown in the Holovid only.

#### MS-21 · dësc `{…}` quirks — **DONE**
`Ship_ExpandStringPlaceholders` 0x0044a4d0: the `!` negate latch is never reset,
so every conditional after the first `{!…}` is inverted; malformed headers swallow text.

#### MS-22 · New pilot and intro — **DONE**
`PilotData_InitializePlayerState` 0x004cd4b0: chär Govt/Status sets reputation of
systems allied to that government to Status, and hostile ones to −Status. Credits are clamped
≥ 0. Intro frames last `ticks × 60 ms`, clamped 0..300 (stock 45 → 2.7 s). The Strict Play
checkbox lives here (FL-03).

#### MS-23 · Daily order and leap years — **DONE**
Date → crons → deadlines → tribute → disasters → stellar regen → salary
(clamped after each) → rerolls. A leap year is `year & 3 == 0`.

#### MS-24 · AvailShipType value bands — split out of MS-01 and MS-17 — **DONE**
(decomp `mission.cpp` `CheckOfferingEligibility`): four bands with these exact
edges: 128..896 = the player flies that ship; 1128..1896 = the player does **not** fly
`value − 1000`; 2128..2384 (0x850–0x950) = the player hull's inherent government is
`value − 2000`; 3128..3384 (0xC38–0xD38) = it is **not** `value − 3000`. Anything else passes.

#### UI-04 · Exploration levels; maps count as explored — merges ui_rules A2, A13, B5 — **DONE**
One `discovery_state` per system (pilot block 1 +0x1a): 0 unknown, 1 arrived by
hyperspace (0x0044aa70), mission `X` (min 1), and at new game the start system **and every
visible adjacent system** (0x0048a17e / 0x0048a1a0); 2 landed (0x00455e10) or revealed by a map
outfit (ModType 16, 0x00427770 → `System_RebuildSystemVisibilityMap(cur, ModVal, 2)`). Writes go
to the twin "discovery slot". NCB `E` tests `> 0` (0x00448be0), so **a bought map satisfies
`Exxx`**. Level 2 gates the map's Goods Traded / Services panel (level 1 shows "<Unknown>",
STR# 2002 #310). The map reveal is a **DFS** with one global visited mask (0x00467ab0), so it
can reveal less than the true N-jump radius (quirk); it stops at NCB-hidden twins and fires each
reached system's nebula region events (OS-14). ModVal −1 needs government −1 plus a nav stellar
with travel flags 0x20 and availability 0x3000 clear (0x00468af0).

#### OS-14 · Nebula ActiveOn / OnExplore — **DONE**
`Frame_TriggerSystemRegionEvents` 0x00467bd0: reaching a system inside an active,
unexplored nëbu rect (inset 8 px) runs its OnExplore script once. It also fires for every system
a map reveal reaches and every intermediate multi-jump hop (UI-04, FL-06).

## Batch 6 — the AI state machine

#### AI-18 · Port the two-level state machine — **DONE**
`Ship_UpdateShipAI` 0x00401000 dispatches. `Ship_UpdateShipAiState` 0x00405590
selects `ai_state_code` 0x00–0x16 and `ai_control_mode` 0x00–0x17 each frame;
`Ship_ApplyShipAiControls` 0x00408150 executes. Four behavior supervisors drive it (Wimpy
0x00402860, Brave 0x00402bd0, Warship 0x00402e50, Interceptor 0x00403de0) plus escort, defense,
miner and plunder supervisors. Heavy decisions are throttled by
`frame % g_ai_update_period == instance % period` (0x00401242).
- **Period (settled, OQ A6).** It is the frame-quality level `DAT_00591184`: 1 while the
  averaged scale is ≤ 1.0 (which includes the 21 ms floor), 2 up to 1.3, 4 up to 1.7, 8 above.
  On real hardware every ship re-decides every raw call. The skip applies only when control ∉
  {0, 0xf, 0x11, 0x14} and state ∉ {0, 8, 9, 0xf, 0x12}. Squad leaders refresh escort orders
  every 8 raw calls, bucketed by slot/8.
- **State 0x13 (settled, OQ A7).** Each call rolls `Rand(trunc(100/avg)) == 0` (`Rand(100)`
  when avg ≤ 0) to return to state 0 (≈ 1/100 per 30 Hz tick, mean dwell ≈ 3.3 s); otherwise
  the heavy AI is skipped and controls are kept.

#### AI-19 · Traders escalate only after damage — **DONE**
Behaviors 1/2 never acquire targets. They escalate when the hostility accumulator
> 0 with a primary target (written by `Ship_ApplyDamageToShip`). Wimpy → retreat. Brave → attack
only if the attacker is within **1251 px per axis** and not jumping, else retreat. In state 4 a
trader whose target can outrun it (`Ship_CanTargetOutrunShooter` 0x00410f20) retreats.

#### AI-20 · Retreat thresholds — **DONE**
0x00402e50 (exe-verified):
- Shield retreat needs government Flags 0x0010 and no squad leader. The threshold is cadence
  1 → 0.3 × max, 2 → 0.15, else never. Ordinary NPCs seed cadence `Rand(3) XOR 2` ∈ {2, 3, 0},
  so a third retreat at 15 % and two thirds never do.
- përs: Coward % × max.
- Odds arm: below 50 % shields with odds > MaxOdds (× 2 while an allied ReinfFleet is cooling
  down). Interceptors (0x00403de0) retreat on this arm only with government Flags 0x0100.
  **Settled (OQ D5):** the same bit also stops përs of that government from emitting an escape
  pod (0x00433050); keep both consumers.
- **Cadence (settled, OQ D10).** `Rand(3) XOR 2` at 0x00425711 and 0x0041bf32 is literal;
  escorts spawned from a class get 2, the maintenance writer 4, përs their clamped Aggress.
- Ammo-out (Flags2 0x0080) → retreat; no ready weapon → stand down.

#### AI-21 · përs Aggress and the player-acquisition box — **DONE**
Aggress is copied into the cadence field (clamped 1, 2, ≥ 3 → 4) and consumed as
the player-acquisition box `cadence × 600` px per axis (600 / 1200 / 2400). For ordinary NPCs
the same field gives 1200 / 1800 / 0.

#### AI-22 · NPC hyperjump in place — **DONE**
State 2 brakes to < 0.35 px/tick. Mode 4 then points outward from (0,0) and spins
up for `JumpSequenceDuration60Hz / classMultiplier` (350 ticks, ≈ 5.83 s before the multiplier; FL-04) before deactivating.
Inside 1000 px of the centre it first thrusts outward (mode 3). Retreat uses the same sequence
once the attacker is beyond 251 px per axis, and mode 5 (away from the attacker) inside it.

#### AI-23 · Idle loop (traders, warships, interceptors) — **DONE**
`NovaAi_ReacquireTravelOrSettle`:
- Pick a uniformly random nav stellar (0x0040c790) that is not uninhabited, not hostile, and has
  `x < 1000 && y < 1000` — literal signed 16-bit compares with no lower bound, so any
  negative coordinate passes (settled, OQ A8).
- **NPCs never land (settled, OQ D1).** Arrival parks the ship: it stops, sets velocity to 0,
  fades its engine glow and sits inert (drawn, collidable, targetable, not firing) for
  `Rand(200) + 300` ticks (`Rand(75) + 100` with Flags3 0x0002); folding hulls play their fold
  animation. No path deactivates a ship for reaching a stellar.
- Government Flags2 0x80 / 0x40 **always** pick a wormhole / hypergate when one exists (state
  0x14).
- Fly to within `(9 − min(turn°, 8)) × 8 + 32` px per axis, damp × 0.98 to a stop, coast
  300–499 ticks (100–174 for Flags3 0x2), then jump out (or park in state 6 without fuel).
- Warships do the same when targetless. Interceptors pick non-gate stellars and park.

#### AI-24 · Interceptor scanning — **DONE**
An idle, targetless interceptor (states 0/1/0x14, maneuver timer ≤ 0) picks a
**uniformly random** active same-system non-interceptor that is not its last scan target. It
approaches to within 100 px per axis (state 7), clears the target and calls 0x00401800 (EC-15).
There is no per-visit latch.

#### AI-25 · Combat manoeuvring control modes; swarm and standoff — **DONE**
State 4:
- Within 165 px per axis: mode 6 pursuit, with evasive break 0x10 (± 135°, 1.5 × thrust) and
  boost 0x11 (2.75 × thrust, 1.8 × max).
- Beyond 165 px: mode 7 strafe. If the target can outrun the shooter, warships brake (mode 0xe)
  and traders retreat.
- Swarm hulls (Flags2 0x0001) follow a swarm mate at a 15 × max-speed lead (0x12; 0x00411c20 /
  0x00411b40 / 0x00411ae0).
- Standoff hulls (Flags2 0x0002) hold 0.85 × max weapon range (halved against a disabled
  target).
- Carrier-bay launch and assistance triggers run each frame (0x00406bc2).

#### AI-26 · NPC afterburner is a hull flag — **DONE**
`Ship_CanShipUseAfterburner` 0x0046b260: shïp Flags 0x0040 → always; 0x0020 →
`Rand(0x540) + 0x100 ≤ rating/2`, rolled at spawn; 0x0400 → never; blocked when the ship is
someone's swarm mate; përs Flags 0x0002 forces it. It is used for mode-0x11 boosts.

#### AI-27 · Cloak triggers — **DONE**
`Ship_UpdateShipCloakStateFromTraits` 0x00411d00 evaluates each Flags2 bit:
- 0x0100: a bank reloading longer than its reload time;
- 0x0200: retreat;
- 0x0400: jump states;
- 0x0800: travel/park;
- 0x1000: stays cloaked in state 4 until within 165 px;
- 0x2000: state 0;
- escorts mirror a cloaked leader.

The 0x4000 bit re-arms bursts and cloak when attacked.

#### AI-28 · Target retention — **DONE**
0x0040e149: a target is kept while active in state 3/4, with no distance cutoff.

#### AI-29 · Plunder-government boarding — **DONE**
0x004038b0: government Flags 0x1000 warships seek disabled boardable victims (the
player, or a class with AI < 3 and crew > 0). They close to 3 px (mode 0xf), wait 100–179
ticks, and board (`Boarding_BoardShipAndTransferCargo`). Competitors yield (state 0x16, 120
ticks).

#### AI-30 · Defense-fleet AI — **DONE**
0x00405120: garrison ships prefer the nearest player-side ship (the player or a
`squad_leader == 0` ship) within 6000 px, then the nearest anywhere, and return home when there
is none. Hits from attackers closer than half the stellar distance count 30× hostility.

#### AI-31 · Asteroid miners — **DONE**
Flags3 0x1/0x2 with no leader runs 0x00402980 (state 0x10 manoeuvre, 0x11 debris
pickup, nearest-stellar wander via 0x0040cc10).

#### AI-32 · Taunts — **DONE** (they are distress calls)
The audit's "STR# 0x138b taunt on entering retreat or attack against
behavior > 2" reads the same function; 0x138b is STR# 5003, the help messages. Mission ships
speak with their ShipName.

#### AI-33 · Per-axis box distance metrics — **DONE**
Most AI gates are per-axis boxes (165, 251, 1251, 100, cadence × 600, arrival).
Acquisition distance is `floor|dx|² + floor|dy|²`.

#### AI-34 · Request Assistance — **DONE**
0x0047e470 and `Ship_DoesShipLikePlayer` 0x0040fd20:
- "In your dreams, pal." when the ship dislikes the player, is xenophobic, or is a warship of a
  Flags-0x1000 government.
- Busy ships answer "I'm busy." or "Sorry sir, I can't do that.".
- With no threat, the ship helps only if fuel < 100 or the player is disabled (otherwise "You're
  not in any trouble."). Help is paid via the bribe formula through the interactive payment
  window (AI-42; free with government flags_secondary 0x10) and is state 9 (fuel at 1.0/tick
  to 100) or state 0xF (repair at +1.0 armor/tick). "Fuel < 100" also requires fuel capacity
  > 0.
- With a threat: behavior 1 "I'd rather not."; behavior 2 only if faction-less and
  `instance % 3 == 0`; behavior 3/4 help for pay and attack a random threat.

#### AI-35 · Player escort orders — **DONE**
`Ship_CommandPlayerEscortGroup` 0x0045c880:
- 0 Formation is the default. **Settled (OQ D8):** formation escorts fire **turrets only**
  (guidance 3/4/7/8) through `Ship_EscortFireAtUnprovokedTarget` 0x00411540, at a uniformly
  random same-system ship currently pressing an attack (0x00410900); never forward guns or
  guided weapons. Control mode switches at 300 / 600 px per axis from the leader.
- 1 Defend: engage within 550 px of the leader, drop beyond 408375 px² (≈ 639 px).
- 2 Attack: copy the player's target unless it is a squad member, else the best assist target.
- 4 Hold: park, turrets still fire.
- 3 Return to Hangar: fighters only.
- Orders go per EscortType category (inferred: freighter if AI < 3, else fighter < 50 t, medium
  < 200 t, else warship), with group keys 1..5 (0x00450710).

#### AI-36 · NPC-fleet escort order table — **DONE**
`Ship_IssueEscortOrders` 0x004152e0, keyed on leader behavior, leader shields
(< 0.33 / < 0.66), the target state and odds, with categories 0–3. The literal wëap-index-1
envelope makes "target outranges leader" dead. The fighter envelope is Medium Blaster 350 + 32,
not the decomp's 382 px.

#### AI-37 · Leadership succession — **DONE**
`Ship_ReacquireSquadLeader` 0x004156a0: the heaviest active, non-disabled sibling
leads. It inherits targets and state when the government matches, otherwise uses the state map.
Fighters become behavior 6. With no sibling, a ship reverts to its default AI in state 0x13.

#### AI-38 · Escort persistence across jumps — **DONE**
0x0041af90: on jump arrival escorts keep shields, armor and ammo (only a launch or
shipyard pass refills). Disabled escorts are lost (freighters hand cargo over first). Escorts
arrive about 892 px behind (Σ(45 − 1.165k)), flung forward at 50 px/tick.

#### AI-39 · Mission-escort përs link quirk — **DONE**
Known bug #119: a përs LinkMission ShipGoal-3 replacement is not linked to the
player until the next jump.

#### AI-40 · Formation geometry — **DONE**
0x00413990 / 0x00413b60 / 0x00414390:
- Spacing `v = clamp(trunc(max sprite span × 0.7), 24, 60)`.
- A fixed 20-slot table starting at (∓v, −v); slots beyond it sit at (0, 0).
- Offsets use the leader's truncated integer heading.
- Followers creep per axis at thrust × 10 px/tick with an 8 px deadzone.

#### AI-41 · NPC personality defense scale — **DONE**
NPC max shield = class Shield × përs ShieldMod (if > 0 and
the ship is a përs) × 1.333 if behavior 5, float-rounded (0x00463550); max armor the same
(0x004637a0). Shield regen = `ShieldRe × 0.001`, × 1.333 for behavior 5, **no** përs scale
(0x00463680). Armor regen = `ArmorRe × 0.001`, **no** 1.333, no përs scale, 0 when disabled
(0x004638e0). Neither regen sums DefaultItems; the decomp's NPC DefaultItems regen and 1.333
armor regen are its own divergences. This ×1.333 pool is the whole of the community's "bay
fighters take 75 % damage". It also applies to captured or surrendered escorts that become
behavior 5.

Re-read: outfits_special's mapping table applies ×1.333 to regen generally; OQ B7
(disassembly-level) limits it to shield regen. B7 wins.

## Batch 7 — player-facing rules: map, targeting, landing flow, HUD text, Player Info, keys

#### UI-05 · Route plotting is manual — ui_rules A1 — **DONE**
In the star map (0x004a3aa0, inner loop 0x004a4353) a plain click arms only a
**directly linked** system (mode 3 + link slot); a click elsewhere moves the selection and
clears the armed slot. Multi-hop routes are built by hand with **Shift+click**, one adjacent hop
at a time from the route tail, into a `short[0x20]` (current system + at most 31 hops).
Shift+click on a plotted hop truncates there; on the current system it resets. Clicks count
only on a latched system (visited, or one hop from a visited one), a mission target or the
current selection; anything else starts a drag-pan. Arrival pops the route head (0x004a7fc0).

#### UI-06 · Ship and stellar selections are independent; Land uses the selection — ui_rules A3 — **DONE** (implemented 2026-10-13, built and tested 2026-10-14)
With nothing selected, 0x00462db0 searches only the current system's 16 nav slots.
A slot counts when the available byte at stellar +0x44 is nonzero and flags +0x30 bit 0x1 is set.
A hypergate or wormhole (availability +0x34 masked with 0x3000) counts only when dist² is below
the fixed float at 0x00575750. That constant was not dumped, so a 1000² claim is not confirmed.
The 60-frame land block is tutorial text, not a second nearest search (Q-UI-03).

Re-read: The two selection channels staying independent matches.
The nearest-land search does not. `forgivingLanding` and `autoLanding` default off and are not this gap.

#### UI-07 · Target cycling and nearest-target commands — ui_rules A4 — **DONE**
(0x00461bd0 / 0x00461f60): cycle in **slot (spawn) order** from `current + 1`,
**no wrap** (past the last ship it clears to "No Target", and the next press starts over), with
a previous direction. Plain cycling excludes the player's escorts; the modifier cycles **only**
the squad. Filters: same system, not AI state 0x15, visible through cloak or scanner, not
untargetable (OS-12); **no range limit**. R = nearest *hostile* (threatening the player's squad,
or state 4 locked on a squad member, not disabled; 0x00462bd0); Alt+R = nearest engaged
(0x00462850); neither range-capped.

#### UI-08 · Landing request and clearance messages — ui_rules A7 — **DONE**
First Land press (0x00457580): a denied stellar beeps and shows STR# 2002 #81 /
#82 / #83 (hypergate / docking / landing denied) and clears the selection. Otherwise a request
line by `rand(3)`: 1/3 "<name> traffic control reads you" (#78; #76 stations), else "Landing
request received" (#79; #77 stations; gates #74/#75), with 1/2 chance of ", <ship>", always
ending ". Begin initial approach." (#80). Within 250 px on both axes the request is skipped.
On reaching 250 px (0x00459950): clearance by `rand(3)` (#97 / #98 / #99; stations #94–96,
gates #91–93), then `rand(2)` #100 or #101, plus " [Landing fee is <n> credits.]" (#104 + #105).
**L must be pressed again** to land. Second-press denials: too far #67/#68, too fast #71/#72,
cloaked #73, unable #84 + #87/#88 + name + #89/#90, fee unaffordable #61 + #63/#64.

#### UI-10 · Target and nav HUD panels — ui_rules A5, A6 — **DONE** (Classic HUD)
Target panel (0x0045f530): name = mission ShipName, else **përs name**, else
class name; subtitle = mission subtitle, else përs special-ship name, else **shïp Subtitle**;
status "Shield:" (#13) N %, or when shields are down "Armor:" N % **only** for shïp Flags 0x100,
else "Shields Down" (#15) / "No Shields" (#14); "Disabled" (#347) or "Waiting" (#348) for a
ShipGoal-5 ship; Flags 0x200 or përs ShieldMod < 0 suppresses the row and centres the
TargetCode; bottom right TargetCode, else "Escort" (#168) / "Fighter" (#169) under 100 t;
"No Target" (#349); planets never drawn; no hostility colour. Nav panel (0x0045e400): "Nav
System Off" (#342); "Stellar Navigation" (#343) + stellar or "No Destination" (#344);
"Hyperspace" (#345) + **next-hop** name, or "Unexplored System" (#346) below level 1, dimmed
until outside the no-jump radius with ≥ 100 fuel.

#### UI-11 · Status-bar lines, durations and HailQuote broadcasts — ui_rules A10, A15, C5, C7, C8 — **DONE** (hint chain deferred)
- One message slot (`NovaHud_ShowOverlayMessage` 0x0047e2d0) with a per-message duration in
  raw sim calls (0xf0–0x200, ≈ 5–11 s), frozen while paused, dismissable with Return (slot 6)
  or by posting an empty message; taunts and quotes only post when the bar is idle.
- Jump arrival (0x0044f3d0): with sÿst Message −1, STR# 2002 `#43 + rand(3)` + system + #48 +
  long date + "." (gate/wormhole #46/#47), plus #49 "No stellar objects present." and the
  "N fighter(s) abandoned" clause (#164/#165), 0xf0; otherwise the buoy (UI-12).
- Launch (0x00456134): `#55..#59` + stellar + #60 + date, 0xf0; a staged `Q` replaces it for
  0x1f4 (MS-18). New pilots get the travel-hint chain #22–28, #30/#31 (quirk: until reload,
  every launch shows the hyperspace hint).
- përs HailQuote (`STR ` id+4999, else STR# 7101) is broadcast for 0x1a4 with sound 1: at
  1/140 per call while the bar is idle and ≥ 0xa8c `TickCount` ticks (60 Hz, ≈ 45 s; unit
  settled by OQ A5) since that ship's last quote, gated by përs flags 0x08 / 0x0400 / 0x0800 / 0x1000–0x4000 / 0x80 (0x00433050); when a flag-0x10 përs
  turns hostile (0x00410700); and on an ambush (0x00426dd0).
- Dates use STR# 137 (abbreviated month, ordinal) with the chär prefix/suffix (0x00468450 /
  0x00468600).

#### UI-13 · Player Info window — ui_rules C2, C4, C9 — **DONE** (Tab cycling, junk count words deferred)
Opened by P (slot 0x19), Tab/Shift-Tab cycle pages, Enter/Esc/P close
(0x00499c10). Page 1 (0x0049a540) is a stat grid of STR# 2002 #251–260 and #326: pilot, date,
system, legal status (UI-14), combat rating (STR# 138), shield / armor / energy status (N/A
#396, Shields Down #15, Failed #261, jumps #239/#240 with the #262/#263 manoeuvring phrases),
ship name and class, turn rate × 30 "°/sec" (#258), accel × 2500, max speed × 100 (× 2/3 when
not strict, FL-03), grouped credits; then Expenses / Income / Net per day (#264–#266) from
escort upkeep `cost × 0.01`, dominated tribute and salaries. Pages 2–4 (0x0049c050): cargo with
count words and a free-space footer (#268/#269), extras grouped by `similar_to`, sorted by cost
descending, footer "Ship trade-in value" (#272/#273, #270), ranks sorted by Weight then Flags
0x2000 outfits (#274, #271). Jettison confirms (#291), jettisons fleet-wide non-mission cargo
and junk as floating pods, and shows #289/#290 (0x0041f330).

#### UI-14 · Legal-status labels — ui_rules C3 — **DONE** (reads the EC-02 seam)
`NovaUi_DrawSystemFactionConflictStatus` 0x00468d90 (Player Info, main menu, map),
from R = the per-system reputation and T = the system government's CrimeTol (government 0 when
ungoverned), STR# 134 entry level + 1: R = 0 "No Record"; 0 > R ≥ −T "No Convictions"; then
thresholds −T, −4T, −16T, −64T, −256T, −1024T, −4096T (Minor Offender … Public Enemy);
0 < R ≤ 4T "Citizen", then 4T, 16T, 64T, 256T, 1024T (Good … Virtuous Citizen). Overrides: among
the **first 3** nav slots (quirk), any dominated usable stellar gives "Military Dictator"
(some) or "Military Governor" (all); a xenophobic government shows "N/A" (#396), as does a
system with no usable destination in the info window.

#### UI-15 · Default key bindings and missing commands — ui_rules A11, C10 — **DONE** (map cycles; Caps Lock 2× mode done)
Defaults from 0x004b4400 (DIK set-1 codes; meanings from the decomp labels):
L-Ctrl fire secondary, W next secondary (Shift back), S clear secondary, Y hail, L land, Return
dismiss message, A face target, N clear target/nav, M map, backquote target cycle (Shift back),
R nearest hostile (Alt nearest engaged), H hyperspace mode / re-arm from route, \ destination
cycle without the map (Shift back), J jump, B board, Alt-X eject, Alt-− self-destruct, Z
afterburner, P Player Info, I mission info, E escorts, F/D/V/C escort commands, Caps Lock 2×
mode. The map takes Tab/\ to cycle adjacent destinations (0x004a7710).

#### UI-18 · Star-map drawing and panels — ui_rules A12 — **DONE**
Labels for visited systems only (zoom-gated) plus the selection; links radiate
only **from** visited systems; marker colours (0x00466260): unvisited dark grey, no usable port
light grey, any dominated stellar orange, any landable blue, forbidden with rep ≥ 0 orange,
forbidden with rep < 0 red (no yellow "neutral"); political borders toggled by Show/Hide Borders
(STR# 150 #56/#57, persisted); buttons Show Borders, Clear Route, Find (#60, prefix search over
visited systems), −, +, Done; status bar "Ports:" (#309), "Navigation Hazards:" (#311: asteroid
< 4 sparse / < 7 moderate / dense, interference < 34 / < 67, murk < 31 / < 61, "gravity shear"
when any stellar has +0x46c) and date; side panel Current/Selected/Destination System
(#337–339), Government (#325), Legal Status (#326, UI-14), Goods Traded (#327), Services
(#328–331), "<Unknown>" (#310) below level 2.

#### OS-05 · Radar, IFF and density scanner — **DONE**
Each radar refresh (≥ 250 ms) shows `ppat` static over the whole scope (no
contacts) with probability `clamp(sÿst.Interference − clamp(Σ ModType 24 × owned, −100, 100),
0, 100) %` (0x0045d030, 0x0046abb0). There is **no range reduction**, and AI is unaffected.
Without IFF (ModType 14) every blip is DimRadar and only the selected target blinks
BrightRadar. With IFF the panel is black and colour-coded (player cyan, disabled grey, threat
red, squad green, others blue; stellars by gate rank/rep, wormhole dark cyan, dominated green,
friendly yellow, below MinStatus orange/red, uninhabited grey). The density scanner (ModType 13)
is read **only** by the radar: ships ≥ 100 t draw as a 3×3 box (0x0045d600).

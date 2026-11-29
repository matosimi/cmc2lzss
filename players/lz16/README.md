# LZSS players (Atari 6502)

These players decode the `.lz16` streams written by `cmc2lzss` and write the POKEY registers
once per update. They are in MADS syntax.

| Source | Streams | POKEYs | Input file (`ins` line) | Use for |
|---|---|---|---|---|
| `player18.asm` | 18 (+1 with `PHASE`) | two, one stream per register | `msx\*.lz16`, one `ins` per part | stereo, 18 streams, several parts |
| `player_il.asm` | 9 (+1 with `PHASE`) | two, rows alternate | `song_il.lz16` | stereo, interleaved |
| `player_mono.asm` | 9 | one, or pseudo stereo with `PSEUDO = 1` | `song.lz16` | mono and DMC, optional pseudo stereo |

## Compile

Requires the MADS assembler (`mads.exe`). Run from this folder:

```powershell
mads player18.asm -o:player18.xex
mads player_il.asm -o:player_il.xex
mads player_mono.asm -o:player_mono.xex
```

The file named in each `ins` line must exist next to the source. Copy or rename the `cmc2lzss` output
to that name, or change the `ins` line. `player18.asm` takes one `ins` per song part (see
[Songs table](#songs-table-player18asm)). The file names in the `ins` lines are relative to this folder.

Change the constants at the top of the source and assemble again for another setting.
The `.xex` runs in Altirra or on hardware.

## Matching the player to the `cmc2lzss` output

| `cmc2lzss` output | Player | Settings |
|---|---|---|
| `*_18.lz16` | `player18.asm` | `UPD = 2` for CMS/DMC double mode |
| `*_18_phase.lz16` | `player18.asm` | `PHASE = 1`, `UPD = 2` |
| `*_il.lz16` | `player_il.asm` | `UPD = 2` for CMS/DMC double mode |
| `*_il_phase.lz16` | `player_il.asm` | `PHASE = 1`, `UPD = 2` |
| `*_s0_N.lz16` (mono module) | `player_mono.asm` | `UPD = 2` for CMC/DMC double mode |

`UPD` must match the capture: `cmc2lzss` prints `build the players with UPD = 2` (or `UPD = 1`) in its report.
With `rate=1` the capture has one row per frame, so use `UPD = 1`.

## Constants

| Constant | Meaning |
|---|---|
| `UPD` | updates per VBI (1 or 2). Each update decodes one row per stream (`player_il`: a base row and a stereo row). |
| `PHASE` | 1 when the stream has the STIMER reset flag (`mono-safe=phase`). Adds one stream and writes `STIMER` on both POKEYs when the flag is set. |
| `PSEUDO` | `player_mono` only. 1 writes the same 9 values to POKEY 2, delayed by one frame (`UPD` rows). |
| `NCH` | number of streams (derived from `PHASE` in the stereo players). |

With `UPD = 2`, the stereo-interleaved and mono players wait about 15 scanlines (`vcpause`) between the two updates
of a frame. `player_il` lets you change this with SELECT/START and shows the value and the stream address on screen.

## Differences between the three sources

**`player18.asm`** — 18 streams, one per register of both POKEYs.
- Each update decodes all 18 streams and writes `$D200..$D208` and `$D210..$D218` together (`output_regs`).
- Skip header: 3 bytes (17 flags, channels 17..1).
- `PHASE` adds stream 18 and resets both dividers with `STIMER` at `$D209` / `$D219`.
- Largest of the three files: 18 history buffers of 256 bytes.

**`player_il.asm`** — 9 streams, two rows per update.
- Row 2k is the base POKEY (`out_base`), row 2k+1 is the stereo POKEY (`out_ext`). `decode_update` decodes and writes both.
- Writes SKCTL on both POKEYs at init (`mva #$03 $d20f`).
- Skip header: 1 byte (8 flags).
- `PHASE` stores the reset flag in stream 9 of the base rows.
- Has a small on-screen UI: SELECT/START adjusts the vcount delay between updates, and the stream address is shown.
- The stream's first row is written at init; the first stereo row is decoded right after.

**`player_mono.asm`** — 9 streams, one POKEY by default.
- `PSEUDO = 0`: writes only `$D200..$D208`.
- `PSEUDO = 1`: also writes `$D210..$D218`. The values are the ones written to POKEY 1 `UPD` rows earlier:
  `hist0` for `UPD = 1`, `hist0` and `hist1` for `UPD = 2`. At init both POKEYs get the initial values.
- No `PHASE` option (mono has no second POKEY to reset).
- No on-screen UI; the program loops from the start when the song ends (`jmp start`).

Common to all three: the same LZSS decoder as `playlzs16.asm` (8-bit offset, 8-bit length, min length 1), and the
same entry points (`$0600` `init_song`, `$0603` `play_frame`). `player_il` and `player_mono` end at `song_end` and restart
the same song. `player18.asm` plays its songs table (below).

## Songs table (`player18.asm`)

`player18.asm` plays one or more song parts in a chain. The `songs` table has 5 bytes per part:
start address (word), end address (word), and the index of the next part times 5.

```
songs   dta a(msx.ingame,msx.ingame2),5      ; part 0: play ingame, then part 1
        dta a(msx.ingame2,msx.ingame_end),5  ; part 1: loops itself forever
```

- Playback starts at part 0 (`songs+0`).
- When a part's stream reaches its end address, the next part is started (`init_song` with X = the next part's offset).
- A part whose next index is its own index loops forever.
- Each part is a separate `.lz16` file (one `ins` per part, in a `.local msx` block):

```
.local msx
ingame     ins 'msx\JKO9_s2_phase_0_18_phase.lz16'
ingame2    ins 'msx\JKO9_s2_phase_1_18_phase.lz16'
ingame_end
.endl
```

Entry point `init_song` takes **X = the part's offset in `songs`** (0, 5, 10, ...). The main loop calls it with
X = 0 at start, and with the stored next offset at each part end. Each part's skip header is read at the start of its
part, and init writes the part's first row, so consecutive parts play without a gap.

The `.lz16` of each part is the `cmc2lzss` output of one subsong, in the same order as the table: see the
console report, which lists the subsongs and their order. Build all parts with the same `PHASE` and `UPD`.

## Test harness

```
cmc2lzss --test-player <player.xex> <values-per-row> <get_byte-hex> <songs-hex> <updates-per-frame> <part0.sap> [part1.sap ...]
```

Runs the player in the 6502 core and plays its songs table. Part `k` of the table is checked against the `k`-th `.sap`
file (the same subsong that was written as the part's `.lz16`). The harness plays four parts in the chain
(for an intro + loop song: intro, loop, loop, loop) and checks every update, and that each part's stream ends exactly
at its end address. Only the 18-value (`player18`) players are supported.

Addresses come from `player18.lst`: `get_byte` (the stream pointer is its operand) and `songs`. Example:

```powershell
cmc2lzss --test-player player18.xex 18 0x3D87 0x3D7D 2 GEARS_s0_phase_0.sap GEARS_s0_phase_1.sap
```

The harness only reads the table from memory; it does not check the `ins` lines, so the `.sap` order must match the table.


# LZSS players (Atari 6502)

These players decode the `.lz16` streams written by `cmc2lzss` and write the POKEY registers
once per update. They are in MADS syntax. All three play a `songs` table of parts and can play
sound effects (see below).

| Source | Streams | POKEYs | Part files (`ins` lines) | Use for |
|---|---|---|---|---|
| `player18.asm` | 18 (+1 with `PHASE`) | two, one stream per register | one `*_18.lz16` per part | stereo, 18 streams |
| `player_il.asm` | 9 (+1 with `PHASE`) | two, rows alternate | `song_il_0.lz16`, `song_il_1.lz16` | stereo, interleaved |
| `player_mono.asm` | 9 | one, or pseudo stereo with `PSEUDO = 1` | `song_0.lz16`, `song_1.lz16` | mono and DMC, optional pseudo stereo |

## Compile

Requires the MADS assembler (`mads.exe`). Run from this folder:

```powershell
mads player18.asm -o:player18.xex -l:player18.lst
mads player_il.asm -o:player_il.xex -l:player_il.lst
mads player_mono.asm -o:player_mono.xex -l:player_mono.lst
```

The listing (`-l:`) is only needed for the test harness. Each file named in an `ins` line must exist
next to the source: copy or rename the `cmc2lzss` output to that name, or change the `ins` line.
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
With `rate=1` the capture has one row per frame, so use `UPD = 1`. All parts of a song must use the same
`UPD` and `PHASE`.

## Songs table

A song is a chain of parts. Each part is one `.lz16` (one subsong of the `cmc2lzss` report), included with
`ins` in a `.local msx` block. The `songs` table has 5 bytes per part: start address, end address, and the
offset of the next part (index x 5).

```
.local msx
ingame      ins 'GEARS_s0_0_18.lz16'     ; part 0
ingame2     ins 'GEARS_s0_1_18.lz16'     ; part 1
ingame_end
.endl

songs   dta a(msx.ingame,msx.ingame2),5      ; part 0: play once, then part 1
        dta a(msx.ingame2,msx.ingame_end),5  ; part 1: next is itself, so it loops forever
```

How a part starts:

1. When the stream pointer reaches the part's end address, `song_finished` is set to 0.
2. The first update of the next frame sees `song_finished = 0` and runs `init_song` (X = `next_idx`)
   instead of decoding. `init_song` reads the part's header and start values and writes row 0.
3. The next update decodes row 1, and so on.

`start` does the same for the first part: it sets `next_idx` to the first part's offset (0, 5, 10, ...)
and `song_finished = 0`. Because every part starts on the first update of a frame, the update pairs
(`UPD = 2`) never shift at a part change or a loop. This needs `.lz16` files from `cmc2lzss` 1.01 or later
(whole frames per part, row 0 stored once).

`init_song` (`$0600`) takes **X = the part's offset in `songs`**; `play_frame` (`$0603`) plays one frame.

## Constants

| Constant | Meaning |
|---|---|
| `UPD` | updates per VBI (1 or 2). Each update decodes one row per stream (`player_il`: a base row and a stereo row). |
| `PHASE` | 1 when the stream has the STIMER reset flag (`mono-safe=phase`). Adds one stream and writes `STIMER` on both POKEYs when the flag is set. |
| `PSEUDO` | `player_mono` only. 1 writes the same 9 values to POKEY 2, delayed by one frame (`UPD` rows). |
| `NCH` | number of streams (derived from `PHASE` in the stereo players). |
| `SFX` | 1 = sound effects (`sfx.asm`, `sfx_data.asm`), 0 = none. |
| `SFX_CH` | channel 1..4 used by the effects. |
| `SFX_POKEY` | 1 = base POKEY, 2 = stereo POKEY, 3 = both. `player_mono`: 2 and 3 need `PSEUDO = 1`. |
| `SFX_DEMO` | 1 = the main loop starts effect 0 and 1 alternately every 100 frames (for testing). |

With `UPD = 2`, the players wait about 15 scanlines (`vcpause`) between the two updates of a frame.
`player_il` lets you change this with SELECT/START and shows the value and the stream address on screen.

## Sound effects

One effect plays at a time, on channel `SFX_CH` of the POKEYs in `SFX_POKEY`. The code is in
`sfx.asm` and the data in `sfx_data.asm`; both are included by the three players (`SFX = 1`).

**Data** (`sfx_data.asm`): two arrays with one value per frame, AUDF in `sfxf` and AUDC in `sfxc`.
Each effect ends with `$ff` in both arrays, and both arrays have the same layout. `sfxs` holds the
start offset of each effect; the effect number is its index.

```
sfxf
sfx0f   dta 40,36,32,28,24,20,16,12,8,$ff       ; effect 0, AUDF
sfx1f   dta 12,12,12,20,20,20,30,30,$ff         ; effect 1, AUDF
sfxc
        dta $af,$af,$ae,$ae,$ac,$aa,$a8,$a6,$a4,$ff   ; effect 0, AUDC
        dta $af,$af,$af,$af,$af,$af,$ae,$ae,$ff       ; effect 1, AUDC
sfxs    dta b(sfx0f-sfxf), b(sfx1f-sfxf)
```

Each array can be at most 256 bytes, and `$ff` cannot be used as an AUDF value of an effect.

**Calls** from your program:

```
    ldx #1
    jsr sfx_start       ; start effect 1 (replaces an effect that is playing)
    jsr sfx_stop        ; stop it; the music gets the channel back
```

**How it plays:**

1. Once per frame, at the start of `play_frame`, `sfx_step` takes the next AUDF/AUDC of the effect.
2. Each update decodes the music row as usual.
3. Just before the write, the effect's AUDF/AUDC replace the music values of channel `SFX_CH`,
   all registers are written once, and the music values are put back.

With `UPD = 2` both updates of a frame use the same effect values; only the music changes on the
second update. When no effect plays, the channel plays the music.

The effect's pitch depends on the music's AUDCTL for that channel (1.79 MHz clock, joined channels,
15 kHz base). Pick a channel the song does not join or clock differently, or write the effect's AUDF
for that setting.

In `player_mono` with `PSEUDO = 1`, the effect on POKEY 2 is not delayed: it goes into the delayed
music row that POKEY 2 plays.

## Differences between the three sources

**`player18.asm`** — 18 streams, one per register of both POKEYs.
- Each update decodes all 18 streams and writes `$D200..$D208` and `$D210..$D218` together (`output_regs`).
- Skip header: 3 bytes (17 flags, channels 17..1).
- `PHASE` adds stream 18 and resets both dividers with `STIMER` at `$D209` / `$D219`.
- Largest of the three: 18 history buffers of 256 bytes.

**`player_il.asm`** — 9 streams, two rows per update.
- Row 2k is the base POKEY, row 2k+1 is the stereo POKEY. `decode_update` decodes and writes both.
- `init_song` is a whole update: it writes base row 0 and decodes and writes stereo row 0.
- Skip header: 1 byte (8 flags), 2 bytes with `PHASE`.
- `PHASE` stores the reset flag in stream 9 of the base rows.
- A small on-screen UI: SELECT/START changes `vcpause`, and the stream address is shown.

**`player_mono.asm`** — 9 streams, one POKEY by default.
- `PSEUDO = 0`: writes only `$D200..$D208`.
- `PSEUDO = 1`: also writes `$D210..$D218`. The values are the ones written to POKEY 1 `UPD` rows earlier:
  `hist0` for `UPD = 1`, `hist0` and `hist1` for `UPD = 2`. At each part start both POKEYs get the start values.
- No `PHASE` option (mono has no second POKEY to reset).

Common to all three: the same LZSS decoder as `playlzs16.asm` (8-bit offset, 8-bit length, min length 1),
the `songs` table, and the entry points `$0600` `init_song` and `$0603` `play_frame`.

## Test harness

```powershell
cmc2lzss --test-player player18.xex 18 <get_byte> <songs> 2 GEARS_s0_0.sap GEARS_s0_1.sap wav=player.wav
```

Runs the player in the emulator, plays 4 parts of its `songs` table the way its main loop does, checks every
update against the `.sap` of each part, and (with `wav=`) writes the player's sound. `player18.lst` must be next
to the `.xex`; take `get_byte` and `songs` from it. Only `player18.asm` is supported.
See [docs/testing.md](../../docs/testing.md) for the details, the reference sound and comparing WAV files.

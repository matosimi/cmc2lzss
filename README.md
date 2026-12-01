# cmc2lzss - CMC / CMS / DMC to POKEY streams

`cmc2lzss` plays an Atari music module in an emulated Atari (the ASAP 6502 core), records every
POKEY register write, and writes the result as:

- a **SAP-R text file** (`.sap`): one row per player update, the register values of that update;
- an **LZSS stream** (`.lz16`): the same rows compressed in the lzss-sap format, read by the
  6502 players in [players/lz16](players/lz16/README.md).

It supports the Chaos Music Composer family: **CMC**, **CMS** (SDCMC stereo), **DMC** (dual mono CMC)
and **CM3**. Stereo modules are written as two POKEYs, either as 9 interleaved streams or as
18 separate streams. Loops and repeated blocks are found in the capture and written as subsongs
(parts), with a playback order printed on the console.

It can also run a built player in the emulator, check it against the `.sap` rows, and write the
sound to WAV, so you can listen to the player and to the reference side by side.

## Build

Requires the .NET 10 SDK.

```powershell
dotnet build -c Release
```

The program is `bin\Release\net10.0\cmc2lzss.exe`. Without installing, use
`dotnet run -c Release -- <arguments>`. Run `cmc2lzss -h` for the full usage.

## Quick start

```powershell
# 1. Convert: one .sap and one .lz16 per part, and the sound of the result, into folder build
cmc2lzss GEARS.CMS out=build seconds=120 mode=18 wav=gears.wav

# 2. Assemble a player (copy the .lz16 files to the names in its ins lines first)
cd players\lz16
mads player18.asm -o:player18.xex -l:player18.lst

# 3. Check the player and write its sound (addresses from player18.lst, see below)
cmc2lzss --test-player player18.xex 18 0x3DAF 0x3DA0 2 ..\..\build\GEARS_s0_0.sap ..\..\build\GEARS_s0_1.sap wav=player.wav

# 4. Write the reference sound of the same parts, and compare
cmc2lzss --render-sap ref.wav 2 0,1,1,1 ..\..\build\GEARS_s0_0.sap ..\..\build\GEARS_s0_1.sap
cmc2lzss --compare-wav player.wav ref.wav 20
```

Listen to `build\gears.wav` to hear what the players will play. Steps 3 and 4 are optional.
See [docs/testing.md](docs/testing.md) for how they work and how to read the results.

## What's new in 1.01

- **No duplicate first row.** Each part holds whole frames (`UPD` x frames rows). Row 0 is the
  first update of the part (written by `init_song`), and the next update decodes row 1.
  Regenerate `.lz16` files made with 1.0: they store row 0 twice.
- **Skipped streams** are listed per `.lz16`, by register name (`AUDC3`, `AUDCTL_R`, ...).
- **Players** (`player18`, `player_il`, `player_mono`) play a `songs` table of parts. A new part starts
  in the first update of a frame, so the update pairs (`UPD = 2`) stay in place at every part change and loop.
- **Test harness** follows the player's own part change, and can write the player's sound (`wav=`).
- **`wav=FILE`** on the conversion writes the sound of the converted song: the parts in playback
  order, the loop body twice, at the module's speed, including the `mono-safe=phase` resets.
- **New commands:** `--render-sap` (reference sound) and `--compare-wav` (compare two WAV files).

## Output files

For each part `N` of a module, named `<module>_s<song>[_<mono-safe>]_<N>`:

| File | Content |
|---|---|
| `.sap` | raw SAP-R file, one row per update. Header `AUTHOR "cmc2lzss:stereo18 2xVBI detune"` (layout, updates per frame, mono-safe), at most 30 characters; `NAME "<original file name>"` |
| `.lz16` (no suffix) | mono: 9 streams |
| `_il.lz16` | stereo, interleaved: 9 streams, base and stereo rows alternate |
| `_18.lz16` | stereo, 18 streams |
| `_il_phase.lz16`, `_18_phase.lz16` | as above with the `mono-safe=phase` reset flag stream |
| `<FILE>.wav` (with `wav=FILE`) | one file for the whole song: 44.1 kHz, 16-bit, stereo (left = base POKEY, right = stereo POKEY; mono modules on both) |

The console report per `.lz16` (the `skipped` line comes first, then its file):

```text
skipped  : 4 of 18 streams: 5 AUDC3 (constant $00), 8 AUDCTL (constant $28), 14 AUDC3_R (constant $00), 17 AUDCTL_R (constant $28)
lz16     : build\GEARS_s0_1_18.lz16  367 bytes from 2880 raw (12.7%), stereo 18 streams, round trip OK
```

A skipped stream never changes in that part, so only its value is stored. `_R` is the stereo POKEY;
an interleaved stream carries both (`AUDC3/AUDC3_R`). After the parts, the report prints the playback
order and the total size of all parts per format:

```text
composition (playback order):
  intro: subsong 0 x1
  intro: subsong 1 x3
  ...
whole song (all subsongs together, bytes as the players read them):
  stereo, 18 streams            : 9318 from 204480 raw = 4.6%, saving 95.4%
```

## Testing and listening

| Command | What it does |
|---|---|
| `<module> ... wav=f.wav` | Writes the sound of the converted song (parts in playback order, loop twice) |
| `--test-player <xex> 18 <get_byte> <songs> <UPD> <part.sap ...> [wav=f.wav]` | Runs the player in the emulator, checks every update of every part against its `.sap`, optionally writes the player's sound |
| `--render-sap <out.wav> <UPD> <sequence> <part.sap ...>` | Writes the reference sound of the `.sap` rows, parts in the given order (`0,1,1,1`) |
| `--compare-wav <a.wav> <b.wav> [block-ms]` | Compares two WAV files: level, and the loudness envelope (correlation, time offset) |

Find `get_byte` and `songs` in the player listing:

```powershell
Select-String -Path player18.lst -Pattern 'get_byte$','songs   dta'
```

Limits: only the 18-value player (`player18`) can be tested; `--render-sap` has no `mono-safe=phase`
resets (`wav=` on the conversion has them); the harness starts at the first entry of the `songs` table.
Details in [docs/testing.md](docs/testing.md).

## Notes

- `rate=auto` (default) captures one row per player update for CMS and DMC. Those players run twice
  per frame in double mode, so the players need `UPD = 2`. Use `rate=1` only with `UPD = 1` players;
  it drops half of the writes of double-mode modules.
- `mono-safe=detune` and `mono-safe=phase` fix left and right voices on the same pitch cancelling
  when the channels are mixed to mono. See the help text for details.

## Usage (`cmc2lzss -h`)

```text
cmc2lzss - converts Atari CMC / CMS (SDCMC) / DMC / CM3 modules into POKEY register streams.
       version 1.01
       Writes SAP-R text files (.sap) and LZSS streams (.lz16) for the players in players/lz16.

USAGE
  cmc2lzss <module> [name=value ...]
  cmc2lzss -h | --help
  cmc2lzss --test-player <player.xex> <values-per-row> <get_byte-hex> <songs-hex> <updates-per-frame> <part0.sap> [part1.sap ...] [wav=file.wav]
  cmc2lzss --render-sap <out.wav> <updates-per-frame> <sequence> <part0.sap> [part1.sap ...]
  cmc2lzss --compare-wav <a.wav> <b.wav> [envelope-block-ms]

OPTIONS  (name=value, in any order; plain values after the module also work, in the order below)
  song=N          song index in the module, 0..999. Default 0.
  seconds=N       seconds of music to capture, 1..36000. Default 600.
                  Loops are only found inside this capture.
  out=DIR         output folder (created if missing). Default . (current folder).
  minblock=S      shortest repeated block accepted, in seconds. Default 0.5.
  mode=M          stereo modules only. Mono modules ignore it.
                    both        write both stereo layouts (default)
                    interleave  9 streams, left and right rows alternate  -> _il.lz16
                    18          18 streams, left and right in own streams -> _18.lz16
  rate=R          auto (default): CMS and DMC = one row per player update (two per frame
                  in double mode); other formats = one row per frame.
                    1           always one row per video frame. Use with UPD = 1 players.
  mono-safe=X     stereo modules only. Fixes left/right voices on the same pitch cancelling
                  when the two channels are mixed to mono.
                    off         no change (default)
                    detune      nudge the right voice's AUDF by +/-1 while it clashes.
                                Players need no change. Voices with AUDF below 8 are kept.
                    phase       extra stream with a reset flag; the players write STIMER on
                                both chips when the clashing pitches change. Build the players
                                with PHASE = 1 and use the *_phase.lz16 files.
  wav=FILE        also write the sound of the converted song (WAV, 44.1 kHz, 16-bit stereo):
                  the parts in playback order, the loop body twice, at the module's frame
                  rate, with the phase resets. A relative path is inside the out folder.

OUTPUT  per subsong N, named <module>_s<song>[_<mono-safe>]_<N>:
  .sap            raw SAP-R file, one row per update (for lzss-sap and --test-player).
                  Header: SAP, AUTHOR "cmc2lzss:" + "stereo18" or "mono9", then " 2xVBI"
                  (two updates per frame: double-mode CMS and DMC) or " 1xVBI", then " detune"
                  or " phase". AUTHOR is cut to 30 characters. NAME is the full original file name.
  .lz16           LZSS stream for the player. Suffix: _18, _il, _18_phase or _il_phase.
                  Each part is whole frames (UPD x F rows). Row 0 is the first update of the part,
                  written by init_song; the next update decodes row 1. No row is stored twice.
                  The console prints the skipped (constant) streams of each .lz16 by register name.
  The console report lists the subsongs and the playback order: intro once, then the loop
  body, which repeats forever (if a loop was found).

EXAMPLES
  cmc2lzss GEARS.CMS
      Everything at default: both stereo layouts, 600 s, current folder.

  cmc2lzss GEARS.CMS mono-safe=phase
      Phase fix for mono playback. Build the players with PHASE = 1 and use the *_phase files.

  cmc2lzss GEARS.CMS out=build seconds=120 mode=18
      Only the 18-stream layout, 120 s of music, into folder build.

  cmc2lzss JKO9.CMS song=2 out=build mode=18 wav=jko9.wav
      Also writes build\jko9.wav: the intro, then the loop body twice, as the players play it.

  cmc2lzss CYBER.CMS song=2 rate=1
      Song 2, one row per video frame (for double-mode CMS with UPD = 1 players).

  cmc2lzss CYBER.CMS mono-safe=detune seconds=60
      Detune fix for the first 60 seconds.

  cmc2lzss --test-player players\lz16\player18.xex 18 0x3DAF 0x3DA0 2 GEARS_s0_0.sap GEARS_s0_1.sap wav=player.wav
      Runs a built player in the 6502 core and plays its songs table: each part is checked
      against the .sap of the same table entry (entry 0 = first .sap). 0x3DAF is get_byte and
      0x3DA0 is songs, from player18.lst (must be next to the .xex). 2 = updates per frame.
      wav= also writes the sound the player makes.

  cmc2lzss --render-sap ref.wav 2 0,1,1,1 GEARS_s0_0.sap GEARS_s0_1.sap
      Reference sound of the .sap rows, parts played in the order 0,1,1,1. Use files
      without mono-safe=phase (the STIMER resets are not in the .sap).

  cmc2lzss --compare-wav player.wav ref.wav 20
      Compares two WAV files: levels, and the loudness envelope in 20 ms blocks
      (correlation, time offset, level difference).

EXIT CODES
  0  done          1  usage or option error
  2  loop layout did not verify against the capture
  3  --test-player: mismatch, or a part's stream not consumed exactly at its end
```

## License

This project is licensed under the GNU General Public License, version 2 (see [LICENSE](LICENSE)).
It includes a copy of the ASAP 6502 core, which is GPL version 2 or later, so the combined program is GPL.
The LZSS encoder and decoder are ports of lzss-sap, which is MIT licensed; the MIT terms are compatible with the GPL.

## References

- **lzss-sap** by Daniel Serpell (dmsc): LZSS compressor and the 6502 `playlzs16` player that the `.lz16` format follows.
  https://github.com/dmsc/lzss-sap (MIT License, Copyright (c) 2020 Daniel Serpell)
- **ASAP** (Another Slight Atari Player) by Piotr Fusik: the 6502 emulation core, plus the embedded CMC and CMS players (CMC/DMC players by Marcin Lewandowski, CMS player by David Spilka). It is the source of the POKEY capture core and of the POKEY sound model used for the WAV files,
  GNU GPL version 2 or later. Project home: https://asap.sourceforge.net/

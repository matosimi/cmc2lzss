;
; LZSS compressed player - mono (9 streams, one POKEY) with optional pseudo stereo
; --------------------------------------------------------------------------------
;
; Plays the 9-stream files written by SapRExport for mono modules (*_s0_N.lz16).
;   streams 0..8 -> POKEY 1 ($D200..$D208), decoded and written every update
;
; PSEUDO = 0 : mono. Only POKEY 1 is written.
; Sound effects (SFX = 1, see sfx.asm): one effect at a time on channel SFX_CH of the POKEYs in
; SFX_POKEY, merged into the music values just before each write.
;
; PSEUDO = 1 : pseudo stereo. POKEY 2 ($D210..$D218) gets the same 9 values, delayed by one
;              frame. The delay is UPD rows: 1 row for UPD = 1, and 2 rows for UPD = 2 (double
;              mode, one frame = two rows). The buffers hist0 / hist1 hold the last rows.
;              At init both POKEYs get the initial values, so the first frame is not silent.
;
; Uses the same LZSS format as playlzs16.asm (8-bit offset, 8-bit length, min length 1),
; with 9 history buffers of 256 bytes and a 1-byte skip header (8 flags, channels 8..1).
;
; Songs: the "songs" table lists song parts, 5 bytes each (same as player18.asm):
;   start address, end address (word), index of the next part * 5
; Playback starts at songs+0. When a part ends, the next part is started in the first update of
; the next frame (init_song is run by decode_update, not as a separate call). A part whose next
; index is its own index loops forever.
;
; Entry points:
;   $0600  init_song   X = songs offset of the part to start (0, 5, 10, ...). Writes row 0 of the part.
;   $0603  play_frame  (one frame, call once per VBI)
;
; Build (MADS). The .lz16 files are included from this folder:
;   mads player_mono.asm -o:player_mono.xex
; Settings are the two constants below. For a different setting, change the value and assemble again.

; UPD = updates per VBI: 1 for one row per frame CMC, 2 for double-mode DMC (default).
UPD = 2

; PSEUDO = 0 mono, PSEUDO = 1 pseudo stereo (POKEY 2 gets the values UPD rows late).
PSEUDO = 1

; SFX = 1: sound effects (sfx.asm, data in sfx_data.asm), merged into the music before each write.
; On POKEY 2 (PSEUDO = 1) the effect is not delayed: it is merged into the delayed music row.
SFX       = 1
SFX_CH    = 4               ; channel 1..4 used by the effects
SFX_POKEY = 3               ; 1 = base POKEY, 2 = POKEY 2 (needs PSEUDO = 1), 3 = both
SFX_DEMO  = 1               ; 1 = the main loop starts effect 0 / 1 every 100 frames
SFX_REG   = (SFX_CH-1)*2    ; register index of the channel's AUDF (AUDC = SFX_REG+1)

    .if SFX
    .if PSEUDO = 0
    .if SFX_POKEY & 2
    .error "SFX_POKEY 2 or 3 needs PSEUDO = 1 (POKEY 2 is not written)"
    .endif
    .endif
    .endif

POKEY  = $D200
POKEY2 = $D210
NCH    = 9

    org $0600
    jmp init_song
    jmp play_frame

    org $80
chn_copy    .ds NCH
chn_pos     .ds NCH
skip_flag   .ds NCH
bptr        .ds 2
cur_pos     .ds 1
bit_data    .ds 1
upd_cnt     .ds 1
hbyte       .ds 1
bitcount    .ds 1
hch         .ds 1
song_end_lo .ds 1         ; end address of the current part
song_end_hi .ds 1
next_idx    .ds 1         ; songs offset of the part that follows the current one
song_finished .ds 1       ; 1 = playing a part, 0 = the next update starts the next part

    org $2000
buffers
    .ds 256 * NCH
outbuf
    .ds NCH
    .if PSEUDO
hist0
    .ds NCH                ; values of the previous update
hist1
    .ds NCH                ; values of the update before that (used with UPD = 2)
    .endif

; Song parts (one .lz16 per part, same layout as player18.asm)
.local msx
ingame      ins 'song_0.lz16'
ingame2     ins 'song_1.lz16'
ingame_end
.endl

songs   dta a(msx.ingame,msx.ingame2),5
        dta a(msx.ingame2,msx.ingame_end),5

;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;
; Read next byte of the stream into A (song_ptr = get_byte+1)
;
get_byte
    lda $1000             ; absolute (3 bytes): operand is replaced by song_ptr
    inc song_ptr
    bne gb_skip
    inc song_ptr+1
gb_skip
    rts
song_ptr = get_byte + 1

;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;
; Write outbuf[0..8] to POKEY 1, and to POKEY 2 when PSEUDO = 1. With SFX the effect's AUDF/AUDC
; replace the music values of channel SFX_CH first, so each register is written once.
;
output_regs
    .if SFX
    .if SFX_POKEY & 1
    lda sfx_on
    beq or_go
    mva outbuf+SFX_REG sfx_sv       ; saved, put back after the write
    mva outbuf+SFX_REG+1 sfx_sv+1
    mva sfx_f outbuf+SFX_REG
    mva sfx_c outbuf+SFX_REG+1
or_go
    .endif
    .endif

    ldx #8
or_base
    lda outbuf,x
    sta POKEY,x
    dex
    bpl or_base

    .if SFX
    .if SFX_POKEY & 1
    lda sfx_on
    beq or_back                     ; restore before the music row goes into the history
    mva sfx_sv outbuf+SFX_REG
    mva sfx_sv+1 outbuf+SFX_REG+1
or_back
    .endif
    .endif

    .if PSEUDO
    .if SFX
    .if SFX_POKEY & 2
    ; The delayed row written to POKEY 2 below is replaced by the history shift right after
    ; the write, so the effect can go into it directly (it does not stay in the history).
    lda sfx_on
    beq or_ps
    .if UPD=1
    mva sfx_f hist0+SFX_REG
    mva sfx_c hist0+SFX_REG+1
    .else
    mva sfx_f hist1+SFX_REG
    mva sfx_c hist1+SFX_REG+1
    .endif
or_ps
    .endif
    .endif
    .if UPD=1
    ; POKEY 2 gets the previous row, this row goes into hist0
    ldx #8
ps_1
    lda hist0,x
    sta POKEY2,x
    lda outbuf,x
    sta hist0,x
    dex
    bpl ps_1
    .else
    ; POKEY 2 gets the row from two updates ago (one frame); the history shifts by one row
    ldx #8
ps_2
    lda hist1,x
    sta POKEY2,x
    lda hist0,x
    sta hist1,x
    lda outbuf,x
    sta hist0,x
    dex
    bpl ps_2
    .endif
    .endif
    rts

;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;
; Song initialization, called from decode_update in the first update of a part.
; X = songs offset of the part. Its first update is row 0 (written here).
;
init_song
	mva #$03 $d20f	;skctl init
	.if PSEUDO
	sta $d21f
	.endif
    ; X = songs offset of the part to start. Read its fields before X is reused.
    lda songs,x
    sta song_ptr
    lda songs+1,x
    sta song_ptr+1
    lda songs+2,x
    sta song_end_lo
    lda songs+3,x
    sta song_end_hi
    lda songs+4,x
    sta next_idx
    lda #1
    sta song_finished

    ; Skip flags: 1 header byte, bit k -> channel 8-k, LSB first.
    ; get_byte advances song_ptr, so the stream data follows the header.
    lda #NCH-1
    sta hch
hdr_byte
    jsr get_byte
    sta hbyte
    lda #8
    sta bitcount
hdr_bit
    lsr hbyte             ; C = next flag
    lda #0
    adc #0                ; A = C
    ldx hch
    sta skip_flag,x
    dec hch
    beq hdr_done          ; channel 0 never has a flag
    dec bitcount
    bne hdr_bit
    jmp hdr_byte
hdr_done

    ; Initial values, channels 8..0. Each one goes to outbuf and to ring slot 255.
    lda #>buffers
    sta bptr+1
    lda #0
    sta bptr
    ldx #NCH-1
init_ch
    jsr get_byte
    sta outbuf,x
    ldy #255
    sta (bptr),y
    lda #0
    sta chn_copy,x
    sta chn_pos,x
    inc bptr+1
    dex
    bpl init_ch

    .if PSEUDO
    ; the delayed POKEY starts with the initial values too
    ldx #8
ps_init
    lda outbuf,x
    sta hist0,x
    sta hist1,x
    dex
    bpl ps_init
    .endif

    lda #0
    sta cur_pos
    lda #1
    sta bit_data          ; sentinel bit
    jsr output_regs       ; row 0 is this update
    rts

;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;
; Decode one update (9 channels) and write the POKEYs.
; When a part has ended, the first update of the next frame runs init_song instead.
;
decode_update
    lda song_finished
    bne du_go
    ldx next_idx          ; part ended: start the next one (may be itself)
    jmp init_song

du_go
    lda #>buffers
    sta bptr+1
    lda #0
    sta bptr
    ldx #NCH-1

chn_loop
    lda skip_flag,x
    bne skip_chn          ; constant stream: outbuf keeps its init value

    lda chn_copy,x
    bne do_copy_byte      ; still copying a match

    ; Decode a new literal/match
    lsr bit_data          ; next flag bit
    bne got_bit
    jsr get_byte          ; flag byte exhausted, refill
    ror                   ; carry (sentinel) in, flag bit out
    sta bit_data
got_bit
    jsr get_byte          ; literal value, or match offset
    bcs store             ; C=1: literal

    sta chn_pos,x         ; match offset
    jsr get_byte
    sta chn_copy,x        ; match length (1..256, 0 = 256)

do_copy_byte
    dec chn_copy,x
    inc chn_pos,x
    ldy chn_pos,x
    lda (bptr),y          ; copy from history

store
    ldy cur_pos
    sta outbuf,x
    sta (bptr),y

skip_chn
    inc bptr+1
    dex
    bpl chn_loop

    inc cur_pos
    jsr output_regs
    rts

;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;
; One VBI: UPD updates (each update is one row, see decode_update)
;
play_frame
    .if SFX
    jsr sfx_step          ; effect values for this frame (all its updates use them)
    .endif
    lda #UPD
    sta upd_cnt
upd_loop
    jsr decode_update
	.if UPD > 1
    	ldx vcpause:#15 ;vcount lines (30 scanlines) wait between writes
@	lda vcount
@	cmp vcount
	beq @-
	dex
	bne @-1
	.endif
    dec upd_cnt
    bne upd_loop
    rts
vcount	equ $d40b
;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;
; Main program (run address): one frame per VBI until the song ends
;
wait_frame
    lda 20
delay
    cmp 20
    beq delay
    rts

start
    lda #0
    sta next_idx          ; first part: songs+0
    sta song_finished     ; 0 = start the part in the first update of the first frame
main_loop
    jsr wait_frame
    .if SFX && SFX_DEMO
    jsr sfx_demo_tick
    .endif
    jsr play_frame
    lda song_ptr+1
    cmp song_end_hi
    bne main_loop
    lda song_ptr
    cmp song_end_lo
    bne main_loop
    mva #0 song_finished  ; the next frame starts the next part
    jmp main_loop

    .if SFX
    icl 'sfx.asm'
    .endif

    run start

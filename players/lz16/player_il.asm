;
; LZSS compressed SAP-R player - stereo interleaved (9 streams, 2 rows per update)
; -------------------------------------------------------------------------------
;
; Plays *_il.lz16 files written by SapRExport. The stream is a normal 9-stream
; LZSS stream (same format as playlzs16.asm). Each update is two stream rows:
;   row 2k   -> base POKEY  ($D200..$D208)
;   row 2k+1 -> stereo POKEY ($D210..$D218)
; Each VBI runs UPD updates, one after the other.
;
; Sound effects (SFX = 1, see sfx.asm): one effect at a time on channel SFX_CH of the POKEYs in
; SFX_POKEY. The effect advances once per frame; its AUDF/AUDC replace the music values of that
; channel just before each write, so each register is written once per update.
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
; Assemble with MADS. The .lz16 files are included from this folder:
;   mads player_il.asm -o:player_il.xex
;
    org $0600
    jmp init_song
    jmp play_frame

; UPD = updates per VBI: 2 for double-mode CMS (default), 1 for one row per frame.
UPD = 2

; PHASE = 1 for the *_il_phase.lz16 files: one extra stream (the STIMER reset flag, index 9,
; carried by the base rows). PHASE = 0 for all other files.
PHASE = 0
NCH = 9 + PHASE

; SFX = 1: sound effects (sfx.asm, data in sfx_data.asm), merged into the music before each write.
SFX       = 1
SFX_CH    = 4               ; channel 1..4 used by the effects
SFX_POKEY = 3               ; 1 = base POKEY, 2 = stereo POKEY, 3 = both
SFX_DEMO  = 1               ; 1 = the main loop starts effect 0 / 1 every 100 frames
SFX_REG   = (SFX_CH-1)*2    ; register index of the channel's AUDF (AUDC = SFX_REG+1)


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
pk_p        .ds 1         ; POKEY being written: 0 base, 1 stereo

    org $2000
buffers
    .ds 256 * NCH
outbuf
    .ds NCH

; Song parts (one .lz16 per part, same layout as player18.asm)
.local msx
ingame      ins 'song_il_0.lz16'
ingame2     ins 'song_il_1.lz16'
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
; emit: X = POKEY (0 = base $D200, 1 = stereo $D210). Writes the 9 values of the row in outbuf.
; With SFX, when this POKEY is in SFX_POKEY, the effect's AUDF/AUDC replace the music values of
; channel SFX_CH first (saved, and put back after the write), so each register is written once.
;
emit
    stx pk_p
    .if SFX
    lda #0
    sta sfx_pt
    lda sfx_on
    beq em_go
    lda sfx_sel,x
    beq em_go
    mva outbuf+SFX_REG sfx_sv
    mva outbuf+SFX_REG+1 sfx_sv+1
    mva sfx_f outbuf+SFX_REG
    mva sfx_c outbuf+SFX_REG+1
    inc sfx_pt
em_go
    .endif

    ldx pk_p
    bne em_ext
    ldy #8
em_wb
    lda outbuf,y
    sta $D200,y
    dey
    bpl em_wb
    .if PHASE
    ; STIMER reset of both chips, back to back: both dividers restart in phase
    lda outbuf+9
    beq no_reset
    sta $D209
    sta $D219
no_reset
    .endif
    jmp em_done
em_ext
    ldy #8
em_we
    lda outbuf,y
    sta $D210,y
    dey
    bpl em_we
em_done

    .if SFX
    lda sfx_pt
    beq em_r
    mva sfx_sv outbuf+SFX_REG
    mva sfx_sv+1 outbuf+SFX_REG+1
em_r
    .endif
    rts

    .if SFX
sfx_sel     dta SFX_POKEY&1, [SFX_POKEY&2]/2    ; 1 = this POKEY (base, stereo) gets the effect
sfx_pt      dta 0                               ; 1 = outbuf holds the effect values now
    .endif

;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;
; Song initialization, called from decode_update in the first update of a part.
; X = songs offset of the part. Its first update is row 0 (base) and row 1 (stereo).
;
init_song
	mva #$03 $d20f	;skctl init
	sta $d21f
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

    ; Skip flags: 1 or 2 header bytes (NCH-1 flags), bit k -> channel NCH-1-k, LSB first.
    ; get_byte advances song_ptr, so the stream data follows the header.
    lda #NCH-1
    sta hch
hdr_byte
    jsr get_byte
    sta hbyte
    lda #8
    sta bitcount
hdr_bit
    lsr hbyte
    lda #0
    adc #0
    ldx hch
    sta skip_flag,x
    dec hch
    beq hdr_done          ; channel 0 never has a flag
    dec bitcount
    bne hdr_bit
    jmp hdr_byte
hdr_done

    ; Initial values, channels 8..0 (row 0)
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

    lda #0
    sta cur_pos
    lda #1
    sta bit_data          ; sentinel bit
    ldx #0
    jsr emit              ; row 0 -> base POKEY

    ; Row 1 is the first stereo row
    jsr decode_row
    ldx #1
    jsr emit              ; row 1 -> stereo POKEY
    rts

;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;
; Decode one row (9 channels) into outbuf and the history buffers
;
decode_row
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

    lsr bit_data          ; next flag bit
    bne got_bit
    jsr get_byte          ; flag byte exhausted, refill
    ror
    sta bit_data
got_bit
    jsr get_byte          ; literal value, or match offset
    bcs store             ; C=1: literal

    sta chn_pos,x
    jsr get_byte
    sta chn_copy,x

do_copy_byte
    dec chn_copy,x
    inc chn_pos,x
    ldy chn_pos,x
    lda (bptr),y

store
    ldy cur_pos
    sta outbuf,x
    sta (bptr),y

skip_chn
    inc bptr+1
    dex
    bpl chn_loop

    inc cur_pos
    rts

;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;
; One update: base row, then stereo row. When a part has ended, the first update of the next
; frame runs init_song instead (it writes the part's row 0 and row 1 as this update).
;
decode_update
    lda song_finished
    bne du_go
    ldx next_idx          ; part ended: start the next one (may be itself)
    jmp init_song

du_go
    jsr decode_row              ; base row
    ldx #0
    jsr emit
    jsr decode_row              ; stereo row
    ldx #1
    jsr emit
    rts

;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;
; One VBI: UPD updates (each update is one row pair, see decode_update)
;
play_frame
    .if SFX
    jsr sfx_step                ; effect values for this frame (all its updates use them)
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
    jne upd_loop
    rts
	.if UPD = 1
vcpause	dta 15			; no wait between updates with UPD = 1; the SELECT/START UI still uses it
	.endif

consol	equ $d01f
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
	mva #8 consol
    jsr wait_frame
    .if SFX && SFX_DEMO
    jsr sfx_demo_tick
    .endif
    jsr play_frame
    write_addr
    lda consol
    cmp con_old:#0
    beq cont	;skip
    cmp #5
    beq plus
    cmp #6
    beq minus
    sta con_old
cont
    lda song_ptr+1
    cmp song_end_hi
    bne main_loop
    lda song_ptr
    cmp song_end_lo
    bne main_loop
    mva #0 song_finished  ; the next frame starts the next part
    jmp main_loop

plus
	sta con_old
	lda vcpause
	cmp #66
	beq cont
	inc vcpause
	Write
	jmp cont

minus
	sta con_old
	lda vcpause
	cmp #1
	beq cont
	dec vcpause
	Write
	jmp cont

.proc	Write
	ldx #0
	lda vcpause
@	a_lt #10 go
	inx
	sub #10
	jmp @-
go
	ora #$10
	sta $bc50
	txa
	ora #$10
	sta $bc4f
	rts
.endp

.proc	write_addr
	lda song_ptr+1
:4	lsr @
	gethex
	sta $bc40+48
	lda song_ptr+1
	and #$0f
	gethex
	sta $bc40+49

	lda song_ptr
:4	lsr @
	gethex
	sta $bc40+50
	lda song_ptr
	and #$0f
	gethex
	sta $bc40+51
	rts
.endp

.proc	gethex
	a_ge #10 letter
	ora #$10
	rts
letter	sub #10
	add #$21
	rts
.endp

    .if SFX
    icl 'sfx.asm'
    .endif

	icl "matosimi_macros.asx"

	org $bc40
	dta d' vcount delay: 15     ',d'lzss sdcmc player'*,0
	dta d' addr: $ffff                            '
:40	dta 0
	dta d' SELECT/START to change vcount delay.    '

    run start

;
; LZSS compressed SAP-R player - 18 streams (stereo, two POKEYs)
; ---------------------------------------------------------------
;
; Plays *_18.lz16 files written by SapRExport:
;   streams 0..8  -> POKEY 1 ($D200..$D208)
;   streams 9..17 -> POKEY 2 ($D210..$D218)
;
; Uses the same LZSS format as playlzs16.asm (8-bit offset, 8-bit length,
; min length 1), but with 18 history buffers of 256 bytes (4608 bytes total)
; and a 3-byte skip header (17 bits, channels 17..1).
;
; Songs: the "songs" table lists song parts, 5 bytes each:
;   start address, end address (word), index of the next part * 5
; Playback starts at songs+0. When a part ends, the next part is started; a part whose
; next index is its own index loops forever. Example:
;   songs  dta a(ingame,ingame2),5     ; play ingame, then ...
;          dta a(ingame2,ingame_end),5 ; ... loop ingame2 forever
;
; Entry points:
;   $0600  init_song   X = songs offset of the part to start (0, 5, 10, ...)
;   $0603  play_frame  (one frame, call once per VBI)
;
; Assemble with MADS. The .lz16 files are included from the msx folder next to this file:
;   mads player18.asm -o:player18.xex
;
    org $0600
    jmp init_song
    jmp play_frame

; UPD = updates per VBI: 2 for double-mode CMS (default), 1 for one row per frame.
UPD = 2

; PHASE = 1 for the *_18_phase.lz16 files: one extra stream (the STIMER reset flag, index 18).
; PHASE = 0 for all other files.
PHASE = 1
NCH = 18 + PHASE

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

POKEY = $D200

    org $2000
buffers
    .ds 256 * NCH
outbuf
    .ds NCH

.local msx
ingame      ins 'JKO9_s2_phase_0_18_phase.lz16'
ingame2     ins 'JKO9_s2_phase_1_18_phase.lz16'
title	  ins 'JKO9_s1_phase_0_18_phase.lz16'
_end
.endl

;start address, end address, next song index * 5
songs   dta a(msx.ingame,msx.ingame2),5
        dta a(msx.ingame2,msx.title),5
	dta a(msx.title,msx._end),10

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
; Write outbuf[0..17] to the two POKEYs. With SFX the effect's AUDF/AUDC replace the music
; values of channel SFX_CH first (saved, and put back after the write), so each register is
; written once.
;
output_regs
    .if SFX
    lda sfx_on
    beq or_write
    .if SFX_POKEY & 1
    mva outbuf+SFX_REG sfx_sv
    mva outbuf+SFX_REG+1 sfx_sv+1
    mva sfx_f outbuf+SFX_REG
    mva sfx_c outbuf+SFX_REG+1
    .endif
    .if SFX_POKEY & 2
    mva outbuf+9+SFX_REG sfx_sv+2
    mva outbuf+9+SFX_REG+1 sfx_sv+3
    mva sfx_f outbuf+9+SFX_REG
    mva sfx_c outbuf+9+SFX_REG+1
    .endif
or_write
    .endif

    ldx #8
@
    mva outbuf,x POKEY,x
    mva outbuf+9,x POKEY+$10,x
    dex
    bpl @-

    .if SFX
    lda sfx_on
    beq or_music
    .if SFX_POKEY & 1
    mva sfx_sv outbuf+SFX_REG
    mva sfx_sv+1 outbuf+SFX_REG+1
    .endif
    .if SFX_POKEY & 2
    mva sfx_sv+2 outbuf+9+SFX_REG
    mva sfx_sv+3 outbuf+9+SFX_REG+1
    .endif
or_music
    .endif

    .if PHASE
    ; STIMER reset of both chips, back to back: both dividers restart in phase
    lda outbuf+18
    beq no_reset
    sta $D209
    sta $D219
no_reset
    .endif
    rts

;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;
; Song initialization
;
init_song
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

    ; Skip flags: 3 header bytes, bit k -> channel 17-k, LSB first.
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

    ; Initial values, channels 17..0. Each one goes to outbuf and to ring slot 255.
    lda #>buffers
    sta bptr+1
    ;lda #0	;not needed
    ;sta bptr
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
    sta song_finished
    jsr output_regs
    rts

;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;
; Decode one frame (18 channels) and write the POKEYs
;
decode_update
    	lda song_finished:#$ff
	bne @+
	ldx next_idx          ; part ended: start the next one (may be itself)
	jmp init_song	;JMP (no decoding)
@
    
    lda #>buffers
    sta bptr+1
    ;lda #0	;not needed
    ;sta bptr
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
    jsr sfx_step          ; effect values for this frame (both updates use them)
    .endif

	lda #30	;sync to the same vcount position
@	cmp vcount
	bne @-

    lda #UPD
    sta upd_cnt
upd_loop
	mva #$0f colpf0+2
    	jsr decode_update
	
	lda song_ptr+1
	cmp song_end_hi
	bne song_continues
	lda song_ptr
	cmp song_end_lo
	bne song_continues
	mva #0 song_finished
	
song_continues	
	mva #$94 colpf0+2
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

colpf0	equ $d016
vcount	equ $d40b
;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;
; Main program (run address): init, then one frame per VBI until the song ends
;
wait_frame
    lda 20
delay
    cmp 20
    beq delay
    rts

start
	mva #$03 $d20f	;skctl init
	sta $d21f
    mvx #10 next_idx               ; first part of the songs table
    mvx #0 song_finished	;causes init on the next decode

main_loop
    jsr wait_frame
    .if SFX && SFX_DEMO
    jsr sfx_demo_tick
    .endif
    jsr play_frame
    jmp main_loop

    .if SFX
    icl 'sfx.asm'
    .endif

    run start

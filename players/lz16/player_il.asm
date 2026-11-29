;
; LZSS compressed SAP-R player - stereo interleaved (9 streams, 2 rows per frame)
; -------------------------------------------------------------------------------
;
; Plays *_il.lz16 files written by SapRExport. The stream is a normal 9-stream
; LZSS stream (same format as playlzs16.asm) with two rows per frame:
;   row 2f   -> base POKEY  ($D200..$D208)
;   row 2f+1 -> stereo POKEY ($D210..$D218)
; Each VBI decodes both rows, one after the other.
;
; SFX (mono effects, dynamic channel): a sound effect is played on the first usable channel
; of the base POKEY, and on the stereo POKEY one update later (one frame with UPD = 2).
; A channel is usable for the sfx when the song is silent on it (AUDC volume 0), it is not
; joined (AUDCTL $10 / $08), and its clock and cross clock bits are the normal ones, so the
; pitch in the sfx table is correct. The channel is kept while it stays usable.
; sfx_start (X = sfx number) starts an effect; the demo in main starts one every 100 frames.
;
; Entry points (for the test harness):
;   $0600  init_song   (first call, sets up the song)
;   $0603  play_frame  (one frame, call once per VBI)
;
; Assemble with MADS, the compressed song must be in song_il.lz16 next to this file:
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
HDR = (NCH + 6) / 8                 ; header bytes holding the NCH-1 skip flags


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

; SFX state
sfx_ptr     .ds 2               ; position in the current sfx (AUDF,AUDC pairs, AUDF $FF ends)
sfx_active  .ds 1
cur_f       .ds 1               ; sfx values for this frame
cur_c       .ds 1
cur_on      .ds 1               ; 1 = sfx sounding this frame
e_f         .ds 1               ; sfx values to emit on the POKEY being written
e_c         .ds 1
e_on        .ds 1
pk_p        .ds 1               ; POKEY being written: 0 base, 1 stereo
sfx_ch      .ds 2               ; sticky sfx channel per POKEY (0..3, $FF = none)
h0_f        .ds 1               ; sfx values of the last update (stereo delay line)
h0_c        .ds 1
h0_on       .ds 1
h1_f        .ds 1               ; sfx values two updates ago
h1_c        .ds 1
h1_on       .ds 1
demo_t      .ds 1
demo_n      .ds 1

    org $2000
buffers
    .ds 256 * NCH
outbuf
    .ds NCH
wbuf                            ; what is written to the POKEY: outbuf plus the sfx
    .ds NCH

song_data
    ins 'song_il.lz16'
song_end

;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;
; Read next byte of the stream into A (song_ptr = get_byte+1)
;
get_byte
    lda song_data+1
    inc song_ptr
    bne gb_skip
    inc song_ptr+1
gb_skip
    rts
song_ptr = get_byte + 1

;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;
; SFX channel choice. Masks: AUDCTL bits that must be 0 for channel 1..4 to be usable
;   ch1: $10 join, $40 1.79MHz, $04 clocked from ch3, $01 15kHz
;   ch2: $10 join, $02 clocked from ch4, $01 15kHz
;   ch3: $08 join, $20 1.79MHz, $04 (ch1 clocked from ch3 would follow our AUDF)
;   ch4: $08 join, $02 (ch2 clocked from ch4 would follow our AUDF)
;
pk_mask     dta $55,$13,$2C,$0A
pk_audf     dta 0,2,4,6         ; register index of AUDF per channel
pk_audc     dta 1,3,5,7         ; register index of AUDC per channel

; usable: Y = channel 0..3 of the row in outbuf. A = 1 usable, 0 not.
usable
    lda pk_mask,y
    and outbuf+8                ; AUDCTL of the row
    bne us_no
    lda pk_audc,y
    tax
    lda outbuf,x
    and #$0f                    ; song silent on this channel?
    bne us_no
    lda #1
    rts
us_no
    lda #0
    rts

; pick: X = POKEY (0 base, 1 stereo). Keeps sfx_ch,X while usable, else takes the first
; usable channel (ch4 first). sfx_ch,X = $FF when no channel is free (the sfx is dropped).
pick
    stx pk_p
    lda sfx_ch,x
    cmp #$ff
    beq pk_scan
    tay
    jsr usable
    beq pk_scan                 ; not usable any more
    rts
pk_scan
    ldy #3
pk_loop
    jsr usable
    bne pk_found
    dey
    bpl pk_loop
    ldx pk_p
    lda #$ff
    sta sfx_ch,x
    rts
pk_found
    ldx pk_p
    tya
    sta sfx_ch,x
    rts

;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;
; emit: X = POKEY (0 = base $D200, 1 = stereo $D210).
; Copies outbuf to wbuf, puts the sfx values (e_f, e_c) on the sfx channel of this POKEY
; when e_on is set and a channel is picked, and writes the 9 values.
;
emit
    stx pk_p
    ldy #8
em_cp
    lda outbuf,y
    sta wbuf,y
    dey
    bpl em_cp

    lda e_on
    beq em_wr
    ldx pk_p
    lda sfx_ch,x
    cmp #$ff
    beq em_wr
    tay
    lda pk_audf,y
    tax
    lda e_f
    sta wbuf,x
    inx
    lda e_c
    sta wbuf,x

em_wr
    ldx pk_p
    bne em_ext
    ldy #8
em_wb
    lda wbuf,y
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
    rts
em_ext
    ldy #8
em_we
    lda wbuf,y
    sta $D210,y
    dey
    bpl em_we
    rts

;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;
; SFX playback. sfx_start: X = sfx number. sfx_step: once per VBI, sets cur_f/cur_c/cur_on.
;
sfx_start
    lda sfx_tab_lo,x
    sta sfx_ptr
    lda sfx_tab_hi,x
    sta sfx_ptr+1
    lda #1
    sta sfx_active
    rts

sfx_step
    lda sfx_active
    beq sst_off
    ldy #0
    lda (sfx_ptr),y
    cmp #$ff
    beq sst_end
    sta cur_f
    iny
    lda (sfx_ptr),y
    sta cur_c
    lda #1
    sta cur_on
    lda sfx_ptr
    clc
    adc #2
    sta sfx_ptr
    bcc sst_r
    inc sfx_ptr+1
sst_r
    rts
sst_end
    lda #0
    sta sfx_active
sst_off
    lda #0
    sta cur_on
    rts

; sound effects: pairs of AUDF, AUDC (one per VBI), $FF as AUDF ends the effect
sfx_0                           ; falling blip
    dta 40,$AF, 36,$AF, 32,$AE, 28,$AE, 24,$AC, 20,$AA, 16,$A8, 12,$A6, 8,$A4, $FF
sfx_1                           ; two tones
    dta 12,$AF, 12,$AF, 12,$AF, 20,$AF, 20,$AF, 20,$AF, 30,$AE, 30,$AE, $FF
sfx_tab_lo  dta <sfx_0,<sfx_1
sfx_tab_hi  dta >sfx_0,>sfx_1

;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;
; Song initialization: row 0 (base init values) and row 1 (first stereo row)
;
init_song
	mva #$03 $d20f	;skctl init
	sta $d21f
    ; Skip flags: 1 header byte, bit k -> channel 8-k, LSB first
    lda #NCH-1
    sta hch
    ldy #0
hdr_byte
    lda song_data,y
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
    iny
    jmp hdr_byte
hdr_done

    ; Stream data starts after the 1 header byte
    lda #<(song_data+HDR)
    sta song_ptr
    lda #>(song_data+HDR)
    sta song_ptr+1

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
    lda #0
    sta sfx_active
    sta cur_on
    sta h0_on
    sta h1_on
    sta e_on
    lda #$ff
    sta sfx_ch
    sta sfx_ch+1
    lda #50
    sta demo_t
    lda #0
    sta demo_n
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
; One frame: base row, then stereo row
;
decode_update
    jsr decode_row              ; base row
    lda cur_f
    sta e_f
    lda cur_c
    sta e_c
    lda cur_on
    sta e_on
    beq du_b
    ldx #0
    jsr pick
du_b
    ldx #0
    jsr emit

    jsr decode_row              ; stereo row
    .if UPD=1
    lda h0_f                    ; sfx one update late
    sta e_f
    lda h0_c
    sta e_c
    lda h0_on
    sta e_on
    .else
    lda h1_f                    ; sfx two updates late (one frame with UPD = 2)
    sta e_f
    lda h1_c
    sta e_c
    lda h1_on
    sta e_on
    .endif
    beq du_e
    ldx #1
    jsr pick
du_e
    ldx #1
    jsr emit

    ; push this update's sfx values into the delay line
    .if UPD=1
    lda cur_f
    sta h0_f
    lda cur_c
    sta h0_c
    lda cur_on
    sta h0_on
    .else
    lda h0_f
    sta h1_f
    lda h0_c
    sta h1_c
    lda h0_on
    sta h1_on
    lda cur_f
    sta h0_f
    lda cur_c
    sta h0_c
    lda cur_on
    sta h0_on
    .endif
    rts

demo_sfx                        ; demo trigger: sfx 0 and 1 alternately every 100 frames
    dec demo_t
    bne ds_r
    lda #100
    sta demo_t
    lda demo_n
    eor #1
    sta demo_n
    tax
    jsr sfx_start
ds_r
    rts

;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;
; One VBI: UPD updates (each update is one row, see decode_update)
;
play_frame
    jsr sfx_step                ; sfx values for this frame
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

consol	equ $d01f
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
    jsr init_song
main_loop
	mva #8 consol
    jsr wait_frame
    jsr demo_sfx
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
    cmp #>song_end
    bne main_loop
    lda song_ptr
    cmp #<song_end
    bne main_loop
    jmp start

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

	icl "matosimi_macros.asx"
	
	org $bc40
	dta d' vcount delay: 15     ',d'lzss sdcmc player'*,0
	dta d' addr: $ffff                            '
:40	dta 0
	dta d' SELECT/START to change vcount delay.    '
	
    run start

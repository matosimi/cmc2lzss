;***********************************
;****    lzss player routine    ****
;***********************************
;
; 18-stream LZSS player (decoder and output taken from players/lz16/player18.asm):
;   streams 0..8  -> POKEY 1 ($D200..$D208)
;   streams 9..17 -> POKEY 2 ($D210..$D218)
; Kept from the previous 9-stream player: songs table, loop handling (song_finished,
; next_song, song_end), silent init, init/silence and all SFX code.
;
; Song data: 18-stream .lz16 (cmc2lzss *_18.lz16, or *_18_phase.lz16 with PHASE = 1).
; 9-stream songs do not play with this player.
;
; Needed from the caller (not defined here):
;   bptr          2 bytes, zero page
;   msx.buffers   256*NCH bytes (NCH = 18 or 19), page aligned (was 256*9)
;   stereo        0 = POKEY 2 mirrors POKEY 1 (pseudo stereo)
;                 otherwise POKEY 2 is written from streams 9..17
;   sfx_pos       SFX position (as before)
;
.local	player

; UPD = updates per VBI: 2 for CMS/DMC double mode, 1 for one row per frame.
UPD = 2

PHASE = 1
NCH = 18 + PHASE

vcount	equ $d40b

; decoder state (per stream arrays are NCH bytes)
chn_copy	.ds NCH
chn_pos		.ds NCH
skip_flag	.ds NCH
stereobuf	.ds NCH		;values written to POKEY registers, index = register offset
cur_pos		.ds 1
bit_data	.ds 1
upd_cnt		.ds 1
hbyte		.ds 1
bitcount	.ds 1
hch		.ds 1

.proc	init
	mva #$03 skctl
	sta skctl+$10
	ldx #1	;silence
	player.init_sfx
	player.silence
	rts
.endp

sfx_enabled	dta debug_no_sfx ;0	;flag that is actually controlling the lzss playback
msx_enabled	dta debug_no_music ;0

;A != 0 sets silent init
.proc	set_silent_init
	cmp #0
	bne setbit
	mva #{jsr $ffff} init_song.pbitsta	;enable POKEY output at init
	rts
setbit	mva #{bit $ffff} init_song.pbitsta	;disable POKEY output at init (silent)
	rts
.endp

.proc	init_song
	; here initializes song pointer: x=song_number*5
	mwa songs,x get_byte.song_ptr
	mva songs+2,x play_frame.song_end_lo
	mva songs+3,x play_frame.song_end_hi
	mva songs+4,x play_frame.next_song

	; Skip flags: 3 header bytes, bit k -> channel NCH-1-k, LSB first
	lda #0
	sta skip_flag		; channel 0 never has a flag
	lda #NCH-1
	sta hch
hdr_byte
	jsr get_byte
	sta hbyte
	lda #8
	sta bitcount
hdr_bit
	lsr hbyte		; C = next flag
	lda #0
	adc #0			; A = C
	ldx hch
	sta skip_flag,x
	dec hch
	beq hdr_done		; channel 0 never has a flag
	dec bitcount
	bne hdr_bit
	jmp hdr_byte
hdr_done

	; Initial values, channels NCH-1..0. Each one goes to stereobuf and to history slot 255.
	lda #>msx.buffers
	sta bptr+1
	lda #0
	sta bptr
	ldx #NCH-1
init_ch
	jsr get_byte
	sta stereobuf,x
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
	sta bit_data		;super important init value
	mva #1 play_frame.song_finished

pbitsta	jsr output_regs		;set_silent_init patches this opcode (jsr / bit)
	rts
.endp

.proc	silence
	ldx #8
	lda #0
@	sta audf1,x
	sta audf1+$10,x	;stereo
	dex
	bpl @-
	rts
.endp

	;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;
	; Write stereobuf to the two POKEYs
	;
.proc	output_regs
	ldx #8
or_base
	lda stereobuf,x
	sta audf1,x		;$D200..$D208
	dex
	bpl or_base

	lda stereo
	bne or_ext
	; pseudo stereo: POKEY 2 copies POKEY 1
	ldx #8
or_mirror
	lda stereobuf,x
	sta audf1+$10,x
	dex
	bpl or_mirror
	jmp or_phase

or_ext
	ldx #17
or_ext_loop
	lda stereobuf,x
	sta audf1+7,x		;$D207+9 = $D210 ... $D207+17 = $D218
	dex
	cpx #8
	bne or_ext_loop

or_phase
	.if PHASE
	; STIMER reset of both chips, back to back: both dividers restart in phase
	lda stereobuf+18
	beq no_reset
	sta audf1+9
	sta audf1+$19
no_reset
	.endif
	rts
.endp

	;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;
	; Decode one row of all streams and write the POKEYs
	;
.proc	decode_update
	lda #>msx.buffers
	sta bptr+1
	lda #0
	sta bptr
	ldx #NCH-1

chn_loop
	lda skip_flag,x
	bne skip_chn		; constant stream: stereobuf keeps its value

	lda chn_copy,x
	bne do_copy_byte	; still copying a match

	; Decode a new literal/match
	lsr bit_data		; next flag bit
	bne got_bit
	jsr get_byte		; flag byte exhausted, refill
	ror			; carry (sentinel) in, flag bit out
	sta bit_data
got_bit
	jsr get_byte		; literal value, or match offset
	bcs store		; C=1: literal

	sta chn_pos,x		; match offset
	jsr get_byte
	sta chn_copy,x		; match length (1..256, 0 = 256)

do_copy_byte
	dec chn_copy,x
	inc chn_pos,x
	ldy chn_pos,x
	lda (bptr),y		; copy from history

store
	ldy cur_pos
	sta stereobuf,x
	sta (bptr),y

skip_chn
	inc bptr+1
	dex
	bpl chn_loop

	inc cur_pos
	jsr output_regs
	rts
.endp

	;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;
	; Play one frame of the song
	;
.proc	play_frame

	;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;
	; Check for ending of song and jump to the next song
	;
	lda msx_enabled
	jne x0
	lda song_finished:#$ff
	bne @+
	ldx next_song:#$ff
	jmp init_song

@	lda #UPD
	sta upd_cnt
upd_loop
	jsr decode_update
	.if UPD > 1
	ldx vcpause:#15		;vcount lines (about 30 scanlines) wait between updates
@	lda vcount
@	cmp vcount
	beq @-
	dex
	bne @-1
	.endif
	dec upd_cnt
	bne upd_loop

	;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;
	; End of song reached: next call starts the next song
	;
	lda get_byte.song_ptr+1
	cmp song_end_hi:#$ff
	bne x0
	lda get_byte.song_ptr
	cmp song_end_lo:#$ff
	bne x0

	mva #0 song_finished

x0	rts
.endp

.proc	init_sfx
	lda player.sfxs,x
	sta sfx_pos
	rts
.endp

.proc	play_frame_sfx
	lda sfx_enabled
	bne x0
	ldx sfx_pos
	lda msx.sfxf,x
	cmp #$ff
	beq done
	
	ldy stereo
	bne @+
	mvy stereobuf+6 audf1+6+$10
	mvy stereobuf+7 audc1+6+$10
	
@	sta audf1+6
	sta stereobuf+6
	
	lda msx.sfxc,x
	sta audc1+6
	sta stereobuf+7
	
	inc sfx_pos	;next frame
	rts
	
done	lda stereo
	bne @+
	mvy stereobuf+6 audf1+6+$10
	mvy stereobuf+7 audc1+6+$10
@	/*lda #$00
	sta audf1+6
	sta stereobuf+6
	sta audc1+6
	sta stereobuf+7*/
x0	rts

.endp

.proc	get_byte
	lda song_ptr:$ffff
	inc song_ptr
	bne @+
	inc song_ptr+1	
@	rts
.endp

;start address, end address, next song index * 5
songs	dta a(msx.ingame,msx.ingame_end),0
	;dta a(msx.ingame_2,msx.title),5
	;dta a(msx.title,msx.musicend),10
	
sfxs	dta b(-msx.sfxf+msx.boom)		;0 - boom
	dta b(-msx.sfxf+msx.silence)		;1 - silence
	dta b(-msx.sfxf+msx.hitgr)		;2 - hit ground
	dta b(-msx.sfxf+msx.hitw)		;3 - hit wall
	dta b(-msx.sfxf+msx.rota)		;4 - rotation
	dta b(-msx.sfxf+msx.mbomb)		;5 - megbomb creation
	dta b(-msx.sfxf+msx.lin1)		;6 - fullline1
.rept 9,#+2
	dta b(-msx.sfxf+msx.lin:1)
.endr
	
.endl


.local 	msx
ingame	ins 'msx\blue_end_sfx_p2.lz16'
ingame_end

sfxf
boom	dta /*$4D,$4D,$4D,$4D,$4D,$4D,$4D,*/$4D,$F0,$F8,$F0,$F0,$F0,$F0,$F0,$F0
	dta $00,$00,$00,$08,$3C,$08,$08,$00,$00,$60,$60,$60,$60,$60,$60,$60
	dta $60,$60,$60,$60,$60,$60,$60,$60,$60,$60,$60,$60,$60,$60,$60,$60
	dta $60,$60,$60,$60,$60,$60,$60,$60,$60,$60,$60,$60,$60,$60,$60,$60
	dta $60,$60,$60,$60,$60,$60,$60,$60,$60,$60,$60,$60,$60,$60,$60,$60
	dta $60,$60,$60,$60,$60,$60,$60
silence	dta $ff
hitgr	dta $F0,$08,$40,$00,$00,$00,$00,$00,$ff
hitw	dta $F0,$08,$10,$00,$00,$00,$00,$00,$ff
rota	dta $5F,$98,$98,$5F,$60,$ff
mbomb	dta $5F,$1B,$21,$60,$ff
	
lin1	dta $BF,$bf,$ff
lin2	dta $AA,$aa,$ff
lin3	dta $98,$98,$ff
lin4	dta $8F,$8f,$ff
lin5 	dta $80,$80,$ff
lin6	dta $71,$71,$ff
lin7	dta $65,$65,$ff
lin8	dta $5F,$5f,$ff
lin9	dta $56,$56,$ff
lin10	dta $4D,$4d,$ff

sfxc	dta /*$C1,$C1,$C1,$C1,$C1,$C1,$C1,*/$C1,$AC,$0B,$AB,$0C,$8C,$8C,$0D,$8D
	dta $0D,$8E,$0E,$8E,$0E,$8E,$8C,$0B,$0A,$09,$08,$08,$08,$08,$07,$06
	dta $05,$05,$05,$05,$05,$05,$04,$04,$04,$04,$04,$04,$04,$04,$04,$04
	dta $04,$04,$03,$03,$03,$03,$03,$03,$03,$03,$03,$03,$03,$03,$02,$02
	dta $02,$02,$02,$02,$02,$02,$02,$02,$02,$02,$01,$01,$01,$01,$01,$01
;:80	dta $a2	
	dta $01,$01,$01,$01,$01,$01,$00
	dta $ff
	dta $AC,$09,$CD,$85,$84,$02,$01,$00,$ff
	dta $AC,$09,$CD,$85,$84,$02,$01,$00,$ff
	dta $A2,$C4,$C3,$A5,$00,$ff
	dta $AB,$A7,$A3,$00,$ff

:10	dta $Cf,$cf,$ff
.endl

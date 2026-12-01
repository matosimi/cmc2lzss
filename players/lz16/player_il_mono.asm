;
; EXPERIMENT: stereo-interleaved stream played on ONE POKEY
; ---------------------------------------------------------
;
; Reads the *_il.lz16 file written by cmc2lzss (9 streams, base row and stereo row alternate).
; For each update it has a left row (base POKEY) and a right row (stereo POKEY), and writes one
; row to the single POKEY at $D200 ($D200..$D208). The stereo POKEY ($D210) stays silent.
;
; Final AUDCTL = the AUDCTL of the side with the higher total volume (left on a tie).
; Each voice group is one of:
;   - a single channel (ch1..ch4), or
;   - a joined pair (ch1+2 with AUDCTL $10, ch3+4 with $08). Both channels of the pair are
;     copied together from one side, so the 16-bit pitch (AUDF low + AUDF high) stays intact.
; For a group, a side is "usable" when its AUDCTL agrees with the final AUDCTL on the bits
; that set the pitch of that group (clock select, join, cross clock). Then:
;   - both sides usable: the louder side (left on a tie)
;   - one side usable:   that side, even if it is quieter
;   - none usable:       the louder side with its volume set to 0 (silent instead of a wrong pitch)
;
; Not supported: the reset flag of the *_il_phase.lz16 files (no PHASE here), since the
; two sides are merged and a STIMER reset would not mean anything.
;
; Entry points (for the test harness):
;   $0600  init_song   (first call, sets up the song)
;   $0603  play_frame  (one frame, call once per VBI)
;
; Build (MADS). The compressed song must be song_il.lz16 next to this file:
;   mads player_il_mono.asm -o:player_il_mono.xex
;
; UPD = updates per VBI: 2 for double-mode CMS/DMC (default), 1 for one row per frame.
UPD = 2

POKEY = $D200
NCH   = 9
HDR   = 1                       ; header bytes holding the NCH-1 skip flags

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
sum_l       .ds 1
sum_r       .ds 1
vol_l       .ds 1
vol_r       .ds 1
fa          .ds 1               ; final AUDCTL
okl         .ds 1               ; left side usable with fa (1) or not (0)
okr         .ds 1               ; right side usable with fa (1) or not (0)
side        .ds 1               ; 0 = left, 1 = right
mute        .ds 1               ; 1 = no usable side: group is written silent
g_off       .ds 1               ; first register of the group (0,2,4,6)
g_len       .ds 1               ; 2 = single channel, 4 = joined pair
g_vol       .ds 1               ; register index of the AUDC that carries the volume
g_mask      .ds 1               ; AUDCTL bits that change the pitch of this group

    org $2000
buffers
    .ds 256 * NCH
outbuf                          ; right row (stereo POKEY) after decode_row
    .ds NCH
bufL                            ; left row (base POKEY)
    .ds NCH
mixed                           ; what goes to the single POKEY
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
; Choose, per voice, the louder side and write the 9 mixed values to POKEY
;
mix_regs
    ; total volume of each side
    lda #0
    sta sum_l
    sta sum_r
    ldy #1                      ; Y = 1,3,5,7: the AUDC of each channel
mx_sum
    lda bufL,y
    and #$0f
    clc
    adc sum_l
    sta sum_l
    lda outbuf,y
    and #$0f
    clc
    adc sum_r
    sta sum_r
    iny
    iny
    cpy #9
    bne mx_sum

    ; final AUDCTL: the louder side's (left on a tie)
    lda sum_l
    cmp sum_r
    bcs mx_fa_l
    lda outbuf+8
    jmp mx_fa_st
mx_fa_l
    lda bufL+8
mx_fa_st
    sta fa
    sta mixed+8

    ; Channels 1..4. A joined pair (AUDCTL $10 for 1+2, $08 for 3+4) is one group,
    ; both of its AUDF bytes and both AUDC bytes come from the same side.
    lda fa
    and #$10
    bne mx_p12
    ; ch1 (regs 0,1) and ch2 (regs 2,3) are separate
    lda #0
    sta g_off
    lda #2
    sta g_len
    lda #1
    sta g_vol
    lda #$55                    ; 1.79MHz ($40), join ($10), ch3 clock ($04), 15kHz ($01)
    sta g_mask
    jsr do_group
    lda #2
    sta g_off
    lda #3
    sta g_vol
    lda #$13                    ; join ($10), ch4 clock ($02), 15kHz ($01)
    sta g_mask
    jsr do_group
    jmp mx_c34
mx_p12
    lda #0
    sta g_off
    lda #4
    sta g_len
    lda #3
    sta g_vol
    lda #$57
    sta g_mask
    jsr do_group

mx_c34
    lda fa
    and #$08
    bne mx_p34
    ; ch3 (regs 4,5) and ch4 (regs 6,7) are separate
    lda #4
    sta g_off
    lda #2
    sta g_len
    lda #5
    sta g_vol
    lda #$2C                    ; 1.79MHz ($20), join ($08), ch1 clock ($04)
    sta g_mask
    jsr do_group
    lda #6
    sta g_off
    lda #7
    sta g_vol
    lda #$0A                    ; join ($08), ch2 clock ($02)
    sta g_mask
    jsr do_group
    jmp mx_out
mx_p34
    lda #4
    sta g_off
    lda #4
    sta g_len
    lda #7
    sta g_vol
    lda #$2E
    sta g_mask
    jsr do_group

mx_out
    ldx #8
mx_wr
    lda mixed,x
    sta POKEY,x
    dex
    bpl mx_wr
    rts

;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;
; One voice group (g_off, g_len, g_vol, g_mask): choose the side to copy into mixed[].
;   usable side  = its AUDCTL agrees with fa on the bits in g_mask (the pitch bits of the group)
;   both usable  -> the louder side (left on a tie)
;   one usable   -> that side, even if quieter
;   none usable  -> the louder side with its volume set to 0 (silent, no wrong pitch)
;
do_group
    lda #0
    sta mute

    lda #1
    sta okl
    lda bufL+8
    eor fa
    and g_mask
    beq dg_r
    lda #0
    sta okl
dg_r
    lda #1
    sta okr
    lda outbuf+8
    eor fa
    and g_mask
    beq dg_vol
    lda #0
    sta okr

dg_vol
    ldy g_vol
    lda bufL,y
    and #$0f
    sta vol_l
    lda outbuf,y
    and #$0f
    sta vol_r
    lda #0                      ; louder side, left on a tie
    sta side
    lda vol_l
    cmp vol_r
    bcs dg_avail
    lda #1
    sta side

dg_avail
    lda okl
    bne dg_chk_r                ; left usable: maybe both
    lda okr
    beq dg_none                 ; neither usable
    lda #1
    sta side                    ; only right
    jmp dg_copy
dg_chk_r
    lda okr
    bne dg_copy                 ; both usable: louder side (already in side)
    lda #0
    sta side                    ; only left
    jmp dg_copy
dg_none
    lda #1
    sta mute

dg_copy
    lda side
    bne dg_src_r
    lda #<bufL
    sta bptr
    lda #>bufL
    sta bptr+1
    jmp dg_cp
dg_src_r
    lda #<outbuf
    sta bptr
    lda #>outbuf
    sta bptr+1
dg_cp
    ldy g_off
    ldx g_len
dg_loop
    lda (bptr),y
    sta mixed,y
    iny
    dex
    bne dg_loop

    lda mute
    beq dg_done
    ; silent: volume nibble of the AUDC registers of the group to 0
    ldy g_vol
    lda mixed,y
    and #$f0
    sta mixed,y
    lda g_len
    cmp #4
    bne dg_done
    dey
    dey
    lda mixed,y
    and #$f0
    sta mixed,y
dg_done
    rts

;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;
; Song initialization: row 0 (initial values) becomes the left row, row 1 is the first right row
;
init_song
    mva #$03 $d20f              ; SKCTL init (base POKEY)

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
    beq hdr_done                ; channel 0 never has a flag
    dec bitcount
    bne hdr_bit
    iny
    jmp hdr_byte
hdr_done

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

    ; row 0 is the left row
    ldx #NCH-1
init_copy
    lda outbuf,x
    sta bufL,x
    dex
    bpl init_copy

    lda #0
    sta cur_pos
    lda #1
    sta bit_data                ; sentinel bit

    ; row 1 is the first right row, then the first mixed output
    jsr decode_row
    jsr mix_regs
    rts

;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;
; Decode one row (9 channels) into outbuf
;
decode_row
    lda #>buffers
    sta bptr+1
    lda #0
    sta bptr
    ldx #NCH-1

chn_loop
    lda skip_flag,x
    bne skip_chn                ; constant stream: outbuf keeps its value

    lda chn_copy,x
    bne do_copy_byte            ; still copying a match

    lsr bit_data                ; next flag bit
    bne got_bit
    jsr get_byte                ; flag byte exhausted, refill
    ror
    sta bit_data
got_bit
    jsr get_byte                ; literal value, or match offset
    bcs store                   ; C=1: literal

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
; One update: left row, right row, mix, write
;
decode_update
    jsr decode_row
    ldx #NCH-1
upd_copy
    lda outbuf,x
    sta bufL,x
    dex
    bpl upd_copy

    jsr decode_row
    jsr mix_regs
    rts

;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;
; One VBI: UPD updates
;
play_frame
    lda #UPD
    sta upd_cnt
upd_loop
    jsr decode_update
    .if UPD > 1
    ldx vcpause:#15             ; vcount lines (30 scanlines) wait between updates
@   lda vcount
@   cmp vcount
    beq @-
    dex
    bne @-1
    .endif
    dec upd_cnt
    bne upd_loop
    rts

vcount  equ $d40b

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
    jsr wait_frame
    jsr play_frame
    lda song_ptr+1
    cmp #>song_end
    bne main_loop
    lda song_ptr
    cmp #<song_end
    bne main_loop
    jmp start

    run start

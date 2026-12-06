; ===========================================================================
;  EL2003 - Super Mario Engine  (Sections 5.1 .. 5.6 + project modules 1..15)
;  Build: BUILD.BAT  (needs SPRITES.INC in the same folder; add -dTEST_SCREEN for Module 2 test)
;  Target : 8088/8086 real mode, DOS .COM, VGA mode 13h (320x200x256)
;  Build  : nasm mario.asm -f bin -o mario.com          (run in DOSBox)
;
;  5.1 Hero forms & health ........ set_super / set_small / hurt_mario
;  5.2 Movement & physics ......... update_hspeed / update_vspeed / resolve_x / resolve_y
;  5.3 Camera & scrolling ......... camera_update / draw_tiles
;  5.4 Scoring .................... add_score / stomp_points / add_coin / touch_flag
;  5.5 Enemies .................... enemies_update / walker_update / shell_update
;  5.6 Collision outcomes ......... mario_enemy_collisions / resolve_y / collect_tiles
;
;  Controls: Left/Right arrows, Shift = run, Space = jump, Esc = quit
;
;  Design notes
;   * All positions are WORLD pixels. Mario's position is 8.8 fixed point:
;     word (whole pixels) + byte (fraction). Velocities are signed 8.8 words.
;   * Only 8088 instructions are used (cpu 8086 makes NASM enforce this).
;   * Game clock = PIT reprogrammed to 30 Hz, INT 8 only sets a "tick" flag.
;   * Keyboard = INT 9 hook that keeps a key-down flag per key.
;   * Frame buffer = a second 64000-byte segment allocated through DOS.
;   * Map has 60x12 tiles. Row 0 of the map is drawn at screen y = 8
;     (the top 8 pixels are the HUD). Original map + working copy (5.x notes).
;   * Placeholder graphics = coloured rectangles. Replace draw_* with sprites.
;   * Death, pits, clock and lives are only STUBS (sections 5.7/5.8).
; ===========================================================================
bits 16
cpu 8086
org 100h

; ----------------------------- constants -----------------------------------
SCR_W       equ 320
HUD_H       equ 0              ; map row 0 is the HUD strip (5.14): map row r is drawn at y = r*16
HUD_BAR     equ 16             ; height of the HUD strip in pixels
MAP_W       equ 60
MAP_H       equ 12
LEVEL_PX    equ 960
CAM_MAX     equ 640
MARIO_START_X equ 32
MARIO_START_Y equ 144          ; top of small Mario standing on row 10
HB_L        equ 2              ; hitbox: sprite x+2 .. x+13 (12 px wide)
HB_R        equ 13
PIT_DIV     equ 39772          ; 1193182 / 39772 = 30 Hz

; physics, 8.8 fixed point (pixels per frame at 30 fps) -- tune freely
WALK_MAX    equ 0180h          ; 1.5
RUN_MAX     equ 0280h          ; 2.5
ACCEL       equ 0020h
FRICTION    equ 0030h
BRAKE       equ 0060h          ; braking is faster than friction
GRAVITY     equ 0050h
MAX_FALL    equ 0600h          ; 6.0
JUMP_V      equ 0F9C0h         ; -6.25  (full jump about 3.8 tiles)
JUMP_CUT    equ 0FD00h         ; -3.0   (cut-off when Space released)
BOUNCE_LO   equ 0FD00h         ; stomp bounce, Space not held
BOUNCE_HI   equ 0FA00h         ; stomp bounce, Space held
INVULN_FRAMES equ 60           ; 2 seconds at 30 fps
MAX_ACTIVE  equ 8              ; enemies active at once (5.5)

; entity record (5.5): type, x, y, dir, state, timer, active
E_TYPE      equ 0
E_X         equ 1
E_Y         equ 3
E_DIR       equ 5              ; 1 = right, 0FFh = left
E_STATE     equ 6              ; shell: 0 = stationary, 1 = sliding
E_TIMER     equ 7              ; flat time / shell "ignore Mario" frames
E_ACT       equ 8              ; 0 = dormant, 1 = active
E_SIZE      equ 9
MAX_ENT     equ 16
ET_NONE     equ 0
ET_GOOMBA   equ 1
ET_KOOPA    equ 2
ET_SHELL    equ 3
ET_MUSH     equ 4
ET_FLAT     equ 5

SOLID_N     equ 7
TICKS_PER_SEC equ 30           ; PIT_DIV gives 30 ticks per second (Module 8)
SPR_MIRROR  equ 1              ; DrawSprite flags
SPR_HALF    equ 2              ; half-transparent (checkerboard) for blinking

; scan codes (Module 7) and key-state table (1 = held, 0 = up)
; game states (Module 14, spec 5.12)
ST_TITLE    equ 0
ST_PLAYING  equ 1
ST_PAUSED   equ 2
ST_DYING    equ 3
ST_LIFELOST equ 4
ST_WIN      equ 5
ST_COMPLETE equ 6
ST_GAMEOVER equ 7
ST_EXIT     equ 8
GROUND_Y    equ 160            ; pixel row of the ground surface (map row 10)
DEATH_HOP   equ 0FB00h         ; -5.0 px/frame, Mario hops up when he dies
CLOCK_START equ 300            ; spec 5.10

SC_ESC      equ 01h
SC_ENTER    equ 1Ch
SC_P        equ 19h
SC_LSHIFT   equ 2Ah
SC_RSHIFT   equ 36h
SC_SPACE    equ 39h
SC_UP       equ 48h
SC_DOWN     equ 50h
SC_LEFT     equ 4Bh
SC_RIGHT    equ 4Dh
%define key_left  keys+SC_LEFT
%define key_right keys+SC_RIGHT
%define key_space keys+SC_SPACE
%define key_esc   keys+SC_ESC

; RR dx,dy,w,h,colour : filled rectangle relative to ([sx],[sy])
%macro RR 5
    mov ax,%1
    mov bx,%2
    mov cx,%3
    mov dx,%4
    mov byte [color],%5
    call rect_rel
%endmacro

; SPRITE x,y,label,flags : DrawSprite with immediate arguments (8088 has no PUSH imm)
%macro SPRITE 4
    mov ax,%1
    push ax
    mov ax,%2
    push ax
    mov ax,%3
    push ax
    mov ax,%4
    push ax
    call DrawSprite
%endmacro
; TEXT string,x,y,scale,colour : set up and call DrawText
%macro TEXT 5
    mov si,%1
    mov word [txt_x],%2
    mov word [txt_y],%3
    mov word [txt_sc],%4
    mov byte [color],%5
    call DrawText
%endmacro
; BOX x,y,w,h,fill,border : bordered rectangle (needs [sx]=[sy]=0)
%macro BOX 6
    RR %1,%2,%3,%4,%6
    RR %1+2,%2+2,%3-4,%4-4,%5
%endmacro
%macro KEYEDGE 1               ; CF=1 if the key was newly pressed
    mov bx,%1
    call test_edge
%endmacro

; ===========================================================================
;  Program start
; ===========================================================================
start:
    cld
    mov bx,1000h               ; shrink our block to 64 KB (es = PSP here)
    mov ah,4Ah
    int 21h
    mov bx,0FA0h               ; 64000 bytes = 4000 paragraphs
    mov ah,48h
    int 21h
    jnc .memok
    jmp no_memory
.memok:
    mov [backseg],ax

    mov ax,0013h               ; VGA 320x200x256
    int 10h

%ifdef TEST_SCREEN
    call video_test            ; Module 2 test screen (any key continues)
%endif
    call init_game
    push ds                    ; .bss is not zeroed by DOS: clear key tables
    pop es
    mov di,keys
    mov cx,256
    xor al,al
    rep stosb

    mov ax,3508h               ; save + hook timer
    int 21h
    mov [old8],bx
    mov [old8+2],es
    mov ax,3509h               ; save + hook keyboard
    int 21h
    mov [old9],bx
    mov [old9+2],es
    mov ax,2508h
    mov dx,timer_isr
    int 21h
    mov ax,2509h
    mov dx,kbd_isr
    int 21h

    mov al,36h                 ; PIT channel 0, 30 Hz
    out 43h,al
    mov ax,PIT_DIV
    out 40h,al
    mov al,ah
    out 40h,al

main_loop:
.wait:                         ; wait until the tick counter changes (Module 8)
    mov ax,[tick_count]
    cmp ax,[last_tick]
    je .wait
    mov [last_tick],ax
    mov bx,[state]             ; Module 14: jump table indexed by state number
    cmp bx,ST_EXIT
    je exit
    shl bx,1
    call word [state_upd+bx]
    mov bx,[state]             ; the update may have changed the state
    cmp bx,ST_EXIT
    je exit
    shl bx,1
    call word [state_drw+bx]
    jmp main_loop

exit:
    mov al,36h                 ; PIT back to 18.2 Hz
    out 43h,al
    xor al,al
    out 40h,al
    out 40h,al
    mov ax,2508h               ; restore vectors
    lds dx,[old8]
    int 21h
    mov ax,2509h
    lds dx,[old9]
    int 21h
    push cs
    pop ds
    mov ax,0003h               ; text mode
    int 10h
    mov ax,4C00h
    int 21h

no_memory:
    mov dx,msg_nomem
    mov ah,09h
    int 21h
    mov ax,4C01h
    int 21h

; ===========================================================================
;  Interrupt handlers (use CS: because DS may be changed by present)
; ===========================================================================
;--------------------------------------------------------------------------
; MODULE 8  timer_isr (INT 08h replacement)
; purpose : count ticks and seconds, chain to the BIOS handler at 18.2 Hz
; in/out  : none (hardware interrupt)      destroys: nothing
; The PIT runs at 30 Hz; bios_acc overflows 18.2 times per second, and
; on overflow the original handler is called so DOS time stays correct.
;--------------------------------------------------------------------------
timer_isr:
    push ax
    inc word [cs:tick_count]
    inc byte [cs:sec_sub]
    cmp byte [cs:sec_sub],TICKS_PER_SEC
    jb .chain
    mov byte [cs:sec_sub],0
    inc byte [cs:sec_pending]  ; one real second passed (game clock, 5.10)
.chain:
    add word [cs:bios_acc],PIT_DIV
    jc .callold
    mov al,20h                 ; end of interrupt
    out 20h,al
    pop ax
    iret
.callold:
    pop ax
    pushf
    call far [cs:old8]         ; BIOS handler sends the EOI and IRETs back here
    iret

;--------------------------------------------------------------------------
; MODULE 7  kbd_isr (INT 09h replacement)
; purpose : keep keys[0..127] = 1 while a key is held, 0 when released
; in/out  : none (hardware interrupt)      destroys: nothing
;--------------------------------------------------------------------------
kbd_isr:
    push ax
    push bx
    in al,60h
    cmp al,0E0h                ; extended prefix: ignore, next byte is the code
    je .ack
    cmp al,0E1h
    je .ack
    mov bl,al
    and bl,7Fh                 ; scan code without the release bit
    xor bh,bh
    mov ah,1                   ; pressed
    test al,80h
    jz .set
    xor ah,ah                  ; bit 7 set = released
.set:
    cmp ah,0
    je .store
    cmp byte [cs:keys+bx],0
    jne .store                 ; auto-repeat: not a new press
    mov byte [cs:edges+bx],1   ; remember "newly pressed" for menus / pause
.store:
    mov [cs:keys+bx],ah
.ack:
    mov al,20h
    out 20h,al
    pop bx
    pop ax
    iret

; ===========================================================================
;  Game initialisation / level reset
; ===========================================================================
NewGame:
init_game:
    xor ax,ax
    mov [score],ax
    mov [score+2],ax
    mov byte [coins],0
    mov byte [lives],3
    call reset_level
    ret

ResetLevel:
reset_level:
    call ResetMap
    push es
    push ds
    pop es                     ; es = ds for string ops
    mov di,entities            ; clear entity table
    mov cx,MAX_ENT*E_SIZE
    xor al,al
    rep stosb
    pop es

    mov si,enemy_init          ; spawn enemies (dormant until near camera)
.sp:
    mov al,[si]
    or al,al
    jz .spdone
    call alloc_entity
    mov [di+E_TYPE],al
    mov ax,[si+1]
    mov [di+E_X],ax
    mov ax,[si+3]
    mov [di+E_Y],ax
    mov byte [di+E_DIR],0FFh
    mov byte [di+E_STATE],0
    mov byte [di+E_TIMER],0
    mov byte [di+E_ACT],0
    add si,5
    jmp .sp
.spdone:
    mov word [mario_x],MARIO_START_X
    mov byte [mario_xf],0
    mov word [mario_y],MARIO_START_Y
    mov byte [mario_yf],0
    xor ax,ax
    mov [mario_vx],ax
    mov [mario_vy],ax
    mov [camera_x],ax
    mov [invuln],ax
    mov [stomp_chain],ax
    mov [game_state],al
    mov [dead],al
    mov [space_prev],al
    mov [on_ground],al
    mov [facing],al
    mov [sec_pending],al
    mov byte [mario_hp],1
    mov word [mario_h],16
    mov word [time_left],CLOCK_START
    ret

alloc_entity:                  ; -> DI = free record, CF=1 if table full
    mov di,entities
    mov cx,MAX_ENT
.l: cmp byte [di+E_TYPE],0
    je .ok
    add di,E_SIZE
    loop .l
    stc
    ret
.ok:
    clc
    ret

; ===========================================================================
;  One game frame
; ===========================================================================
game_frame:
    inc byte [frame_ctr]
    cmp byte [game_state],0
    jne .ret                   ; level complete: world frozen
    mov ax,[mario_y]           ; feet of previous frame (stomp test, 5.6)
    add ax,[mario_h]
    mov [prev_feet],ax
    mov al,[keys+SC_LSHIFT]    ; run = either Shift key
    or al,[keys+SC_RSHIFT]
    mov [key_run],al

    call update_hspeed         ; 5.2
    call update_vspeed
    mov si,mario_x
    mov ax,[mario_vx]
    call add_vel
    call resolve_x
    mov si,mario_y
    mov ax,[mario_vy]
    call add_vel
    call resolve_y

    call camera_update         ; 5.3
    call enemies_update        ; 5.5
    call mario_enemy_collisions ; 5.6
    call collect_tiles         ; coins, flag pole

    cmp word [mario_y],MAP_H*16      ; pit: y >= 192 (5.7 stub)
    jl .alive
    mov byte [dead],2          ; pit: no hop
.alive:
    cmp word [invuln],0
    je .noinv
    dec word [invuln]
.noinv:
    cmp byte [sec_pending],0   ; clock: one unit per real second (from timer ISR)
    je .nt
    dec byte [sec_pending]
    cmp word [time_left],0
    je .nt
    dec word [time_left]
    jnz .nt
    call mario_die
.nt:
    cmp byte [dead],0
    je .ret
    call enter_dying
.ret:
    ret

mario_die:                     ; Section 5.7: flag (1 = hop), handled at frame end
    mov byte [dead],1
    ret

enter_dying:                   ; Section 5.8: Mario dies -> DYING state
    mov al,[dead]
    mov byte [dead],0
    mov word [mario_vx],0
    mov byte [on_ground],0
    cmp al,2
    je .pit                    ; pit: just keep falling
    mov word [mario_vy],DEATH_HOP   ; enemy / clock: hop up first
.pit:
    mov al,ST_DYING
    jmp set_state

; ===========================================================================
;  5.1  HERO FORMS & HEALTH      HP: 1 = Small (16x16), 2 = Super (16x32)
;       Feet stay fixed when the form changes: y_top = y_feet - height
; ===========================================================================
set_super:
    cmp byte [mario_hp],2
    je .r
    mov byte [mario_hp],2
    mov word [mario_h],32
    sub word [mario_y],16
.r: ret

set_small:
    mov byte [mario_hp],1
    mov word [mario_h],16
    add word [mario_y],16
    ret

hurt_mario:                    ; enemy touched Mario from the side
    cmp word [invuln],0
    jne .r                     ; blinking: nothing happens
    cmp byte [mario_hp],2
    jne .die
    call set_small             ; Super -> Small, 2 s invulnerability
    mov word [invuln],INVULN_FRAMES
.r: ret
.die:
    call mario_die             ; Small -> dies
    ret

; ===========================================================================
;  5.2  MOVEMENT & PHYSICS
; ===========================================================================
update_hspeed:
    xor bx,bx                  ; bx = wanted direction (-1, 0, +1)
    cmp byte [key_right],0
    je .r0
    inc bx
    mov byte [facing],0
.r0:
    cmp byte [key_left],0
    je .l0
    dec bx
    mov byte [facing],1
.l0:
    mov ax,[mario_vx]
    mov cx,WALK_MAX
    cmp byte [key_run],0
    je .m
    mov cx,RUN_MAX
.m:
    cmp bx,0
    je .friction
    jg .goright
    cmp ax,0                   ; --- Left held
    jle .accl
    sub ax,BRAKE               ; still moving right: brake
    jmp .store
.accl:
    sub ax,ACCEL
    neg cx
    cmp ax,cx
    jge .store
    mov ax,cx
    jmp .store
.goright:                      ; --- Right held
    cmp ax,0
    jge .accr
    add ax,BRAKE
    jmp .store
.accr:
    add ax,ACCEL
    cmp ax,cx
    jle .store
    mov ax,cx
    jmp .store
.friction:                     ; --- nothing held
    cmp ax,0
    je .store
    jl .fneg
    sub ax,FRICTION
    jge .store
    xor ax,ax
    jmp .store
.fneg:
    add ax,FRICTION
    jle .store
    xor ax,ax
.store:
    mov [mario_vx],ax
    ret

update_vspeed:
    mov al,[key_space]
    mov ah,[space_prev]
    mov [space_prev],al
    cmp al,0
    je .release
    cmp ah,0
    jne .grav                  ; held, not a new press
    cmp byte [on_ground],0
    je .grav                   ; no double jump
    mov word [mario_vy],JUMP_V
    mov byte [on_ground],0
    jmp .grav
.release:                      ; variable jump height
    cmp word [mario_vy],JUMP_CUT
    jge .grav
    mov word [mario_vy],JUMP_CUT
.grav:
    mov ax,[mario_vy]
    add ax,GRAVITY
    cmp ax,MAX_FALL
    jle .st
    mov ax,MAX_FALL
.st:
    mov [mario_vy],ax
    ret

add_vel:                       ; SI -> (word whole, byte frac); AX = signed 8.8
    add [si+2],al              ; fraction
    mov al,ah
    cbw                        ; AX = sign-extended whole part (flags kept)
    adc [si],ax                ; whole += whole_vel + carry
    ret

; ---- horizontal movement vs. tiles -----------------------------------------
resolve_x:
    cmp word [mario_x],LEVEL_PX-16   ; right end of the level
    jle .tiles
    mov word [mario_x],LEVEL_PX-16
    mov byte [mario_xf],0
    mov word [mario_vx],0
.tiles:
    mov ax,[mario_vx]
    cmp ax,0
    jg .right
    jl .left
    ret
.right:
    mov ax,[mario_x]
    add ax,HB_R
    call probe_column
    jnc .ret
    mov cl,4
    shr ax,cl                  ; tile column hit
    shl ax,cl
    sub ax,HB_R+1              ; hitbox right edge touches tile's left edge
    mov [mario_x],ax
    mov byte [mario_xf],0
    mov word [mario_vx],0
.ret:
    ret
.left:
    mov ax,[mario_x]
    add ax,HB_L
    call probe_column
    jnc .ret
    mov cl,4
    shr ax,cl
    inc ax
    shl ax,cl                  ; right edge of that tile
    sub ax,HB_L
    mov [mario_x],ax
    mov byte [mario_xf],0
    mov word [mario_vx],0
    ret

probe_column:                  ; AX = world x; CF=1 if solid at top/middle/feet
    push bx                    ; (AX is returned unchanged)
    mov [pc_x],ax
    mov bx,[mario_y]
    call tile_at
    call is_solid
    jc .out
    mov ax,[pc_x]
    mov bx,[mario_y]
    add bx,15
    call tile_at
    call is_solid
    jc .out
    mov ax,[pc_x]
    mov bx,[mario_y]
    add bx,[mario_h]
    dec bx
    call tile_at
    call is_solid
.out:
    mov ax,[pc_x]              ; mov does not touch the carry flag
    pop bx
    ret

; ---- vertical movement vs. tiles (5.6: head hits / feet reach a tile) ------
resolve_y:
    mov byte [on_ground],0
    cmp word [mario_vy],0
    jl .rising
    mov ax,[mario_x]           ; falling: tile below the feet?
    add ax,HB_L
    mov bx,[mario_y]
    add bx,[mario_h]
    call tile_at
    call is_solid
    jc .land
    mov ax,[mario_x]
    add ax,HB_R
    call tile_at
    call is_solid
    jc .land
    ret
.land:                         ; stand on top of the tile
    mov cl,4
    shr bx,cl
    shl bx,cl
    sub bx,[mario_h]
    mov [mario_y],bx
    mov byte [mario_yf],0
    mov word [mario_vy],0
    mov byte [on_ground],1
    mov word [stomp_chain],0   ; landing on solid ground resets the chain
    ret
.rising:
    mov bx,[mario_y]           ; head probes: centre, left, right
    mov ax,[mario_x]
    add ax,8
    call tile_at
    call is_solid
    jc .bump
    mov ax,[mario_x]
    add ax,HB_L
    call tile_at
    call is_solid
    jc .bump
    mov ax,[mario_x]
    add ax,HB_R
    call tile_at
    call is_solid
    jc .bump
    ret
.bump:
    mov bx,[mario_y]
    mov cl,4
    shr bx,cl
    inc bx
    shl bx,cl                  ; just below the tile
    mov [mario_y],bx
    mov byte [mario_yf],0
    mov word [mario_vy],0
    call hit_block             ; uses [last_tile_ofs] of the tile that was hit
    ret

; ---- map access --------------------------------------------------------------
GetTile:
tile_at:                       ; AX = world x, BX = world y -> AL = tile char
    push bx                    ; (preserves BX, CX, DX; sets last_tile_ofs)
    push cx
    push dx
    test ax,ax
    js .solid                  ; outside the level on the sides = wall
    cmp ax,LEVEL_PX
    jae .solid
    test bx,bx
    js .empty                  ; above / below the map = air
    cmp bx,MAP_H*16
    jae .empty
    mov cl,4
    shr ax,cl
    shr bx,cl
    mov cx,ax                  ; column
    mov ax,bx                  ; row
    mov bx,MAP_W
    mul bx
    add ax,cx
    mov bx,ax
    mov [last_tile_ofs],bx
    mov al,[level_work+bx]
    jmp .out
.solid:
    mov al,'G'
    jmp .bad
.empty:
    mov al,'.'
.bad:
    mov word [last_tile_ofs],0FFFFh
.out:
    pop dx
    pop cx
    pop bx
    ret

is_solid:                      ; AL = tile -> CF=1 if solid
    push cx
    push si
    mov si,solid_set
    mov cx,SOLID_N
.l: cmp al,[si]
    je .y
    inc si
    loop .l
    pop si
    pop cx
    clc
    ret
.y: pop si
    pop cx
    stc
    ret

abs_ax:
    or ax,ax
    jns .r
    neg ax
.r: ret

; ===========================================================================
;  5.3  CAMERA & SCROLLING  (update once per frame, after Mario has moved)
; ===========================================================================
camera_update:
    mov ax,[mario_x]           ; 1. screen_x = world_x - camera_x
    sub ax,[camera_x]
    cmp ax,160                 ; 2. only scroll past the middle
    jle .leftwall
    mov ax,[mario_x]
    sub ax,160                 ;    new_camera
    cmp ax,CAM_MAX             ; 3. limit to level width - 320
    jle .lim
    mov ax,CAM_MAX
.lim:
    cmp ax,[camera_x]          ; 4. never decrease
    jle .leftwall
    mov [camera_x],ax
.leftwall:                     ; 5. invisible wall at the left edge
    mov ax,[mario_x]
    cmp ax,[camera_x]
    jge .ret
    mov ax,[camera_x]
    mov [mario_x],ax
    mov byte [mario_xf],0
    mov word [mario_vx],0
.ret:
    ret

; ===========================================================================
;  5.4  SCORING
; ===========================================================================
add_score:                     ; AX = points, clamp at 999,999 (000F423Fh)
    add [score],ax
    adc word [score+2],0
    cmp word [score+2],0Fh
    jb .ok
    ja .clamp
    cmp word [score],423Fh
    jbe .ok
.clamp:
    mov word [score+2],0Fh
    mov word [score],423Fh
.ok:
    ret

add_coin:                      ; 100 coins = +1 life, counter back to 0
    inc byte [coins]
    cmp byte [coins],100
    jb .r
    mov byte [coins],0
    inc byte [lives]
.r: ret

stomp_points:                  ; next value of the stomp chain table
    mov bx,[stomp_chain]
    cmp bx,10
    jae .oneup
    shl bx,1
    mov ax,[stomp_table+bx]
    call add_score
    jmp .inc
.oneup:
    inc byte [lives]           ; 11th stomp onwards = 1-UP
.inc:
    cmp word [stomp_chain],10
    jae .r
    inc word [stomp_chain]
.r: ret

touch_flag:                    ; flag pole: points depend on feet row
    mov ax,[mario_y]
    add ax,[mario_h]
    dec ax
    mov cl,4
    shr ax,cl                  ; map row of Mario's feet
    dec ax                     ; spec row (pole bottom = ground level = 8)
    mov bx,5000
    cmp ax,3
    jle .p                     ; rows 2-3 (top)
    mov bx,2000
    cmp ax,4
    je .p
    mov bx,800
    cmp ax,5
    je .p
    mov bx,400
    cmp ax,7
    jle .p                     ; rows 6-7
    mov bx,100                 ; row 8 (bottom)
.p: mov ax,bx
    call add_score
    call enter_win             ; freeze clock + controls, start 5.11 sequence
    ret

; ---- blocks hit from below (head hit, 5.4 / 5.6) -----------------------------
hit_block:
    mov bx,[last_tile_ofs]
    cmp bx,0FFFFh
    je .ret
    mov al,[level_work+bx]
    cmp al,'?'
    je .coin
    cmp al,'M'
    je .mush
    cmp al,'B'
    je .brick
.ret:
    ret
.coin:                         ; "?" block: coin, +200, block becomes empty
    mov byte [level_work+bx],'U'
    mov ax,200
    call add_score
    call add_coin
    ret
.mush:                         ; mushroom block
    mov byte [level_work+bx],'U'
    call spawn_mushroom
    ret
.brick:                        ; only Super Mario breaks bricks (+50)
    cmp byte [mario_hp],2
    jb .ret                    ; Small: just a bump, no points
    mov byte [level_work+bx],'.'
    mov ax,50
    call add_score
    ret

spawn_mushroom:                ; BX = tile offset of the block
    mov ax,bx
    xor dx,dx
    mov cx,MAP_W
    div cx                     ; AX = row, DX = column
    push ax
    push dx
    call alloc_entity
    pop dx
    pop ax
    jc .ret
    mov cl,4
    shl dx,cl
    mov [di+E_X],dx
    dec ax
    shl ax,cl
    mov [di+E_Y],ax            ; sits on top of the block
    mov byte [di+E_TYPE],ET_MUSH
    mov byte [di+E_DIR],1
    mov byte [di+E_STATE],0
    mov byte [di+E_TIMER],0
    mov byte [di+E_ACT],1
.ret:
    ret

; ---- coins lying in the map + flag pole (tiles overlapped by hitbox) ------------
collect_tiles:
    cmp word [mario_y],MAP_H*16
    jl .inmap
    ret
.inmap:
    mov cl,4
    mov ax,[mario_x]
    add ax,HB_L
    shr ax,cl
    mov [t_c0],ax
    mov ax,[mario_x]
    add ax,HB_R
    shr ax,cl
    cmp ax,MAP_W-1
    jbe .c1
    mov ax,MAP_W-1
.c1:
    mov [t_c1],ax
    mov ax,[mario_y]
    test ax,ax
    jns .r0
    xor ax,ax
.r0:
    shr ax,cl
    mov [t_r],ax
    mov ax,[mario_y]
    add ax,[mario_h]
    dec ax
    cmp ax,MAP_H*16-1
    jle .r1
    mov ax,MAP_H*16-1
.r1:
    test ax,ax
    js .ret
    shr ax,cl
    mov [t_r1],ax
.rowl:
    mov dx,[t_c0]
.coll:
    mov ax,[t_r]
    mov bx,MAP_W
    push dx
    mul bx
    pop dx
    add ax,dx
    mov bx,ax
    mov al,[level_work+bx]
    cmp al,'C'
    jne .notcoin
    mov byte [level_work+bx],'.'    ; coin disappears from the working map
    mov ax,200
    call add_score
    call add_coin
    jmp .nextc
.notcoin:
    cmp al,'F'
    jne .nextc
    mov [flag_col],dx
    call touch_flag
    ret
.nextc:
    inc dx
    cmp dx,[t_c1]
    jbe .coll
    inc word [t_r]
    mov ax,[t_r]
    cmp ax,[t_r1]
    jbe .rowl
.ret:
    ret

; ===========================================================================
;  5.5  ENEMIES  (table of fixed-size records)
; ===========================================================================
enemies_update:
    xor dx,dx                  ; count active enemies first
    mov si,entities
    mov cx,MAX_ENT
.cnt:
    cmp byte [si+E_TYPE],0
    je .cn
    cmp byte [si+E_ACT],0
    je .cn
    inc dx
.cn:
    add si,E_SIZE
    loop .cnt
    mov [act_count],dl
    mov si,entities
    mov cx,MAX_ENT
.lp:
    cmp byte [si+E_TYPE],0
    je .nx
    push cx
    call update_one
    pop cx
.nx:
    add si,E_SIZE
    loop .lp
    ret

update_one:                    ; SI = record
    mov ax,[si+E_Y]
    cmp ax,MAP_H*16+16         ; fell below the map -> removed
    jg .remove
    mov ax,[si+E_X]
    add ax,16
    mov bx,[camera_x]
    sub bx,32
    cmp ax,bx                  ; far left of the camera -> removed
    jl .remove
    cmp byte [si+E_ACT],0
    jne .active
    mov ax,[si+E_X]            ; wake up within 1 tile of the visible screen
    mov bx,[camera_x]
    add bx,SCR_W+16
    cmp ax,bx
    jge .ret
    cmp byte [act_count],MAX_ACTIVE
    jae .ret                   ; at most 8 active at once
    mov byte [si+E_ACT],1
    inc byte [act_count]
.active:
    mov al,[si+E_TYPE]
    cmp al,ET_FLAT
    je .flat
    cmp al,ET_SHELL
    je .shell
    call walker_update         ; goomba, koopa, mushroom
    ret
.flat:                         ; flattened goomba disappears after ~1 s
    dec byte [si+E_TIMER]
    jnz .ret
    jmp .remove
.shell:
    call shell_update
    ret
.remove:
    mov byte [si+E_TYPE],0
.ret:
    ret

enemy_fall:                    ; CF=1 standing on ground, CF=0 fell this frame
    mov ax,[si+E_X]
    add ax,8
    mov bx,[si+E_Y]
    add bx,16
    call tile_at
    call is_solid
    jc .ground
    add word [si+E_Y],2        ; gravity: 2 px per frame
    mov ax,[si+E_X]
    add ax,8
    mov bx,[si+E_Y]
    add bx,16
    call tile_at
    call is_solid
    jnc .air
    mov cl,4                   ; entered the floor: snap on top of it
    shr bx,cl
    shl bx,cl
    sub bx,16
    mov [si+E_Y],bx
.air:
    clc
    ret
.ground:
    stc
    ret

walker_update:                 ; goomba 0.5 px/f, koopa 0.75 px/f, mushroom 1 px/f
    call enemy_fall
    jnc .ret
    mov al,[frame_ctr]
    mov bl,[si+E_TYPE]
    cmp bl,ET_GOOMBA
    jne .notg
    test al,1
    jnz .ret
    jmp .move
.notg:
    cmp bl,ET_KOOPA
    jne .move
    and al,3
    cmp al,3
    je .ret
.move:
    mov al,[si+E_DIR]
    cbw
    add [si+E_X],ax
    mov bx,[si+E_Y]            ; wall in front (mid-height probe)?
    add bx,8
    mov ax,[si+E_X]
    cmp byte [si+E_DIR],0
    jl .front
    add ax,15
.front:
    call tile_at
    call is_solid
    jc .turn
    cmp byte [si+E_TYPE],ET_KOOPA
    jne .blk
    mov bx,[si+E_Y]            ; Koopa turns at platform edges
    add bx,16
    mov ax,[si+E_X]
    cmp byte [si+E_DIR],0
    jl .ef
    add ax,15
.ef:
    call tile_at
    call is_solid
    jnc .turn
.blk:
    cmp byte [si+E_TYPE],ET_MUSH
    je .ret
    call enemy_block_check     ; other enemy right in front?
    jnc .ret
.turn:
    mov al,[si+E_DIR]
    cbw
    sub [si+E_X],ax            ; undo the step, walk the other way
    neg byte [si+E_DIR]
.ret:
    ret

enemy_block_check:             ; CF=1 if another ground enemy is just ahead
    push di
    push cx
    mov di,entities
    mov cx,MAX_ENT
.l:
    cmp di,si
    je .n
    mov al,[di+E_TYPE]
    cmp al,ET_GOOMBA
    je .t
    cmp al,ET_KOOPA
    je .t
    cmp al,ET_SHELL
    jne .n
.t:
    cmp byte [di+E_ACT],0
    je .n
    mov ax,[di+E_X]
    sub ax,[si+E_X]
    cmp byte [si+E_DIR],0
    jge .right
    neg ax
.right:
    cmp ax,0
    jle .n
    cmp ax,16
    jg .n
    mov ax,[di+E_Y]
    sub ax,[si+E_Y]
    call abs_ax
    cmp ax,16
    jge .n
    stc
    jmp .out
.n:
    add di,E_SIZE
    loop .l
    clc
.out:
    pop cx
    pop di
    ret

shell_update:                  ; stationary shell just falls; sliding = 3 px/f
    cmp byte [si+E_TIMER],0
    je .nt
    dec byte [si+E_TIMER]
.nt:
    call enemy_fall
    jnc .ret
    cmp byte [si+E_STATE],0
    je .ret
    mov al,[si+E_DIR]
    cbw
    mov bx,ax
    shl ax,1
    add ax,bx                  ; +-3
    add [si+E_X],ax
    push ax
    mov bx,[si+E_Y]
    add bx,8
    mov ax,[si+E_X]
    cmp byte [si+E_DIR],0
    jl .f
    add ax,15
.f: call tile_at
    call is_solid
    pop ax
    jnc .hit
    sub [si+E_X],ax            ; bounce off the wall
    neg byte [si+E_DIR]
.hit:
    call shell_hit_enemies
.ret:
    ret

shell_hit_enemies:             ; sliding shell removes every Goomba/Koopa it touches
    mov di,entities
    mov cx,MAX_ENT
.l:
    cmp di,si
    je .n
    mov al,[di+E_TYPE]
    cmp al,ET_GOOMBA
    je .chk
    cmp al,ET_KOOPA
    jne .n
.chk:
    cmp byte [di+E_ACT],0
    je .n
    mov ax,[di+E_X]
    sub ax,[si+E_X]
    call abs_ax
    cmp ax,16
    jge .n
    mov ax,[di+E_Y]
    sub ax,[si+E_Y]
    call abs_ax
    cmp ax,16
    jge .n
    mov byte [di+E_TYPE],0
    mov ax,500                 ; +500 for every enemy the shell hits
    call add_score
.n:
    add di,E_SIZE
    loop .l
    ret

; ===========================================================================
;  5.6  COLLISION OUTCOMES (Mario's rectangle vs. each entity's rectangle)
;       Mario: x+2..x+13, y..y+h-1        Entity: x..x+15, y..y+15
; ===========================================================================
mario_enemy_collisions:
    mov si,entities
    mov cx,MAX_ENT
.l:
    cmp byte [si+E_TYPE],0
    je .n
    cmp byte [si+E_ACT],0
    je .n
    push cx
    call mario_vs_entity
    pop cx
.n:
    add si,E_SIZE
    loop .l
    ret

mario_vs_entity:               ; SI = entity
    mov ax,[mario_x]           ; Mario rectangle (hitbox)
    add ax,HB_L
    mov [ro_l1],ax
    add ax,HB_R-HB_L
    mov [ro_r1],ax
    mov ax,[mario_y]
    mov [ro_t1],ax
    add ax,[mario_h]
    dec ax
    mov [ro_b1],ax
    mov ax,[si+E_X]            ; entity rectangle 16x16
    mov [ro_l2],ax
    add ax,15
    mov [ro_r2],ax
    mov ax,[si+E_Y]
    mov [ro_t2],ax
    add ax,15
    mov [ro_b2],ax
    call RectOverlap
    jnc .no
    ; ---- rectangles overlap ----
    mov al,[si+E_TYPE]
    cmp al,ET_MUSH
    je .mush
    cmp al,ET_FLAT
    je .no                     ; squashed goomba is harmless
    cmp al,ET_SHELL
    je .shell
    call stomp_test            ; goomba / koopa
    jnc .side
    cmp byte [si+E_TYPE],ET_KOOPA
    je .kstomp
    mov byte [si+E_TYPE],ET_FLAT      ; goomba: flattened for ~1 s
    mov byte [si+E_TIMER],30
    jmp .pts
.kstomp:                       ; koopa becomes a stationary shell
    mov byte [si+E_TYPE],ET_SHELL
    mov byte [si+E_STATE],0
    mov byte [si+E_TIMER],8
.pts:
    call stomp_points
    call mario_bounce
    jmp .no
.mush:                         ; +1000, Small becomes Super
    mov byte [si+E_TYPE],0
    mov ax,1000
    call add_score
    call set_super
    jmp .no
.shell:
    cmp byte [si+E_TIMER],0
    jne .no                    ; just kicked / just created: ignores Mario
    cmp byte [si+E_STATE],0
    jne .sliding
    call stomp_test            ; stationary: touch or stomp kicks it
    jnc .kick
    call mario_bounce
.kick:
    call kick_shell
    jmp .no
.sliding:
    call stomp_test
    jnc .side                  ; side contact with a moving shell hurts
    mov byte [si+E_STATE],0    ; stomping stops it, chain points
    mov byte [si+E_TIMER],8
    call stomp_points
    call mario_bounce
    jmp .no
.side:
    call hurt_mario
.no:
    ret

stomp_test:                    ; CF=1 if Mario is moving down and his feet
    mov ax,[mario_vy]          ; were above the upper half of the enemy
    cmp ax,0
    jle .no
    mov ax,[prev_feet]
    mov bx,[si+E_Y]
    add bx,8
    cmp ax,bx
    jg .no
    stc
    ret
.no:
    clc
    ret

mario_bounce:                  ; higher bounce while Space is held
    mov ax,BOUNCE_LO
    cmp byte [key_space],0
    je .s
    mov ax,BOUNCE_HI
.s: mov [mario_vy],ax
    mov byte [mario_yf],0
    mov byte [on_ground],0
    ret

kick_shell:                    ; +400, slides away from Mario
    mov byte [si+E_STATE],1
    mov byte [si+E_TIMER],8    ; ~8 frames ignoring Mario
    mov byte [si+E_DIR],1
    mov ax,[mario_x]
    cmp ax,[si+E_X]
    jl .r
    mov byte [si+E_DIR],0FFh
.r: mov ax,400
    call add_score
    ret

; ===========================================================================
;  Rendering (placeholder rectangles - swap in your sprites here)
; ===========================================================================
render:
    call render_world
    call present
    ret

render_world:                  ; everything except the copy to video memory
    mov es,[backseg]
    xor di,di                  ; sky
    mov cx,32000
    mov ax,0909h
    rep stosw
    call draw_tiles
    call draw_entities
    call draw_mario
    call draw_hud
    ret

present:                       ; back buffer -> video memory (one block copy)
    call wait_retrace
    push ds
    push es
    mov ax,[backseg]
    mov ds,ax
    xor si,si
    mov ax,0A000h
    mov es,ax
    xor di,di
    mov cx,32000
    rep movsw
    pop es
    pop ds
    ret

draw_rect:                     ; AX=x BX=y CX=w DX=h (signed, clipped), [color]
    push si
    push di
    cmp ax,0
    jge .x1
    add cx,ax
    xor ax,ax
.x1:
    mov si,ax
    add si,cx
    cmp si,SCR_W
    jle .x2
    mov cx,SCR_W
    sub cx,ax
.x2:
    cmp cx,0
    jle .done
    cmp bx,0
    jge .y1
    add dx,bx
    xor bx,bx
.y1:
    mov si,bx
    add si,dx
    cmp si,200
    jle .y2
    mov dx,200
    sub dx,bx
.y2:
    cmp dx,0
    jle .done
    mov di,bx                  ; di = y*320 + x
    mov si,bx
    push cx
    mov cl,8
    shl di,cl
    mov cl,6
    shl si,cl
    pop cx
    add di,si
    add di,ax
    mov al,[color]
.row:
    push cx
    push di
    rep stosb
    pop di
    pop cx
    add di,SCR_W
    dec dx
    jnz .row
.done:
    pop di
    pop si
    ret

rect_rel:                      ; like draw_rect, offsets relative to [sx],[sy]
    add ax,[sx]
    add bx,[sy]
    jmp draw_rect

DrawMap:
draw_tiles:                    ; 20 visible columns + 1 partial (5.3)
    mov ax,[camera_x]
    mov cl,4
    shr ax,cl
    mov [d_col0],ax            ; first column to draw
    mov ax,[camera_x]
    and ax,15
    mov [d_xoff],ax            ; shift right-to-left by camera_x mod 16
    mov word [d_r],0
.rowl:
    mov word [d_i],0
.coll:
    mov ax,[d_col0]
    add ax,[d_i]
    cmp ax,MAP_W
    jae .nextc
    mov cx,ax
    mov ax,[d_r]
    mov bx,MAP_W
    mul bx
    add ax,cx
    mov bx,ax
    mov al,[level_work+bx]
    cmp al,'.'
    je .nextc
    push ax
    mov ax,[d_i]
    mov cl,4
    shl ax,cl
    sub ax,[d_xoff]
    mov [sx],ax
    mov ax,[d_r]
    shl ax,cl
    add ax,HUD_H
    mov [sy],ax
    pop ax
    call draw_tile
.nextc:
    inc word [d_i]
    cmp word [d_i],21
    jb .coll
    inc word [d_r]
    cmp word [d_r],MAP_H
    jb .rowl
    ret

DrawTile:
draw_tile:                     ; AL = tile char, [sx],[sy] = screen position
    cmp al,'G'
    jne .t1
    RR 0,0,16,16,6
    RR 0,0,16,2,2
    ret
.t1:
    cmp al,'B'
    jne .t2
    RR 0,0,16,16,4
    RR 0,7,16,1,0
    RR 7,0,1,7,0
    ret
.t2:
    cmp al,'?'
    je .q
    cmp al,'M'
    jne .t3
.q: RR 0,0,16,16,14
    RR 4,4,8,8,6
    ret
.t3:
    cmp al,'U'
    jne .t4
    RR 0,0,16,16,8
    ret
.t4:
    cmp al,'P'
    jne .t5
    RR 0,0,16,16,10
    RR 0,0,2,16,2
    ret
.t5:
    cmp al,'S'
    jne .t6
    RR 0,0,16,16,7
    RR 0,15,16,1,8
    ret
.t6:
    cmp al,'C'
    jne .t7
    RR 5,3,6,10,14
    ret
.t7:
    cmp al,'F'
    jne .ret
    RR 7,0,2,16,15
.ret:
    ret

draw_entities:                 ; draws only entities with -16 < screen_x < 320
    mov si,entities
    mov cx,MAX_ENT
.l:
    cmp byte [si+E_TYPE],0
    je .n
    cmp byte [si+E_ACT],0
    je .n
    mov ax,[si+E_X]
    sub ax,[camera_x]
    cmp ax,-16
    jle .n
    cmp ax,SCR_W
    jge .n
    mov [sx],ax
    mov ax,[si+E_Y]
    add ax,HUD_H
    mov [sy],ax
    xor bx,bx                  ; flags
    mov al,[si+E_TYPE]
    cmp al,ET_GOOMBA
    jne .t1
    mov ax,spr_goomba
    jmp .draw
.t1:
    cmp al,ET_KOOPA
    jne .t2
    mov ax,spr_koopa           ; art faces left: mirror when walking right
    cmp byte [si+E_DIR],0
    jl .draw
    mov bx,SPR_MIRROR
    jmp .draw
.t2:
    cmp al,ET_SHELL
    jne .t3
    mov ax,spr_shell
    jmp .draw
.t3:
    cmp al,ET_MUSH
    jne .t4
    mov ax,spr_mushroom
    jmp .draw
.t4:
    mov ax,spr_goomba_flat
.draw:
    push word [sx]
    push word [sy]
    push ax
    push bx
    call DrawSprite
.n:
    add si,E_SIZE
    loop .l
    ret

draw_mario:                    ; pose: jump in the air, run when moving, else stand
    mov ax,[mario_x]
    sub ax,[camera_x]
    mov [sx],ax
    mov ax,[mario_y]
    add ax,HUD_H
    mov [sy],ax
    xor bx,bx
    cmp byte [facing],0        ; art faces right, mirror when facing left
    je .nf
    mov bx,SPR_MIRROR
.nf:
    cmp word [invuln],0        ; blink = half-transparent every other 2 frames
    je .pick
    test byte [invuln],2
    jz .pick
    or bx,SPR_HALF
.pick:
    mov [spr_flags],bx
    cmp byte [mario_hp],2
    je .super
    mov ax,spr_small_jump
    cmp byte [on_ground],0
    je .go
    mov ax,spr_small_stand
    cmp word [mario_vx],0
    je .go
    mov ax,spr_small_run
    jmp .go
.super:
    mov ax,spr_super_jump
    cmp byte [on_ground],0
    je .go
    mov ax,spr_super_stand
    cmp word [mario_vx],0
    je .go
    mov ax,spr_super_run
.go:
    push word [sx]
    push word [sy]
    push ax
    push word [spr_flags]
    call DrawSprite
    ret

; ===========================================================================
;  MODULE 13  HUD, numbers and text (3x5 bitmap font, scalable)
; ===========================================================================
;--------------------------------------------------------------------------
; draw_hud : top 16-pixel strip (spec 5.14): SCORE COINS WORLD TIME LIVES HEALTH
; in/out  : none            destroys: AX BX CX DX SI
;--------------------------------------------------------------------------
draw_hud:
    mov word [sx],0
    mov word [sy],0
    xor ax,ax                  ; black bar
    xor bx,bx
    mov cx,SCR_W
    mov dx,HUD_BAR
    mov byte [color],0
    call draw_rect
    TEXT s_score,8,2,1,15
    TEXT s_coins,72,2,1,15
    TEXT s_world,130,2,1,15
    TEXT s_time,190,2,1,15
    TEXT s_lives,240,2,1,15
    TEXT s_health,280,2,1,15
    mov byte [color],14        ; values in yellow
    mov word [txt_y],9
    mov word [txt_sc],1
    mov word [txt_x],8         ; score: 6 digits, 32-bit
    mov ax,[score]
    mov dx,[score+2]
    mov bx,6
    call draw_num
    TEXT s_x,72,9,1,14         ; coins: x + 2 digits
    mov al,[coins]
    xor ah,ah
    xor dx,dx
    mov bx,2
    call draw_num
    TEXT s_w11,130,9,1,14      ; world 1-1
    mov word [txt_x],190       ; time: 3 digits
    mov ax,[time_left]
    xor dx,dx
    mov bx,3
    call draw_num
    TEXT s_x,240,9,1,14        ; lives: x + number
    mov al,[lives]
    xor ah,ah
    xor dx,dx
    mov bx,2
    call draw_num
    RR 280,9,7,6,12            ; heart 1 (HP >= 1 always)
    mov byte [color],8         ; heart 2: filled only when Super
    cmp byte [mario_hp],2
    jb .h2
    mov byte [color],12
.h2:
    mov ax,290
    mov bx,9
    mov cx,7
    mov dx,6
    call draw_rect
    ret

;--------------------------------------------------------------------------
; draw_num : decimal number, repeated division by 10 (remainders pushed on
;            the stack, popped in reverse order)
; in  : DX:AX = 32-bit value, BX = number of digits (zero padded)
;       [txt_x],[txt_y],[txt_sc],[color]      out: [txt_x] moved past the number
; destroys: AX BX CX DX
;--------------------------------------------------------------------------
draw_num:
    mov [nd],bx
    mov cx,bx
.div:
    push cx
    mov bx,10
    mov cx,ax                  ; 32-bit / 10 with two 16-bit divisions
    mov ax,dx
    xor dx,dx
    div bx
    xchg ax,cx
    div bx
    mov bx,dx                  ; digit
    mov dx,cx                  ; DX:AX = quotient
    pop cx
    push bx
    loop .div
    mov cx,[nd]
.show:
    pop ax
    add al,'0'
    call DrawChar
    mov ax,[txt_sc]
    add ax,ax
    add ax,ax
    add [txt_x],ax             ; advance 4*scale pixels
    loop .show
    ret

;--------------------------------------------------------------------------
; DrawChar : one character of the 3x5 font (upper case, digits, - . : ! + = >)
; in  : AL = ASCII, [txt_x],[txt_y] position, [txt_sc] scale, [color] colour
; destroys: nothing
;--------------------------------------------------------------------------
DrawChar:
    push ax
    push bx
    push cx
    push dx
    push si
    sub al,32
    jb .blank
    cmp al,58
    jbe .ok
.blank:
    xor al,al
.ok:
    mov bl,5
    mul bl
    mov si,ax
    add si,font5
    mov word [dc_row],0
.row:
    mov al,[si]
    mov [dc_bits],al
    inc si
    mov word [dc_col],0
.col:
    mov cl,[dc_col]
    mov al,4
    shr al,cl
    test byte [dc_bits],al
    jz .skip
    mov ax,[dc_col]
    mul word [txt_sc]
    add ax,[txt_x]
    push ax
    mov ax,[dc_row]
    mul word [txt_sc]
    add ax,[txt_y]
    mov bx,ax
    pop ax
    mov cx,[txt_sc]
    mov dx,cx
    call draw_rect
.skip:
    inc word [dc_col]
    cmp word [dc_col],3
    jb .col
    inc word [dc_row]
    cmp word [dc_row],5
    jb .row
    pop si
    pop dx
    pop cx
    pop bx
    pop ax
    ret

;--------------------------------------------------------------------------
; DrawText : zero-terminated string
; in  : SI = string, [txt_x],[txt_y],[txt_sc],[color]
; out : [txt_x] moved past the text        destroys: nothing
;--------------------------------------------------------------------------
DrawText:
    push ax
    push si
.n: mov al,[si]
    inc si
    or al,al
    jz .d
    call DrawChar
    mov ax,[txt_sc]
    add ax,ax
    add ax,ax
    add [txt_x],ax
    jmp .n
.d: pop si
    pop ax
    ret

; ===========================================================================
;  MODULE 14  GAME STATES, SCREENS AND MENUS   (jump tables state_upd/state_drw)
; ===========================================================================
;--------------------------------------------------------------------------
; set_state : AL = new state. Clears pending key presses, the state timer and
;             pending clock seconds (so resuming never "catches up").
;--------------------------------------------------------------------------
set_state:
    xor ah,ah
    mov [state],ax
    mov word [state_timer],0
    mov byte [sec_pending],0
clear_edges:
    push ax
    push cx
    push di
    push es
    push ds
    pop es
    mov di,edges
    mov cx,128
    xor al,al
    rep stosb
    pop es
    pop di
    pop cx
    pop ax
    ret

test_edge:                     ; BX = scan code -> CF=1 if newly pressed (consumed)
    cmp byte [edges+bx],0
    je .no
    mov byte [edges+bx],0
    stc
    ret
.no:
    clc
    ret

enter_title:
    mov byte [menu_sel],0
    mov al,ST_TITLE
    jmp set_state

fill_bb:                       ; AX = colour word -> whole back buffer
    push di
    push cx
    xor di,di
    mov cx,32000
    rep stosw
    pop cx
    pop di
    ret

su_nop:
    ret

; ---- TITLE -------------------------------------------------------------------
su_title:
    KEYEDGE SC_UP
    jnc .d
    mov byte [menu_sel],0
.d: KEYEDGE SC_DOWN
    jnc .e
    mov byte [menu_sel],1
.e: KEYEDGE SC_ESC
    jnc .f
    mov al,ST_EXIT
    jmp set_state
.f: KEYEDGE SC_ENTER
    jnc .r
    cmp byte [menu_sel],0
    jne .quit
    call NewGame               ; score, coins, lives, level
    mov al,ST_PLAYING
    jmp set_state
.quit:
    mov al,ST_EXIT
    jmp set_state
.r: ret

sd_title:
    mov es,[backseg]
    mov ax,0909h
    call fill_bb
    mov word [sx],0
    mov word [sy],0
    RR 0,160,320,40,6
    RR 0,160,320,6,2
    BOX 40,20,240,60,0,15
    TEXT s_title,72,30,4,12
    TEXT s_sub,104,60,2,14
    BOX 100,96,120,52,0,15
    mov al,15
    cmp byte [menu_sel],0
    jne .c0
    mov al,14
.c0:
    TEXT s_start,140,104,2,al
    mov al,15
    cmp byte [menu_sel],1
    jne .c1
    mov al,14
.c1:
    TEXT s_exit,140,124,2,al
    mov word [txt_y],104       ; highlight arrow
    cmp byte [menu_sel],0
    je .ay
    mov word [txt_y],124
.ay:
    mov word [txt_x],122
    mov word [txt_sc],2
    mov byte [color],14
    mov si,s_arrow
    call DrawText
    TEXT s_help,100,176,1,15
    SPRITE 56,144,spr_small_stand,0
    SPRITE 250,144,spr_goomba,0
    SPRITE 270,144,spr_koopa,0
    call present
    ret

; ---- PLAYING / PAUSED --------------------------------------------------------
su_playing:
    KEYEDGE SC_P
    jnc .a
    mov al,ST_PAUSED
    jmp set_state
.a: KEYEDGE SC_ESC
    jnc .b
    jmp enter_title
.b: jmp game_frame             ; may switch to DYING or WIN

su_paused:
    KEYEDGE SC_P
    jnc .a
    mov al,ST_PLAYING
    jmp set_state
.a: KEYEDGE SC_ESC
    jnc .r
    jmp enter_title
.r: ret

sd_paused:                     ; picture stays visible, clock and world frozen
    call render_world
    mov word [sx],0
    mov word [sy],0
    BOX 96,72,128,56,0,15
    TEXT s_paused,136,84,2,14
    TEXT s_resume,126,108,1,15
    call present
    ret

; ---- DYING (5.8): Mario hops and falls through the floor, no collisions -------
su_dying:
    inc word [state_timer]
    mov ax,[mario_vy]
    add ax,GRAVITY
    cmp ax,MAX_FALL
    jle .g
    mov ax,MAX_FALL
.g: mov [mario_vy],ax
    mov si,mario_y
    call add_vel
    cmp word [mario_y],208     ; below the screen: animation finished
    jge .done
    cmp word [state_timer],120 ; safety limit
    jb .r
.done:
    dec byte [lives]
    jz .over
    mov al,ST_LIFELOST
    jmp set_state
.over:
    mov al,ST_GAMEOVER
    jmp set_state
.r: ret

; ---- LIFE LOST: about 2 s, then the level restarts ---------------------------
su_lifelost:
    inc word [state_timer]
    cmp word [state_timer],60
    jb .r
    call ResetLevel            ; map, enemies, clock, camera, Mario
    mov al,ST_PLAYING
    jmp set_state
.r: ret

sd_lifelost:
    mov es,[backseg]
    xor ax,ax
    call fill_bb
    mov word [sx],0
    mov word [sy],0
    TEXT s_worldbig,106,50,3,15
    SPRITE 124,92,spr_small_stand,0
    TEXT s_x,150,96,3,15
    mov al,[lives]
    xor ah,ah
    xor dx,dx
    mov bx,1
    call draw_num
    TEXT s_livesleft,120,140,2,10
    call present
    ret

; ---- WIN SEQUENCE (5.11): slide down the pole, walk away, ~1 s each ------------
enter_win:                     ; clock and controls are frozen by the state itself
    mov al,ST_WIN
    call set_state
    mov byte [win_phase],0
    mov ax,[flag_col]
    mov cl,4
    shl ax,cl
    mov [mario_x],ax           ; snap onto the pole
    mov byte [mario_xf],0
    xor ax,ax
    mov [mario_vx],ax
    mov [mario_vy],ax
    mov byte [on_ground],0
    mov byte [facing],0
    ret

su_win:
    cmp byte [win_phase],0
    jne .walk
    mov ax,[mario_y]
    add ax,[mario_h]
    cmp ax,GROUND_Y
    jge .base
    add word [mario_y],3       ; slide down 3 px per frame
    mov ax,[mario_y]
    add ax,[mario_h]
    cmp ax,GROUND_Y
    jle .r1
    mov ax,GROUND_Y
    sub ax,[mario_h]
    mov [mario_y],ax
.r1:
    ret
.base:
    mov byte [win_phase],1
    mov word [state_timer],0
    mov byte [on_ground],1
    mov word [mario_vx],0200h  ; run pose while walking
    ret
.walk:
    add word [mario_x],2
    inc word [state_timer]
    cmp word [state_timer],30
    jb .r2
    call enter_complete
.r2:
    ret

enter_complete:                ; time bonus: time left x 50, added after the flag points
    mov ax,[score]
    mov [lc_score],ax
    mov ax,[score+2]
    mov [lc_score+2],ax
    mov ax,[time_left]
    mov bx,50
    mul bx
    mov [lc_bonus],ax
    call add_score
    mov al,ST_COMPLETE
    jmp set_state

su_complete:
    KEYEDGE SC_ENTER
    jnc .r
    jmp enter_title            ; completing the level gives no life
.r: ret

sd_complete:
    mov es,[backseg]
    xor ax,ax
    call fill_bb
    mov word [sx],0
    mov word [sy],0
    BOX 20,12,280,176,0,14
    TEXT s_lc,100,24,2,14
    TEXT s_score,40,58,2,15
    mov word [txt_x],140
    mov ax,[lc_score]
    mov dx,[lc_score+2]
    mov bx,6
    call draw_num
    TEXT s_coins,40,80,2,15
    TEXT s_x,140,80,2,15
    mov al,[coins]
    xor ah,ah
    xor dx,dx
    mov bx,2
    call draw_num
    TEXT s_lc_time,40,102,2,15
    mov word [txt_x],140
    mov ax,[time_left]
    xor dx,dx
    mov bx,3
    call draw_num
    mov si,s_timesx
    call DrawText
    mov ax,[lc_bonus]
    xor dx,dx
    mov bx,5
    call draw_num
    TEXT s_bonus,40,124,2,10
    mov word [txt_x],140
    mov ax,[lc_bonus]
    xor dx,dx
    mov bx,5
    call draw_num
    TEXT s_final,40,150,2,14
    mov word [txt_x],140
    mov ax,[score]
    mov dx,[score+2]
    mov bx,6
    call draw_num
    TEXT s_enter,114,174,1,7
    call present
    ret

; ---- GAME OVER -----------------------------------------------------------------
su_gameover:
    KEYEDGE SC_ENTER
    jnc .r
    jmp enter_title
.r: ret

sd_gameover:
    mov es,[backseg]
    xor ax,ax
    call fill_bb
    mov word [sx],0
    mov word [sy],0
    TEXT s_go,88,40,4,12
    TEXT s_gofinal,60,100,2,15
    mov word [txt_x],168
    mov ax,[score]
    mov dx,[score+2]
    mov bx,6
    call draw_num
    TEXT s_gocoins,60,124,2,15
    mov word [txt_x],168
    mov al,[coins]
    xor ah,ah
    xor dx,dx
    mov bx,2
    call draw_num
    TEXT s_gotime,60,148,2,15
    mov word [txt_x],168
    mov ax,[time_left]
    xor dx,dx
    mov bx,3
    call draw_num
    TEXT s_gotitle,110,180,1,7
    call present
    ret

;--------------------------------------------------------------------------
; MODULE 10  RectOverlap : CF=1 if the rectangles stored in ro_* overlap
; in : ro_l1 ro_t1 ro_r1 ro_b1 (rect 1), ro_l2 ro_t2 ro_r2 ro_b2 (rect 2), inclusive
; destroys: AX
;--------------------------------------------------------------------------
RectOverlap:
    mov ax,[ro_r1]
    cmp ax,[ro_l2]
    jl .no
    mov ax,[ro_r2]
    cmp ax,[ro_l1]
    jl .no
    mov ax,[ro_b1]
    cmp ax,[ro_t2]
    jl .no
    mov ax,[ro_b2]
    cmp ax,[ro_t1]
    jl .no
    stc
    ret
.no:
    clc
    ret

; ===========================================================================
;  PROJECT MODULES 2, 3, 4, 5  (video primitives, map reset, sprites)
; ===========================================================================

;--------------------------------------------------------------------------
; MODULE 2  PutPixel(x, y, colour)       push x, push y, push colour
; purpose : write one pixel into the frame buffer (ES), clipped to the screen
; offset  : y*320 + x  =  (y << 8) + (y << 6) + x
; destroys: nothing (callee pops its 6 bytes of arguments: RET 6)
;--------------------------------------------------------------------------
PutPixel:
    push bp
    mov bp,sp
    push ax
    push bx
    push cx
    push di
    mov ax,[bp+8]              ; x
    mov bx,[bp+6]              ; y
    cmp ax,0
    jl .out
    cmp ax,SCR_W
    jge .out
    cmp bx,0
    jl .out
    cmp bx,200
    jge .out
    mov di,bx
    mov cl,8
    shl di,cl
    mov cl,6
    shl bx,cl
    add di,bx
    add di,ax
    mov al,[bp+4]              ; colour
    mov [es:di],al
.out:
    pop di
    pop cx
    pop bx
    pop ax
    pop bp
    ret 6

;--------------------------------------------------------------------------
; MODULE 2  FillRect(x, y, w, h, colour)   push x,y,w,h,colour (in that order)
; purpose : filled rectangle in the frame buffer, clipped (uses draw_rect)
; destroys: nothing (RET 10)
;--------------------------------------------------------------------------
FillRect:
    push bp
    mov bp,sp
    push ax
    push bx
    push cx
    push dx
    mov al,[bp+4]
    mov [color],al
    mov ax,[bp+12]             ; x
    mov bx,[bp+10]             ; y
    mov cx,[bp+8]              ; w
    mov dx,[bp+6]              ; h
    call draw_rect
    pop dx
    pop cx
    pop bx
    pop ax
    pop bp
    ret 10

%ifdef TEST_SCREEN
;--------------------------------------------------------------------------
; MODULE 2 test screen: 16 colour bars + diagonal line, wait for a key
;--------------------------------------------------------------------------
video_test:
    mov es,[backseg]
    xor di,di
    mov cx,32000
    xor ax,ax
    rep stosw
    xor si,si
.bar:
    mov ax,si
    mov bx,20
    mul bx
    push ax                    ; x
    mov ax,10
    push ax                    ; y
    mov ax,20
    push ax                    ; w
    mov ax,100
    push ax                    ; h
    push si                    ; colour = bar number
    call FillRect
    inc si
    cmp si,16
    jb .bar
    xor si,si
.dg:
    push si                    ; x
    mov ax,si
    add ax,120
    push ax                    ; y
    mov ax,15
    push ax                    ; colour
    call PutPixel
    inc si
    cmp si,100
    jb .dg
    call present
    xor ah,ah                  ; BIOS: wait for a key
    int 16h
    ret
%endif

;--------------------------------------------------------------------------
; MODULE 3  ResetMap : working map <- original map (block copy, REP MOVSB)
; in/out  : none            destroys: SI, DI, CX (ES preserved)
;--------------------------------------------------------------------------
ResetMap:
    push es
    push ds
    pop es
    mov si,level_orig
    mov di,level_work
    mov cx,MAP_W*MAP_H
    rep movsb
    pop es
    ret

;--------------------------------------------------------------------------
; MODULE 4  DrawSprite(x, y, address, flags)   push x, y, address, flags
; purpose : draw a sprite (data: width, height, pixels) into the frame buffer
;           - colour 0 is transparent       - clipped on all four screen edges
;           - flags: SPR_MIRROR flips left/right, SPR_HALF draws every other pixel
; destroys: nothing (RET 8)
;--------------------------------------------------------------------------
DrawSprite:
    push bp
    mov bp,sp
    push ax
    push bx
    push cx
    push dx
    push si
    push di
    mov ax,[bp+10]
    mov [sp_x],ax
    mov ax,[bp+8]
    mov [sp_y],ax
    mov ax,[bp+4]
    mov [sp_fl],ax
    mov si,[bp+6]
    xor ah,ah
    mov al,[si]
    mov [sp_w],ax
    mov al,[si+1]
    mov [sp_h],ax
    add si,2
    xor dx,dx                  ; dx = row
.rowl:
    mov ax,[sp_y]
    add ax,dx
    cmp ax,0
    jl .skiprow
    cmp ax,200
    jge .skiprow
    mov [sp_sy],ax
    mov di,ax                  ; di = sy*320
    mov bx,ax
    mov cl,8
    shl di,cl
    mov cl,6
    shl bx,cl
    add di,bx
    xor cx,cx                  ; cx = column
.coll:
    mov bx,cx
    test byte [sp_fl],SPR_MIRROR
    jz .nm
    mov bx,[sp_w]
    dec bx
    sub bx,cx
.nm:
    mov al,[si+bx]
    or al,al
    jz .nextc                  ; transparent
    mov bx,[sp_x]
    add bx,cx                  ; screen x
    cmp bx,0
    jl .nextc
    cmp bx,SCR_W
    jge .nextc
    test byte [sp_fl],SPR_HALF
    jz .put
    push ax
    mov ax,bx
    add ax,[sp_sy]
    test al,1
    pop ax
    jnz .nextc                 ; checkerboard
.put:
    mov [es:bx+di],al
.nextc:
    inc cx
    cmp cx,[sp_w]
    jb .coll
.skiprow:
    add si,[sp_w]
    inc dx
    cmp dx,[sp_h]
    jb .rowl
    pop di
    pop si
    pop dx
    pop cx
    pop bx
    pop ax
    pop bp
    ret 8

;--------------------------------------------------------------------------
; MODULE 5  wait_retrace : wait for the start of vertical retrace (no tearing)
; destroys: nothing
;--------------------------------------------------------------------------
wait_retrace:
    push ax
    push dx
    mov dx,3DAh
.a: in al,dx
    test al,8
    jnz .a                     ; wait until retrace is over
.b: in al,dx
    test al,8
    jz .b                      ; wait until the next one starts
    pop dx
    pop ax
    ret

; ===========================================================================
;  Data
; ===========================================================================
msg_nomem   db 'Not enough memory$'
solid_set   db 'G','B','?','M','U','P','S'
stomp_table dw 100,200,400,500,800,1000,2000,4000,5000,8000

font5:                        ; 3x5 glyphs for ASCII 32..90, one byte per row (bits 2..0)
    db 0,0,0,0,0   ; ' '
    db 2,2,2,0,2   ; '!'
    db 0,0,0,0,0   ; '"'
    db 0,0,0,0,0   ; '#'
    db 0,0,0,0,0   ; '$'
    db 0,0,0,0,0   ; '%'
    db 0,0,0,0,0   ; '&'
    db 0,0,0,0,0   ; '''
    db 0,0,0,0,0   ; '('
    db 0,0,0,0,0   ; ')'
    db 0,0,0,0,0   ; '*'
    db 0,2,7,2,0   ; '+'
    db 0,0,0,0,0   ; ','
    db 0,0,7,0,0   ; '-'
    db 0,0,0,0,2   ; '.'
    db 0,0,0,0,0   ; '/'
    db 7,5,5,5,7   ; '0'
    db 2,6,2,2,7   ; '1'
    db 7,1,7,4,7   ; '2'
    db 7,1,7,1,7   ; '3'
    db 5,5,7,1,1   ; '4'
    db 7,4,7,1,7   ; '5'
    db 7,4,7,5,7   ; '6'
    db 7,1,1,1,1   ; '7'
    db 7,5,7,5,7   ; '8'
    db 7,5,7,1,7   ; '9'
    db 0,2,0,2,0   ; ':'
    db 0,0,0,0,0   ; ';'
    db 0,0,0,0,0   ; '<'
    db 0,7,0,7,0   ; '='
    db 4,2,1,2,4   ; '>'
    db 0,0,0,0,0   ; '?'
    db 0,0,0,0,0   ; '@'
    db 2,5,7,5,5   ; 'A'
    db 6,5,6,5,6   ; 'B'
    db 3,4,4,4,3   ; 'C'
    db 6,5,5,5,6   ; 'D'
    db 7,4,6,4,7   ; 'E'
    db 7,4,6,4,4   ; 'F'
    db 3,4,5,5,3   ; 'G'
    db 5,5,7,5,5   ; 'H'
    db 7,2,2,2,7   ; 'I'
    db 1,1,1,5,2   ; 'J'
    db 5,5,6,5,5   ; 'K'
    db 4,4,4,4,7   ; 'L'
    db 5,7,7,5,5   ; 'M'
    db 6,5,5,5,5   ; 'N'
    db 2,5,5,5,2   ; 'O'
    db 6,5,6,4,4   ; 'P'
    db 2,5,5,6,3   ; 'Q'
    db 6,5,6,5,5   ; 'R'
    db 3,4,2,1,6   ; 'S'
    db 7,2,2,2,2   ; 'T'
    db 5,5,5,5,7   ; 'U'
    db 5,5,5,5,2   ; 'V'
    db 5,5,7,7,5   ; 'W'
    db 5,5,2,5,5   ; 'X'
    db 5,5,2,2,2   ; 'Y'
    db 7,1,2,4,7   ; 'Z'

s_score     db 'SCORE',0
s_coins     db 'COINS',0
s_world     db 'WORLD',0
s_time      db 'TIME',0
s_lives     db 'LIVES',0
s_health    db 'HEALTH',0
s_x         db 'X',0
s_w11       db '1-1',0
s_title     db 'SUPER MARIO',0
s_sub       db 'EL2003 PROJECT',0
s_start     db 'START',0
s_exit      db 'EXIT',0
s_arrow     db '>',0
s_help      db 'UP DOWN MOVE   ENTER SELECT',0
s_paused    db 'PAUSED',0
s_resume    db 'PRESS P TO RESUME',0
s_worldbig  db 'WORLD 1-1',0
s_livesleft db 'LIVES LEFT',0
s_lc        db 'LEVEL COMPLETE!',0
s_lc_time   db 'TIME LEFT',0
s_timesx    db ' X 50 = ',0
s_bonus     db '+ BONUS',0
s_final     db 'FINAL SCORE',0
s_enter     db 'PRESS ENTER TO CONTINUE',0
s_go        db 'GAME OVER',0
s_gofinal   db 'FINAL SCORE:',0
s_gocoins   db 'COINS:',0
s_gotime    db 'TIME:',0
s_gotitle   db 'PRESS ENTER FOR THE TITLE',0

; state machine jump tables (index = state number x 2)
state_upd   dw su_title,su_playing,su_paused,su_dying,su_lifelost,su_win,su_complete,su_gameover,su_nop
state_drw   dw sd_title,render,sd_paused,render,sd_lifelost,render,sd_complete,sd_gameover,su_nop

%include "SPRITES.INC"

; enemy spawn list: type, x, y  (terminated by 0)
enemy_init:
    db ET_GOOMBA
    dw 400,144
    db ET_GOOMBA
    dw 560,144
    db ET_KOOPA
    dw 624,144
    db ET_GOOMBA
    dw 700,144
    db 0

; Level: 60 x 12 tiles.  . air  G ground  B brick  ? coin block  M mushroom block
;        U used block  P pipe  S stair  C coin  F flag pole
level_orig:
    db "............................................................"
    db "............................................................"
    db "............................................................"
    db ".........................................................F.."
    db ".........................................................F.."
    db ".........................................................F.."
    db "..........B?BMB.......................B?B...........S....F.."
    db "...........................PP..CCC.................SS....F.."
    db "....................CCC....PP.....................SSS....F.."
    db "...........................PP....................SSSS....F.."
    db "GGGGGGGGGGGGGGGGGGGGGGGGGGGGGGG...GGGGGGGGGGGGGGGGGGGGGGGGGG"
    db "GGGGGGGGGGGGGGGGGGGGGGGGGGGGGGG...GGGGGGGGGGGGGGGGGGGGGGGGGG"
    times (MAP_W*MAP_H)-($-level_orig) db 0     ; assembler error if map size is wrong
    times ($-level_orig)-(MAP_W*MAP_H) db 0

; ---- variables ---------------------------------------------------------------
tick_count  dw 0               ; incremented by timer_isr
last_tick   dw 0
sec_sub     db 0               ; ticks inside the current second (ISR)
sec_pending db 0               ; elapsed seconds not yet applied to the clock (ISR)
bios_acc    dw 0               ; accumulator for chaining to the BIOS handler
key_run     db 0
space_prev  db 0
facing      db 0               ; 0 right, 1 left
frame_ctr   db 0
game_state  db 0               ; 0 playing, 1 level complete
dead        db 0
act_count   db 0
coins       db 0
lives       db 3
; ---- hero data (Module 9): kept together ----
on_ground   db 0
mario_hp    db 1               ; 1 = Small, 2 = Super (form follows HP)
invuln      dw 0               ; invulnerability frames left
stomp_chain dw 0
mario_x     dw MARIO_START_X   ; whole pixels
mario_xf    db 0               ; fraction (must follow mario_x)
mario_y     dw MARIO_START_Y   ; top of sprite
mario_yf    db 0               ; fraction (must follow mario_y)
mario_vx    dw 0
mario_vy    dw 0
mario_h     dw 16
camera_x    dw 0
prev_feet   dw 0
time_left   dw CLOCK_START
score       dw 0,0             ; 32-bit
backseg     dw 0
last_tile_ofs dw 0
pc_x        dw 0
state       dw ST_TITLE
state_timer dw 0
menu_sel    db 0
win_phase   db 0
flag_col    dw 0
lc_score    dw 0,0
lc_bonus    dw 0
txt_x       dw 0
txt_y       dw 0
txt_sc      dw 1
dc_row      dw 0
dc_col      dw 0
dc_bits     db 0
ro_l1       dw 0
ro_t1       dw 0
ro_r1       dw 0
ro_b1       dw 0
ro_l2       dw 0
ro_t2       dw 0
ro_r2       dw 0
ro_b2       dw 0
sp_x        dw 0
sp_y        dw 0
sp_sy       dw 0
sp_w        dw 0
sp_h        dw 0
sp_fl       dw 0
spr_flags   dw 0
old8        dw 0,0
old9        dw 0,0
color       db 0
sx          dw 0
sy          dw 0
u           dw 0
u2          dw 0
u3          dw 0
u5          dw 0
numx        dw 0
nd          dw 0
d_col0      dw 0
d_xoff      dw 0
d_r         dw 0
d_i         dw 0
t_c0        dw 0
t_c1        dw 0
t_r         dw 0
t_r1        dw 0

section .bss
level_work  resb MAP_W*MAP_H   ; working copy of the map (bricks break, coins vanish)
entities    resb MAX_ENT*E_SIZE
keys        resb 128           ; key-state table, index = scan code
edges       resb 128           ; 1 = key newly pressed (menus, pause)

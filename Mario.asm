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
    jc no_memory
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
;  Graphics code (Modules 2, 3, 4, 5): video primitives, tile drawing, DrawSprite,
;  frame buffer.  See GRAPHICS.INC
; ===========================================================================
%include "GRAPHICS.INC"

; ===========================================================================
;  Data
; ===========================================================================
msg_nomem   db 'Not enough memory$'
solid_set   db 'G','B','?','M','U','P','S'
stomp_table dw 100,200,400,500,800,1000,2000,4000,5000,8000

%include "SPRITES.INC"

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

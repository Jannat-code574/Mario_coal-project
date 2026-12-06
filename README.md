# Super Mario Engine (EL2003 COAL Semester Project)

A 16-bit side-scrolling platform game written in x86 assembly (NASM) for DOS, run in DOSBox.
VGA mode 13h (320x200, 256 colours), one 60 x 12 tile level, Small/Super Mario, Goombas, Koopas and shells.



## Build and run

1. Put `MARIO.ASM`, `SPRITES.INC` and `BUILD.BAT` in one folder (for example `src/`).
2. Build with NASM: `nasm mario.asm -f bin -o mario.com` (or run `BUILD.BAT`).
3. In DOSBox:
   ```
   mount c C:\path\to\src
   c:
   mario.com
   ```
   For the Module 2 colour test screen build with: `nasm mario.asm -f bin -dTEST_SCREEN -o mario.com`.

## Controls

| Key | Action |
|-----|--------|
| Left / Right arrow | Walk (also steer in the air) |
| Shift | Hold to run |
| Space | Jump (hold for a higher jump), only from the ground |
| Up / Down | Move the menu highlight |
| Enter | Select / continue on end screens |
| P | Pause / resume |
| Esc | Back to title; exit to DOS from the title |

There are no debug keys.

## Memory choices

* The program is one 64 KB `.COM` segment (ORG 100h) holding code, data and stack.
* The frame buffer is a second 64,000-byte segment. At start the program shrinks its own memory block
  (INT 21h, AH = 4Ah) and then allocates 0FA0h paragraphs (AH = 48h). The segment is kept in `backseg`.
  If allocation fails the program prints a message and exits.
* Two copies of the map are kept: `level_orig` (never changed) and `level_work` (changed by blocks and coins).
  `ResetMap` copies the original back with one `REP MOVSB`.
* Entities (Goombas, Koopas, shells, mushrooms) live in a table of 9-byte records in `.bss`.

## Game states

A state variable indexes two jump tables (update and draw): TITLE, PLAYING, PAUSED, DYING, LIFE LOST,
WIN SEQUENCE, LEVEL COMPLETE and GAME OVER. TITLE leads to PLAYING with Enter on START; P toggles
PLAYING and PAUSED; Esc returns to TITLE. A death goes to DYING, then LIFE LOST (lives left) or GAME OVER.
Touching the flag pole goes to WIN SEQUENCE, then LEVEL COMPLETE. Enter on the end screens returns to TITLE.
EXIT (from the title) restores the keyboard and timer vectors and the timer rate, returns to text mode and ends.

## Deviations from the manual

* Physics constants were tuned (friction, gravity, maximum fall speed, jump speed differ from Appendix A.5);
  the checks of Section 5.2 still apply.
* The camera is updated right after Mario moves, before enemies, instead of as step 8 of Section 5.13.
* Tile codes are ASCII characters in the map (G, B, ?, M, U, P, S, C, F) instead of numbers.
* Only some procedures (PutPixel, FillRect, DrawSprite) pass parameters on the stack; others use registers.

## Bonus features

None.

## Known limitations

* The bitmap font has digits and capital letters only.
* No debug keys: the 100-coin life and the clock reaching zero must be tested by normal play.
* One level only; no sound.

`mooreader.h` was obtained from: https://github.com/dbalsom/XTCE-Blue/blob/500e7eeee68c0193a2b4f2d6f6995abaa4f9a849/src/moo/mooreader.h

More information about the MOO file format can be found at: https://github.com/dbalsom/moo

---

MOO tests under `irq/` were generated using a massive Python reference model of the 8088, which is not committed. Behavior follows XTCE-Blue, except INTR is inhibited for POP SS only (like MartyPC). I don't know why.

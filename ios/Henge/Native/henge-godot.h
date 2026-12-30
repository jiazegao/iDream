/* What a Godot game's data file (NAME.pck) says about the game. */
#ifndef HENGE_GODOT_H
#define HENGE_GODOT_H

typedef struct HengeGodotGame {
    int major, minor;  /* the Godot that made it: 4 and 3 for Godot 4.3 */
    int compatibility; /* 1 if it draws with Godot 4's Compatibility renderer, which on a Mac is the Mac's OpenGL */
} HengeGodotGame;

/* Reads the file at path. 0, or -1 if it is not a Godot data file (or cannot be read). */
int henge_godot_read(const char *path, HengeGodotGame *game);

/* The options for Godot, up to a NULL, that make the game draw with Metal: iOS has no OpenGL of the Mac's kind. */
const char *const *henge_godot_options(const HengeGodotGame *game);

#endif

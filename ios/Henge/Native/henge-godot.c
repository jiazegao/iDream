/* A Godot game's data file: "GDPC", then the format's version and Godot's (major, minor, patch), all 32-bit little
   endian; the rest of the header, the list of files and their data differ between versions (Godot's
   core/io/file_access_pack.cpp). One of the files is project.binary, the game's settings: each one's name and its
   value, both with their length in front (core/config/project_settings.cpp). */
#include "henge-godot.h"

#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static uint32_t le32(const unsigned char *p) { return p[0] | (uint32_t)p[1] << 8 | (uint32_t)p[2] << 16 | (uint32_t)p[3] << 24; }

/* The setting that picks the Compatibility renderer, exactly as project.binary holds it: a name of 35 bytes, a value
   of 24, which is a string (Godot's type 4) of 16. Looked for in the whole file rather than through its list of files,
   whose layout Godot keeps changing. */
static const char COMPATIBILITY[] = "\x23\0\0\0rendering/renderer/rendering_method"
                                    "\x18\0\0\0\x04\0\0\0\x10\0\0\0gl_compatibility";
enum { LENGTH = sizeof COMPATIBILITY - 1, CHUNK = 1 << 20 };

static int uses_compatibility(FILE *f) {
    char *buf = malloc(LENGTH + CHUNK);
    size_t kept = 0, got;
    int found = 0;
    while (buf && !found && (got = fread(buf + kept, 1, CHUNK, f)) > 0) {
        size_t n = kept + got;
        found = memmem(buf, n, COMPATIBILITY, LENGTH) != NULL;
        kept = n < LENGTH - 1 ? n : LENGTH - 1; /* it may run on into the next chunk */
        memmove(buf, buf + n - kept, kept);
    }
    free(buf);
    return found;
}

int henge_godot_read(const char *path, HengeGodotGame *game) {
    memset(game, 0, sizeof *game);
    FILE *f = fopen(path, "rb");
    if (!f) return -1;
    unsigned char header[20];
    int ok = fread(header, 1, sizeof header, f) == sizeof header && !memcmp(header, "GDPC", 4);
    if (ok) {
        game->major = (int)le32(header + 8);
        game->minor = (int)le32(header + 12);
        game->compatibility = game->major >= 4 && uses_compatibility(f);
    }
    fclose(f);
    return ok ? 0 : -1;
}

/* From 4.5 on a Mac game carries a copy of ANGLE that draws with Metal, which keeps the look of the Compatibility
   renderer. Before, that ANGLE was itself on the Mac's OpenGL, or not there (platform/macos/gl_manager_macos_angle.mm):
   Godot's Mobile renderer, which every Mac game has as well, draws the game instead. */
const char *const *henge_godot_options(const HengeGodotGame *game) {
    static const char *const none[] = {NULL};
    static const char *const angle[] = {"--rendering-driver", "opengl3_angle", NULL};
    static const char *const mobile[] = {"--rendering-method", "mobile", NULL};
    if (!game->compatibility) return none;
    return game->major > 4 || game->minor >= 5 ? angle : mobile;
}

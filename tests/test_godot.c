/* What henge_godot_read makes of Godot data files, on small ones written here in Godot's own layouts. */
#include "henge-godot.h"

#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

enum { HEADER = 20, PIECE = 1 << 20 }; /* henge_godot_read takes the header, then the rest in pieces of 1 MB */

static int checks, failures;
static const char *path = "test-godot.pck";
static unsigned char pack[2 * PIECE + 1024];
static size_t length;

static void check(int condition, const char *name) {
    checks++;
    if (!condition) {
        failures++;
        fprintf(stderr, "FAIL: %s\n", name);
    }
}

static void put(const void *bytes, size_t n) {
    memcpy(pack + length, bytes, n);
    length += n;
}
static void put32(uint32_t v) {
    unsigned char b[4] = {v & 0xFF, v >> 8 & 0xFF, v >> 16 & 0xFF, v >> 24};
    put(b, sizeof b);
}

/* A setting as project.binary holds it. */
static void put_setting(const char *name, const char *text) {
    uint32_t n = (uint32_t)strlen(text), padded = (n + 3) & ~3u;
    put32((uint32_t)strlen(name));
    put(name, strlen(name));
    put32(8 + padded);
    put32(4); /* a string */
    put32(n);
    put(text, n);
    put("\0\0\0", padded - n);
}

static void write_file(const void *bytes, size_t n) {
    FILE *f = fopen(path, "wb");
    if (!f || fwrite(bytes, 1, n, f) != n || fclose(f)) exit(2);
}

/* A data file whose settings start at a given place, after the header. */
static void write_pack(uint32_t format, uint32_t major, uint32_t minor, size_t settings_at, const char *name, const char *text) {
    memset(pack, '.', sizeof pack);
    length = 0;
    put("GDPC", 4);
    put32(format);
    put32(major);
    put32(minor);
    put32(1); /* patch */
    length = settings_at;
    put("ECFG", 4);
    put32(2);
    put_setting("application/config/name", "A game");
    if (name) put_setting(name, text);
    write_file(pack, length + 300);
}

static int compatibility(const char *name, const char *text, size_t settings_at) {
    HengeGodotGame game;
    write_pack(2, 4, 3, settings_at, name, text);
    return henge_godot_read(path, &game) ? -1 : game.compatibility;
}

/* Whether a game is started with these two options, or with none (NULL). */
static int started_with(int major, int minor, int compatibility, const char *option, const char *value) {
    const char *const *options = henge_godot_options(&(HengeGodotGame){major, minor, compatibility});
    if (!option) return !options[0];
    return options[0] && !strcmp(options[0], option) && options[1] && !strcmp(options[1], value) && !options[2];
}

int main(void) {
    static const char *const method = "rendering/renderer/rendering_method";
    HengeGodotGame game;

    check(started_with(4, 5, 1, "--rendering-driver", "opengl3_angle") && started_with(4, 8, 1, "--rendering-driver", "opengl3_angle") &&
              started_with(5, 0, 1, "--rendering-driver", "opengl3_angle"), "Compatibility from 4.5 on: ANGLE, on Metal");
    check(started_with(4, 0, 1, "--rendering-method", "mobile") && started_with(4, 2, 1, "--rendering-method", "mobile") &&
              started_with(4, 4, 1, "--rendering-method", "mobile"), "Compatibility before 4.5: the Mobile renderer");
    check(started_with(4, 8, 0, NULL, NULL) && started_with(4, 3, 0, NULL, NULL) && started_with(3, 6, 0, NULL, NULL), "any other game: as it is");

    write_pack(3, 4, 5, 200, method, "gl_compatibility");
    check(!henge_godot_read(path, &game) && game.major == 4 && game.minor == 5 && game.compatibility == 1, "a Compatibility game made with 4.5");
    write_pack(1, 3, 6, 200, NULL, NULL);
    check(!henge_godot_read(path, &game) && game.major == 3 && game.minor == 6 && !game.compatibility, "a game made with 3.6");

    check(compatibility(NULL, NULL, 200) == 0, "no renderer chosen: Forward+");
    check(compatibility(method, "forward_plus", 200) == 0, "Forward+");
    check(compatibility(method, "mobile", 200) == 0, "Mobile");
    check(compatibility("rendering/renderer/rendering_method.mobile", "gl_compatibility", 200) == 0, "Compatibility on phones only");

    /* The setting starts 55 bytes into the settings and is 67 long: every way it can lie across the end of the first
       piece and of the second, and whole on either side. */
    int missed = 0;
    for (int piece = 1; piece <= 2; piece++)
        for (size_t end = HEADER + (size_t)piece * PIECE, at = end - 125; at < end - 50; at++)
            missed += compatibility(method, "gl_compatibility", at) != 1;
    check(!missed, "the setting across the end of a piece");

    write_file("not a pack, though long enough to hold its header", 49);
    check(henge_godot_read(path, &game) == -1, "some other file");
    write_file("GDPC", 4);
    check(henge_godot_read(path, &game) == -1, "a file cut short");
    remove(path);
    check(henge_godot_read(path, &game) == -1, "no file");

    printf("%s godot: %d checks, %d failed\n", failures ? "FAIL" : "PASS", checks, failures);
    return failures != 0;
}

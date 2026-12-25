/*
 * Boots the machine without any UI and drives it through the same bridge API
 * that the iOS app uses. See engine/test/run-headless.sh.
 *
 * Usage: headless-boot <script> <output-directory> -- <qemu arguments>
 *
 * The script holds one command per line:
 *   wait <seconds>            sleep in host time
 *   lit <percent> <seconds>   wait until at least <percent> of the pixels are
 *                             not black for a second
 *   dark <seconds>            wait until the screen is black
 *                             (both fail the run after <seconds>)
 *   shot <name>               write the current frame to <name>.ppm
 *   touch <x> <y> <0|1>       send one touch event (panel fractions)
 *   tap <x> <y>               press and release
 *   drag <x0> <y0> <x1> <y1> <ms>
 *   button <0-3> <0|1>        see qemu_ios_button
 *   press <0-3>               press and release back to back
 *   pause <0|1>
 *   quit
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include "QEMUBridge.h"

void qemu_init(int argc, char **argv);
int qemu_main_loop(void);
void qemu_cleanup(int status);
void qemu_system_shutdown_request(int reason);

static const char *script_path, *output_directory;
static struct timespec started;

static double elapsed(void)
{
    struct timespec now;
    clock_gettime(CLOCK_MONOTONIC, &now);
    return now.tv_sec - started.tv_sec +
           (now.tv_nsec - started.tv_nsec) / 1e9;
}

static unsigned char pixels[2048 * 2048 * 4];
static int failures;

/* Share of pixels that are not black, in percent, or -1 without a frame. */
static double lit_percent(qemu_ios_frame_info *info)
{
    long lit = 0;

    if (!qemu_ios_display_copy(pixels, sizeof(pixels), info)) {
        return -1;
    }
    for (int i = 0; i < info->width * info->height; i++) {
        unsigned char *p = pixels + i * 4;
        lit += p[0] || p[1] || p[2];
    }
    return 100.0 * lit / (info->width * info->height);
}

static void await_screen(bool lit, double percent, double timeout)
{
    double deadline = elapsed() + timeout, lit_since = elapsed();
    qemu_ios_frame_info info = { 0 };
    double now = -1;

    while (elapsed() < deadline) {
        now = lit_percent(&info);
        if (now < percent) {
            lit_since = elapsed();
        }
        if (lit ? elapsed() - lit_since > 1.0
                : now >= 0 && now < 0.5) {
            fprintf(stderr, "[%6.1fs] screen is %s (%.1f%% lit)\n", elapsed(),
                    lit ? "lit" : "dark", now);
            return;
        }
        usleep(100000);
    }
    failures++;
    fprintf(stderr, "[%6.1fs] FAIL: screen is not %s after %.0fs (%.1f%% "
            "lit)\n", elapsed(), lit ? "lit" : "dark", timeout, now);
}

static void shot(const char *name)
{
    qemu_ios_frame_info info;
    char path[1024];
    double lit = lit_percent(&info);
    FILE *out;

    if (lit < 0) {
        fprintf(stderr, "[%6.1fs] %s: no frame\n", elapsed(), name);
        return;
    }
    snprintf(path, sizeof(path), "%s/%s.ppm", output_directory, name);
    out = fopen(path, "wb");
    if (!out) {
        perror(path);
        return;
    }
    fprintf(out, "P6\n%d %d\n255\n", info.width, info.height);
    for (int i = 0; i < info.width * info.height; i++) {
        unsigned char *p = pixels + i * 4;
        unsigned char rgb[3] = { p[2], p[1], p[0] };
        fwrite(rgb, 1, 3, out);
    }
    fclose(out);
    fprintf(stderr, "[%6.1fs] %s: %dx%d, frame %llu, %.1f%% lit\n", elapsed(),
            name, info.width, info.height, (unsigned long long)info.sequence,
            lit);
}

static void *run_script(void *unused)
{
    char line[256], name[128];
    float x0, y0, x1, y1, seconds;
    int a, b;
    FILE *script = fopen(script_path, "r");

    if (!script) {
        perror(script_path);
        exit(2);
    }
    while (fgets(line, sizeof(line), script)) {
        if (sscanf(line, "wait %f", &seconds) == 1) {
            usleep(seconds * 1e6);
        } else if (sscanf(line, "lit %f %f", &x0, &seconds) == 2) {
            await_screen(true, x0, seconds);
        } else if (sscanf(line, "dark %f", &seconds) == 1) {
            await_screen(false, 0, seconds);
        } else if (sscanf(line, "shot %127s", name) == 1) {
            shot(name);
        } else if (sscanf(line, "touch %f %f %d", &x0, &y0, &a) == 3) {
            qemu_ios_send_touch(x0, y0, a);
        } else if (sscanf(line, "tap %f %f", &x0, &y0) == 2) {
            qemu_ios_send_touch(x0, y0, true);
            qemu_ios_send_touch(x0, y0, false);
        } else if (sscanf(line, "drag %f %f %f %f %d", &x0, &y0, &x1, &y1,
                          &a) == 5) {
            int steps = a / 16 + 1;
            for (int i = 0; i <= steps; i++) {
                float t = (float)i / steps;
                qemu_ios_send_touch(x0 + (x1 - x0) * t, y0 + (y1 - y0) * t,
                                    true);
                usleep(16000);
            }
            qemu_ios_send_touch(x1, y1, false);
        } else if (sscanf(line, "button %d %d", &a, &b) == 2) {
            qemu_ios_send_button(a, b);
        } else if (sscanf(line, "press %d", &a) == 1) {
            qemu_ios_send_button(a, true);
            qemu_ios_send_button(a, false);
        } else if (sscanf(line, "pause %d", &a) == 1) {
            qemu_ios_set_paused(a);
        } else if (!strncmp(line, "quit", 4)) {
            break;
        } else if (line[0] != '\n' && line[0] != '#') {
            fprintf(stderr, "bad script line: %s", line);
        }
    }
    fclose(script);
    qemu_system_shutdown_request(2 /* SHUTDOWN_CAUSE_HOST_QMP_QUIT */);
    return NULL;
}

int main(int argc, char **argv)
{
    pthread_t thread;
    int status;

    if (argc < 5 || strcmp(argv[3], "--")) {
        fprintf(stderr, "usage: %s <script> <output-directory> -- "
                "<qemu arguments>\n", argv[0]);
        return 2;
    }
    script_path = argv[1];
    output_directory = argv[2];
    clock_gettime(CLOCK_MONOTONIC, &started);
    argv[3] = argv[0];

    qemu_init(argc - 3, argv + 3);
    if (!qemu_ios_bridge_attach()) {
        fprintf(stderr, "no graphic console\n");
        return 1;
    }
    pthread_create(&thread, NULL, run_script, NULL);
    status = qemu_main_loop();
    qemu_ios_bridge_detach();
    pthread_join(thread, NULL);
    qemu_cleanup(status);
    fprintf(stderr, "[%6.1fs] clean exit, status %d\n", elapsed(), status);
    return status ? status : failures != 0;
}

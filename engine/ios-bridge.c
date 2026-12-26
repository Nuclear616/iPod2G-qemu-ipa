/*
 * Display and input bridge for embedding the iPod touch 2G machine in an app.
 *
 * Frames: a DisplayChangeListener copies the console surface into a mailbox
 * which always holds the newest picture. The app polls it at its own refresh
 * rate, so a slow UI can never stall the guest or build up a backlog.
 *
 * Input: the app may call in from any thread. Events go into a FIFO that is
 * drained by a bottom half on the main loop, where the BQL is held. The guest
 * side has a single pending touch frame and samples the buttons from an
 * interrupt handler, so consecutive press/release events are spaced out in
 * guest time; otherwise a quick tap would be overwritten before it is read.
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */
#include "qemu/osdep.h"
#include "qemu/main-loop.h"
#include "qemu/timer.h"
#include "exec/cpu-common.h"
#include "sysemu/runstate.h"
#include "ui/console.h"
#include "ui/input.h"
#include "ui/surface.h"
#include "QEMUBridge.h"

#define IOS_REFRESH_INTERVAL_MS 16
#define IOS_INPUT_QUEUE_SIZE 256

/* Minimum guest time to leave after an event before delivering the next one. */
#define IOS_TOUCH_DOWN_HOLD_MS 50
/* The multitouch device reports "finger gone" 100 ms after the release. */
#define IOS_TOUCH_UP_HOLD_MS 120
#define IOS_BUTTON_HOLD_MS 80

typedef enum {
    IOS_EVENT_TOUCH,
    IOS_EVENT_BUTTON,
} IosEventType;

typedef struct {
    IosEventType type;
    bool down;
    int x, y;
    QKeyCode key;
} IosEvent;

static const QKeyCode ios_button_keys[] = {
    [QEMU_IOS_BUTTON_HOME] = Q_KEY_CODE_H,
    [QEMU_IOS_BUTTON_POWER] = Q_KEY_CODE_P,
    [QEMU_IOS_BUTTON_VOLUME_UP] = Q_KEY_CODE_EQUAL,
    [QEMU_IOS_BUTTON_VOLUME_DOWN] = Q_KEY_CODE_MINUS,
};

/* Frame mailbox, protected by frame_lock. */
static pthread_mutex_t frame_lock = PTHREAD_MUTEX_INITIALIZER;
static uint8_t *frame_pixels;
static size_t frame_capacity;
static qemu_ios_frame_info frame_info;
static uint64_t frame_sequence; /* also read without the lock */

/* Input queue, protected by input_lock. */
static pthread_mutex_t input_lock = PTHREAD_MUTEX_INITIALIZER;
static IosEvent input_queue[IOS_INPUT_QUEUE_SIZE];
static unsigned input_head, input_count;
static bool input_touching;   /* state after the newest queued event */
static bool pause_requested;
static QEMUBH *input_bh;      /* NULL while detached */

/* Only used on the main loop. */
static DisplayChangeListener ios_dcl;
static DisplaySurface *ios_surface;
static bool ios_dirty;
static QEMUTimer *input_timer;
static int64_t input_not_before;
static bool guest_touching;
static bool guest_paused;

/* ---- display ---- */

static void ios_publish_frame(void)
{
    int width, height, src_stride, dst_stride;
    const uint8_t *src;
    size_t size;
    bool changed;

    if (!ios_surface || surface_format(ios_surface) != PIXMAN_x8r8g8b8) {
        return;
    }
    width = surface_width(ios_surface);
    height = surface_height(ios_surface);
    src = surface_data(ios_surface);
    src_stride = surface_stride(ios_surface);
    dst_stride = width * 4;
    size = (size_t)dst_stride * height;

    pthread_mutex_lock(&frame_lock);
    changed = frame_sequence == 0 || frame_info.width != width ||
              frame_info.height != height;
    if (size > frame_capacity) {
        frame_pixels = g_realloc(frame_pixels, size);
        frame_capacity = size;
    }
    /*
     * The LCD model redraws the whole panel on every refresh, so compare with
     * the last picture to avoid waking the UI when nothing has moved.
     */
    for (int y = 0; y < height; y++) {
        const uint8_t *from = src + (size_t)y * src_stride;
        uint8_t *to = frame_pixels + (size_t)y * dst_stride;

        if (changed || memcmp(to, from, dst_stride)) {
            memcpy(to, from, dst_stride);
            changed = true;
        }
    }
    if (changed) {
        frame_info.width = width;
        frame_info.height = height;
        frame_info.stride = dst_stride;
        frame_info.sequence = frame_sequence + 1;
        qatomic_store_release(&frame_sequence, frame_info.sequence);
    }
    pthread_mutex_unlock(&frame_lock);
}

static void ios_dpy_update(DisplayChangeListener *dcl, int x, int y,
                           int w, int h)
{
    ios_dirty = true;
}

static void ios_dpy_switch(DisplayChangeListener *dcl,
                           DisplaySurface *new_surface)
{
    ios_surface = new_surface;
    ios_dirty = true;
}

static void ios_dpy_refresh(DisplayChangeListener *dcl)
{
    graphic_hw_update(dcl->con);
    if (ios_dirty) {
        ios_dirty = false;
        ios_publish_frame();
    }
}

static const DisplayChangeListenerOps ios_dcl_ops = {
    .dpy_name = "ios",
    .dpy_refresh = ios_dpy_refresh,
    .dpy_gfx_update = ios_dpy_update,
    .dpy_gfx_switch = ios_dpy_switch,
};

uint64_t qemu_ios_display_sequence(void)
{
    return qatomic_load_acquire(&frame_sequence);
}

bool qemu_ios_display_copy(void *destination, size_t capacity,
                           qemu_ios_frame_info *info)
{
    bool ok;
    size_t size;

    pthread_mutex_lock(&frame_lock);
    size = (size_t)frame_info.stride * frame_info.height;
    ok = size != 0 && destination && capacity >= size;
    if (ok) {
        memcpy(destination, frame_pixels, size);
    }
    if (info) {
        *info = frame_info;
    }
    pthread_mutex_unlock(&frame_lock);
    return ok;
}

/* ---- input ---- */

static void ios_queue_position(const IosEvent *event)
{
    qemu_input_queue_abs(ios_dcl.con, INPUT_AXIS_X, event->x,
                         INPUT_EVENT_ABS_MIN, INPUT_EVENT_ABS_MAX);
    qemu_input_queue_abs(ios_dcl.con, INPUT_AXIS_Y, event->y,
                         INPUT_EVENT_ABS_MIN, INPUT_EVENT_ABS_MAX);
}

/* Returns how long the guest needs before it can take another event. */
static int ios_deliver(const IosEvent *event)
{
    if (event->type == IOS_EVENT_BUTTON) {
        qemu_input_event_send_key_qcode(ios_dcl.con, event->key, event->down);
        return IOS_BUTTON_HOLD_MS;
    }

    if (event->down == guest_touching) {
        ios_queue_position(event);
        qemu_input_event_sync();
        return 0;
    }

    guest_touching = event->down;
    if (event->down) {
        /*
         * The device derives velocity from the previous position. Move there
         * first so that a new touch does not appear to fly in from wherever
         * the last one ended.
         */
        ios_queue_position(event);
        qemu_input_event_sync();
    }
    ios_queue_position(event);
    qemu_input_queue_btn(ios_dcl.con, INPUT_BUTTON_LEFT, event->down);
    qemu_input_event_sync();
    return event->down ? IOS_TOUCH_DOWN_HOLD_MS : IOS_TOUCH_UP_HOLD_MS;
}

static bool ios_is_move(const IosEvent *event)
{
    return event->type == IOS_EVENT_TOUCH && event->down == guest_touching;
}

static void ios_drain_input(void *opaque)
{
    bool pause;

    pthread_mutex_lock(&input_lock);
    pause = pause_requested;
    pthread_mutex_unlock(&input_lock);
    if (pause != guest_paused) {
        guest_paused = pause;
        if (pause) {
            vm_stop(RUN_STATE_PAUSED);
        } else {
            vm_start();
        }
    }

    while (!guest_paused) {
        int64_t now = qemu_clock_get_ms(QEMU_CLOCK_VIRTUAL);
        IosEvent event;
        int hold;

        pthread_mutex_lock(&input_lock);
        if (!input_count) {
            pthread_mutex_unlock(&input_lock);
            return;
        }
        event = input_queue[input_head];
        if (now < input_not_before && !ios_is_move(&event)) {
            pthread_mutex_unlock(&input_lock);
            timer_mod(input_timer, input_not_before);
            return;
        }
        input_head = (input_head + 1) % IOS_INPUT_QUEUE_SIZE;
        input_count--;
        pthread_mutex_unlock(&input_lock);

        hold = ios_deliver(&event);
        if (hold) {
            input_not_before = now + hold;
        }
    }
}

/* Called with input_lock held. */
static void ios_enqueue(const IosEvent *event)
{
    if (input_count == IOS_INPUT_QUEUE_SIZE) {
        return;
    }
    input_queue[(input_head + input_count) % IOS_INPUT_QUEUE_SIZE] = *event;
    input_count++;
    qemu_bh_schedule(input_bh);
}

static int ios_scale(float fraction)
{
    /* Written so that NaN ends up at zero. */
    if (!(fraction > 0.0f)) {
        return INPUT_EVENT_ABS_MIN;
    }
    return MIN(fraction, 1.0f) * INPUT_EVENT_ABS_MAX;
}

void qemu_ios_send_touch(float x, float y, bool down)
{
    IosEvent event = {
        .type = IOS_EVENT_TOUCH,
        .down = down,
        .x = ios_scale(x),
        .y = ios_scale(y),
    };

    pthread_mutex_lock(&input_lock);
    if (input_bh && (down || input_touching)) {
        IosEvent *last = NULL;

        if (input_count > 1) {
            last = &input_queue[(input_head + input_count - 1) %
                                IOS_INPUT_QUEUE_SIZE];
        }
        /* Collapse a run of moves, but keep the event that starts a touch. */
        if (down && input_touching && last && last->type == IOS_EVENT_TOUCH &&
            last->down) {
            const IosEvent *before =
                &input_queue[(input_head + input_count - 2) %
                             IOS_INPUT_QUEUE_SIZE];
            if (before->type == IOS_EVENT_TOUCH && before->down) {
                last->x = event.x;
                last->y = event.y;
                pthread_mutex_unlock(&input_lock);
                return;
            }
        }
        ios_enqueue(&event);
        input_touching = down;
    }
    pthread_mutex_unlock(&input_lock);
}

void qemu_ios_send_button(qemu_ios_button button, bool down)
{
    IosEvent event = { .type = IOS_EVENT_BUTTON, .down = down };

    if ((unsigned)button >= ARRAY_SIZE(ios_button_keys)) {
        return;
    }
    event.key = ios_button_keys[button];

    pthread_mutex_lock(&input_lock);
    if (input_bh) {
        ios_enqueue(&event);
    }
    pthread_mutex_unlock(&input_lock);
}

void qemu_ios_set_paused(bool paused)
{
    pthread_mutex_lock(&input_lock);
    pause_requested = paused;
    if (input_bh) {
        qemu_bh_schedule(input_bh);
    }
    pthread_mutex_unlock(&input_lock);
}

/* ---- lifecycle ---- */

bool qemu_ios_bridge_attach(void)
{
    QemuConsole *con = NULL;

    for (int i = 0; (con = qemu_console_lookup_by_index(i)) != NULL; i++) {
        if (qemu_console_is_graphic(con)) {
            break;
        }
    }
    if (!con) {
        return false;
    }

    input_timer = timer_new_ms(QEMU_CLOCK_VIRTUAL, ios_drain_input, NULL);

    ios_dcl.con = con;
    ios_dcl.ops = &ios_dcl_ops;
    register_displaychangelistener(&ios_dcl);
    update_displaychangelistener(&ios_dcl, IOS_REFRESH_INTERVAL_MS);

    pthread_mutex_lock(&input_lock);
    input_bh = qemu_bh_new(ios_drain_input, NULL);
    /* A pause may have been requested while the machine was starting. */
    qemu_bh_schedule(input_bh);
    pthread_mutex_unlock(&input_lock);
    return true;
}

void qemu_ios_bridge_detach(void)
{
    pthread_mutex_lock(&input_lock);
    if (input_bh) {
        qemu_bh_delete(input_bh);
        input_bh = NULL;
    }
    input_count = 0;
    input_touching = false;
    pthread_mutex_unlock(&input_lock);

    if (ios_dcl.con) {
        unregister_displaychangelistener(&ios_dcl);
        ios_dcl.con = NULL;
        ios_surface = NULL;
    }
    if (input_timer) {
        timer_free(input_timer);
        input_timer = NULL;
    }
}

/* ---- memory ---- */

/* The addresses stay valid, as some threads never end. */
static int ios_free_block(RAMBlock *block, void *opaque)
{
    void *host = qemu_ram_get_host_addr(block);
    size_t size = QEMU_ALIGN_DOWN(qemu_ram_get_used_length(block),
                                  qemu_real_host_page_size());

    if (host && size) {
        mmap(host, size, PROT_READ | PROT_WRITE,
             MAP_FIXED | MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    }
    return 0;
}

void qemu_ios_free_memory(void)
{
    qemu_ram_foreach_block(ios_free_block, NULL);
}

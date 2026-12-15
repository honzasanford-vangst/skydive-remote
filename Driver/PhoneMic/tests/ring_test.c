// Unit tests for LoopbackRing.h. Build and run: Driver/PhoneMic/build.sh test
#include "../LoopbackRing.h"
#include <stdio.h>
#include <stdlib.h>

static int failures = 0;
#define CHECK(cond) do { if (!(cond)) { printf("FAIL %s:%d %s\n", __FILE__, __LINE__, #cond); failures++; } } while (0)

static LoopbackRing ring;

static void test_round_trip(void) {
    LoopbackRing_Clear(&ring);
    float in[256], out[256];
    for (int i = 0; i < 256; i++) in[i] = (float)i / 256.0f;
    LoopbackRing_Write(&ring, 1000.0, in, 256);
    LoopbackRing_Read(&ring, 1000.0, out, 256);
    for (int i = 0; i < 256; i++) CHECK(out[i] == in[i]);
}

static void test_cleared_after_read(void) {
    LoopbackRing_Clear(&ring);
    float in[64], out[64];
    for (int i = 0; i < 64; i++) in[i] = 0.5f;
    LoopbackRing_Write(&ring, 0.0, in, 64);
    LoopbackRing_Read(&ring, 0.0, out, 64);
    LoopbackRing_Read(&ring, LOOPBACK_RING_FRAMES, out, 64); // same slots one lap later
    for (int i = 0; i < 64; i++) CHECK(out[i] == 0.0f);
}

static void test_wraps_around_end(void) {
    LoopbackRing_Clear(&ring);
    float in[100], out[100];
    for (int i = 0; i < 100; i++) in[i] = (float)(i + 1);
    double start = (double)(LOOPBACK_RING_FRAMES - 40) + 5 * (double)LOOPBACK_RING_FRAMES;
    LoopbackRing_Write(&ring, start, in, 100);
    LoopbackRing_Read(&ring, start, out, 100);
    for (int i = 0; i < 100; i++) CHECK(out[i] == in[i]);
}

static void test_unread_laps_do_not_accumulate(void) {
    LoopbackRing_Clear(&ring);
    float a[8], out[8];
    for (int i = 0; i < 8; i++) a[i] = 0.5f;
    // Written three laps in a row with no reader (e.g. Skydive not listening).
    for (int lap = 0; lap < 3; lap++) LoopbackRing_Write(&ring, 10.0 + lap * (double)LOOPBACK_RING_FRAMES, a, 8);
    LoopbackRing_Read(&ring, 10.0, out, 8);
    for (int i = 0; i < 8; i++) CHECK(out[i] == 0.5f);
}

static void test_unwritten_is_silence(void) {
    LoopbackRing_Clear(&ring);
    float out[32];
    for (int i = 0; i < 32; i++) out[i] = 9.0f;
    LoopbackRing_Read(&ring, 12345.0, out, 32);
    for (int i = 0; i < 32; i++) CHECK(out[i] == 0.0f);
}

int main(void) {
    test_round_trip();
    test_cleared_after_read();
    test_wraps_around_end();
    test_unread_laps_do_not_accumulate();
    test_unwritten_is_silence();
    if (failures) { printf("%d failure(s)\n", failures); return 1; }
    printf("ring_test: all passed\n");
    return 0;
}

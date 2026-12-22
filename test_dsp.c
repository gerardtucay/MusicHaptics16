#include <stdio.h>
#include <stdlib.h>
#include "dsp.h"
static int n[4];
static void emit(int k, float i, float s) { (void)i; (void)s; n[k]++; }
int main(void) {
    const char *name[] = {"silence", "soft pad", "120bpm kick", "120bpm noise hit", "kick after break"};
    MH m; mh_setup(&m, 12000);
    for (int sec = 0; sec < 5; sec++) {
        n[kTap] = n[kSoft] = n[kDrop] = 0;
        for (int i = 0; i < 120000; i++) {
            double t = i / 12000.0, beat = fmod(t, 0.5);
            float v = 0;
            if (sec == 1) v = 0.05 * sin(2 * M_PI * 220 * t);
            if (sec == 2 || (sec == 4 && t >= 3)) v = 0.7 * sin(2 * M_PI * 60 * t) * exp(-beat * 25);
            if (sec == 3) v = (rand() / (float)RAND_MAX - 0.5) * exp(-beat * 40);
            mh_feed(&m, v, emit);
        }
        printf("%-17s taps=%d soft=%d drops=%d (10s)\n", name[sec], n[kTap], n[kSoft], n[kDrop]);
    }
}

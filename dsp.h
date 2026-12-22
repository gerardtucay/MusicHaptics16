// plain C beat detector, shared by the tweak and test_dsp.c
#include <math.h>
enum { kTap = 1, kSoft, kDrop };
typedef void (*MHEmit)(int kind, float intensity, float sharpness);
typedef struct {
    float a, b, lp, mid, bass2, high2, avg;
    unsigned hop, count;
    double step, clk, hit, soft, loud;
} MH;

static inline void mh_setup(MH *m, double rate) {
    *m = (MH){0};
    m->a = 1 - exp(-2 * M_PI * 150 / rate);
    m->b = 1 - exp(-2 * M_PI * 2000 / rate);
    m->hop = rate / 100;
    m->step = m->hop / rate;
}

static inline void mh_feed(MH *m, float v, MHEmit emit) {
    m->lp += m->a * (v - m->lp);
    m->mid += m->b * (v - m->mid);
    m->bass2 += m->lp * m->lp;
    m->high2 += (v - m->mid) * (v - m->mid);
    if (++m->count < m->hop) return;

    float bass = sqrtf(m->bass2 / m->count), high = sqrtf(m->high2 / m->count), e = bass + high;
    m->bass2 = m->high2 = 0;
    m->count = 0;
    m->clk += m->step;

    if (e > m->avg * 1.5f + 0.02f && m->clk - m->hit > 0.09) {
        if (bass > 0.15f && m->clk - m->loud > 1.5) { // bass returns after a break
            emit(kDrop, 1, 0.1f);
        } else emit(kTap, 0.3f + e * 2, high * 2 / (e + 1e-6f));
        m->hit = m->clk;
    } else if (e > 0.01f && m->clk - m->hit > 0.15 && m->clk - m->soft > 0.12) {
        emit(kSoft, fmaxf(0.3f, e * 1.2f), 0.2f);
        m->soft = m->clk;
    }
    m->avg += 0.1f * (e - m->avg);
    if (bass > 0.15f) m->loud = m->clk;
}

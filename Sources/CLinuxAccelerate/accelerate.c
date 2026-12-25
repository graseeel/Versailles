#include "accelerate.h"

#include <math.h>
#include <stdlib.h>
#include <string.h>

#define EACH for (vDSP_Length i = 0; i < n; ++i)
#define AT(x) x[(vDSP_Stride)i * i##x]

struct OpaqueFFTSetup {
    vDSP_Length log2n;
    // Of a vDSP_DFT.
    float sign;
    // Of half a turn.
    float *cosines, *sines;
};

FFTSetup vDSP_create_fftsetup(vDSP_Length log2n, FFTRadix radix) {
    if (radix != kFFTRadix2 || log2n < 2 || log2n > 20) return NULL;
    const size_t half = (size_t)1 << (log2n - 1);
    FFTSetup setup = calloc(1, sizeof *setup);
    float *table = malloc(2 * half * sizeof *table);
    if (!setup || !table) {
        free(setup);
        free(table);
        return NULL;
    }
    *setup = (struct OpaqueFFTSetup){log2n, 0, table, table + half};
    for (size_t i = 0; i < half; ++i) {
        const double angle = M_PI * (double)i / (double)half;
        setup->cosines[i] = (float)cos(angle);
        setup->sines[i] = (float)sin(angle);
    }
    return setup;
}

void vDSP_destroy_fftsetup(FFTSetup setup) {
    if (!setup) return;
    free(setup->cosines);
    free(setup);
}

// `sign`: -1 there, 1 back. Not scaled.
static void transform(FFTSetup setup, float *restrict re, float *restrict im, size_t count, float sign) {
    for (size_t i = 1, j = 0; i < count; ++i) {
        size_t bit = count >> 1;
        for (; j & bit; bit >>= 1) j ^= bit;
        j |= bit;
        if (i >= j) continue;
        const float r = re[i], m = im[i];
        re[i] = re[j]; im[i] = im[j];
        re[j] = r; im[j] = m;
    }
    const size_t turn = (size_t)1 << setup->log2n;
    for (size_t size = 2; size <= count; size *= 2) {
        const size_t half = size / 2, step = turn / size;
        for (size_t k = 0; k < half; ++k) {
            const float c = setup->cosines[k * step], s = sign * setup->sines[k * step];
            for (size_t a = k; a < count; a += size) {
                const size_t b = a + half;
                const float r = re[b] * c - im[b] * s, m = re[b] * s + im[b] * c;
                re[b] = re[a] - r; im[b] = im[a] - m;
                re[a] += r; im[a] += m;
            }
        }
    }
}

void vDSP_fft_zrip(FFTSetup setup, const DSPSplitComplex *c, vDSP_Stride stride, vDSP_Length log2n, FFTDirection direction) {
    if (stride != 1 || log2n < 2 || log2n > setup->log2n) return;
    float *re = c->realp, *im = c->imagp;
    // Even samples and odd ones, as one complex signal of half the length: its spectrum has both, one over the other.
    const size_t half = (size_t)1 << (log2n - 1), step = (size_t)1 << (setup->log2n - log2n);
    const int forward = direction == kFFTDirection_Forward;
    if (forward) transform(setup, re, im, half, -1);
    const float first = re[0], last = im[0];
    re[0] = forward ? 2 * (first + last) : first + last;
    im[0] = forward ? 2 * (first - last) : first - last;
    for (size_t k = 1; k <= half / 2; ++k) {
        const size_t j = half - k;
        const float evenR = re[k] + re[j], evenI = im[k] - im[j], oddR = re[k] - re[j], oddI = im[k] + im[j];
        const float cosine = setup->cosines[k * step], sine = setup->sines[k * step];
        // The odd part, turned by k of the whole length and by a quarter.
        const float r = forward ? oddI * cosine - oddR * sine : -(oddI * cosine + oddR * sine);
        const float m = forward ? -(oddR * cosine + oddI * sine) : oddR * cosine - oddI * sine;
        re[k] = evenR + r; im[k] = evenI + m;
        re[j] = evenR - r; im[j] = m - evenI;
    }
    if (!forward) transform(setup, re, im, half, 1);
}

void vDSP_ctoz(const DSPComplex *c, vDSP_Stride ic, const DSPSplitComplex *z, vDSP_Stride iz, vDSP_Length n) {
    EACH {
        const DSPComplex pair = c[(vDSP_Stride)i * ic / 2];
        z->realp[(vDSP_Stride)i * iz] = pair.real;
        z->imagp[(vDSP_Stride)i * iz] = pair.imag;
    }
}

void vDSP_ztoc(const DSPSplitComplex *z, vDSP_Stride iz, DSPComplex *c, vDSP_Stride ic, vDSP_Length n) {
    EACH c[(vDSP_Stride)i * ic / 2] = (DSPComplex){z->realp[(vDSP_Stride)i * iz], z->imagp[(vDSP_Stride)i * iz]};
}

void vDSP_vclr(float *c, vDSP_Stride ic, vDSP_Length n) { EACH AT(c) = 0; }
void vDSP_vfill(const float *a, float *c, vDSP_Stride ic, vDSP_Length n) { EACH AT(c) = *a; }

void vDSP_vadd(const float *a, vDSP_Stride ia, const float *b, vDSP_Stride ib, float *c, vDSP_Stride ic, vDSP_Length n) {
    EACH AT(c) = AT(a) + AT(b);
}

void vDSP_vsub(const float *b, vDSP_Stride ib, const float *a, vDSP_Stride ia, float *c, vDSP_Stride ic, vDSP_Length n) {
    EACH AT(c) = AT(a) - AT(b);
}

void vDSP_vmul(const float *a, vDSP_Stride ia, const float *b, vDSP_Stride ib, float *c, vDSP_Stride ic, vDSP_Length n) {
    EACH AT(c) = AT(a) * AT(b);
}

void vDSP_vsmul(const float *a, vDSP_Stride ia, const float *b, float *c, vDSP_Stride ic, vDSP_Length n) {
    const float by = *b;
    EACH AT(c) = AT(a) * by;
}

void vDSP_vma(const float *a, vDSP_Stride ia, const float *b, vDSP_Stride ib, const float *c, vDSP_Stride ic, float *d,
              vDSP_Stride id, vDSP_Length n) {
    EACH AT(d) = AT(a) * AT(b) + AT(c);
}

void vDSP_vsmsma(const float *a, vDSP_Stride ia, const float *b, const float *c, vDSP_Stride ic, const float *d, float *e,
                 vDSP_Stride ie, vDSP_Length n) {
    const float one = *b, other = *d;
    EACH AT(e) = AT(a) * one + AT(c) * other;
}

void vDSP_sve(const float *a, vDSP_Stride ia, float *c, vDSP_Length n) {
    float sum = 0;
    EACH sum += AT(a);
    *c = sum;
}

void vDSP_svesq(const float *a, vDSP_Stride ia, float *c, vDSP_Length n) {
    float sum = 0;
    EACH sum += AT(a) * AT(a);
    *c = sum;
}

void vDSP_meanv(const float *a, vDSP_Stride ia, float *c, vDSP_Length n) {
    vDSP_sve(a, ia, c, n);
    *c /= (float)n;
}

void vDSP_rmsqv(const float *a, vDSP_Stride ia, float *c, vDSP_Length n) {
    vDSP_svesq(a, ia, c, n);
    *c = sqrtf(*c / (float)n);
}

void vDSP_maxmgvi(const float *a, vDSP_Stride ia, float *c, vDSP_Length *index, vDSP_Length n) {
    *c = 0;
    *index = 0;
    EACH {
        const float size = fabsf(AT(a));
        if (size <= *c) continue;
        *c = size;
        *index = i * (vDSP_Length)ia;
    }
}

void vDSP_zvmags(const DSPSplitComplex *a, vDSP_Stride ia, float *c, vDSP_Stride ic, vDSP_Length n) {
    const float *re = a->realp, *im = a->imagp;
    EACH AT(c) = re[(vDSP_Stride)i * ia] * re[(vDSP_Stride)i * ia] + im[(vDSP_Stride)i * ia] * im[(vDSP_Stride)i * ia];
}

void vDSP_zvma(const DSPSplitComplex *a, vDSP_Stride ia, const DSPSplitComplex *b, vDSP_Stride ib, const DSPSplitComplex *c,
               vDSP_Stride ic, const DSPSplitComplex *d, vDSP_Stride id, vDSP_Length n) {
    EACH {
        const vDSP_Stride at = (vDSP_Stride)i;
        const float ar = a->realp[at * ia], ai = a->imagp[at * ia], br = b->realp[at * ib], bi = b->imagp[at * ib];
        const float r = ar * br - ai * bi + c->realp[at * ic], m = ar * bi + ai * br + c->imagp[at * ic];
        d->realp[at * id] = r;
        d->imagp[at * id] = m;
    }
}

vDSP_DFT_Setup vDSP_DFT_zop_CreateSetup(vDSP_DFT_Setup previous, vDSP_Length length, vDSP_DFT_Direction direction) {
    (void)previous;
    vDSP_Length log2n = 0;
    while (((vDSP_Length)1 << log2n) < length) ++log2n;
    vDSP_DFT_Setup setup = ((vDSP_Length)1 << log2n) == length ? vDSP_create_fftsetup(log2n, kFFTRadix2) : NULL;
    if (setup) setup->sign = direction == vDSP_DFT_FORWARD ? -1 : 1;
    return setup;
}

void vDSP_DFT_Execute(vDSP_DFT_Setup setup, const float *ir, const float *ii, float *or, float *oi) {
    const size_t count = (size_t)1 << setup->log2n;
    memmove(or, ir, count * sizeof *or);
    memmove(oi, ii, count * sizeof *oi);
    transform(setup, or, oi, count, setup->sign);
}

void vDSP_hann_window(float *c, vDSP_Length n, int flag) {
    (void)flag;
    EACH c[i] = (float)(0.5 * (1 - cos(2 * M_PI * (double)i / (double)n)));
}

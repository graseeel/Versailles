#pragma once
// The calls in C of Apple's Accelerate that the sound files of the Mac layer make. Names, order of arguments and scales are
// Accelerate's.
#include <stddef.h>

typedef unsigned long vDSP_Length;
typedef long vDSP_Stride;
typedef int FFTDirection;
typedef int FFTRadix;
typedef struct OpaqueFFTSetup *FFTSetup;
typedef struct { float real, imag; } DSPComplex;
typedef struct { float *realp, *imagp; } DSPSplitComplex;
enum { kFFTDirection_Forward = 1, kFFTDirection_Inverse = -1 };
enum { kFFTRadix2 = 0 };

FFTSetup vDSP_create_fftsetup(vDSP_Length log2n, FFTRadix radix);
void vDSP_destroy_fftsetup(FFTSetup setup);
// The spectrum of real samples, packed: the last bin is in the imaginary part of the first. Twice as large on the way there.
void vDSP_fft_zrip(FFTSetup setup, const DSPSplitComplex *c, vDSP_Stride stride, vDSP_Length log2n, FFTDirection direction);
void vDSP_ctoz(const DSPComplex *c, vDSP_Stride ic, const DSPSplitComplex *z, vDSP_Stride iz, vDSP_Length n);
void vDSP_ztoc(const DSPSplitComplex *z, vDSP_Stride iz, DSPComplex *c, vDSP_Stride ic, vDSP_Length n);

void vDSP_vclr(float *c, vDSP_Stride ic, vDSP_Length n);
void vDSP_vfill(const float *a, float *c, vDSP_Stride ic, vDSP_Length n);
void vDSP_vadd(const float *a, vDSP_Stride ia, const float *b, vDSP_Stride ib, float *c, vDSP_Stride ic, vDSP_Length n);
// c = a - b: b comes first.
void vDSP_vsub(const float *b, vDSP_Stride ib, const float *a, vDSP_Stride ia, float *c, vDSP_Stride ic, vDSP_Length n);
void vDSP_vmul(const float *a, vDSP_Stride ia, const float *b, vDSP_Stride ib, float *c, vDSP_Stride ic, vDSP_Length n);
void vDSP_vsmul(const float *a, vDSP_Stride ia, const float *b, float *c, vDSP_Stride ic, vDSP_Length n);
// d = a * b + c
void vDSP_vma(const float *a, vDSP_Stride ia, const float *b, vDSP_Stride ib, const float *c, vDSP_Stride ic, float *d,
              vDSP_Stride id, vDSP_Length n);
// e = a * b + c * d, with one b and one d
void vDSP_vsmsma(const float *a, vDSP_Stride ia, const float *b, const float *c, vDSP_Stride ic, const float *d, float *e,
                 vDSP_Stride ie, vDSP_Length n);
void vDSP_sve(const float *a, vDSP_Stride ia, float *c, vDSP_Length n);
void vDSP_svesq(const float *a, vDSP_Stride ia, float *c, vDSP_Length n);
void vDSP_meanv(const float *a, vDSP_Stride ia, float *c, vDSP_Length n);
void vDSP_rmsqv(const float *a, vDSP_Stride ia, float *c, vDSP_Length n);
void vDSP_maxmgvi(const float *a, vDSP_Stride ia, float *c, vDSP_Length *index, vDSP_Length n);
void vDSP_zvmags(const DSPSplitComplex *a, vDSP_Stride ia, float *c, vDSP_Stride ic, vDSP_Length n);
// d = a * b + c
void vDSP_zvma(const DSPSplitComplex *a, vDSP_Stride ia, const DSPSplitComplex *b, vDSP_Stride ib, const DSPSplitComplex *c,
               vDSP_Stride ic, const DSPSplitComplex *d, vDSP_Stride id, vDSP_Length n);

// Of a power of two, there and back, neither scaled.
typedef struct OpaqueFFTSetup *vDSP_DFT_Setup;
typedef enum { vDSP_DFT_FORWARD = 1, vDSP_DFT_INVERSE = -1 } vDSP_DFT_Direction;
vDSP_DFT_Setup vDSP_DFT_zop_CreateSetup(vDSP_DFT_Setup previous, vDSP_Length length, vDSP_DFT_Direction direction);
void vDSP_DFT_Execute(vDSP_DFT_Setup setup, const float *ir, const float *ii, float *or, float *oi);

enum { vDSP_HANN_DENORM = 0 };
void vDSP_hann_window(float *c, vDSP_Length n, int flag);

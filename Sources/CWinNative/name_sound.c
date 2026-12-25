// The arithmetic of the small network that knows the sound of "Versailles", which on the Mac is Accelerate's
// (`VersaillesMac/Audio/SoundOfTheName.swift`): 1.5 s of sound to 40 bands of 148 moments, without its volume, and those through
// seven layers. The file has the weights in the order they are used.
#include "versailles_win_native.h"

#include <math.h>
#include <stdlib.h>
#include <string.h>

enum { WIDTH = 112, BANDS = 40, MOMENTS = 148, HOP = 160, FRAME = 400, POINTS = 512, BINS = POINTS / 2 + 1, SAMPLES = 24000 };
// Of each layer after the first: how many moments it looks at, and how many of them it keeps one of.
static const int LAYERS[][2] = {{9, 1}, {9, 2}, {11, 1}, {11, 2}, {13, 1}, {13, 1}};
enum { LAYER_COUNT = sizeof LAYERS / sizeof *LAYERS };

typedef struct {
    float filters[BANDS][BINS], hann[FRAME], cosine[POINTS], sine[POINTS];
    float weights[];
} Network;

static size_t weight_count(void) {
    size_t all = WIDTH * BANDS * 5 + WIDTH;
    for (int at = 0; at < LAYER_COUNT; ++at) all += WIDTH * LAYERS[at][0] + WIDTH + (WIDTH * WIDTH + WIDTH) * LAYERS[at][1];
    // How much each moment counts, and then the average and the peak of each channel.
    return all + WIDTH + 1 + 2 * WIDTH + 1;
}

static float whole(uint16_t half) {
    const int exponent = half >> 10 & 31, part = half & 1023;
    const float size = exponent ? ldexpf((float)(part + 1024), exponent - 25) : ldexpf((float)part, -24);
    return half >> 15 ? -size : size;
}

void *versailles_win_name_sound_load(const uint8_t *bytes, size_t size) {
    const size_t count = weight_count();
    Network *network = bytes && size == count * 2 ? malloc(sizeof *network + count * sizeof(float)) : NULL;
    if (!network) return NULL;
    for (size_t at = 0; at < count; ++at) network->weights[at] = whole((uint16_t)(bytes[2 * at] | bytes[2 * at + 1] << 8));
    const double turn = 6.283185307179586;
    for (int at = 0; at < FRAME; ++at) network->hann[at] = (float)(0.5 - 0.5 * cos(turn * at / FRAME));
    for (int at = 0; at < POINTS; ++at) {
        network->cosine[at] = (float)cos(turn * at / POINTS);
        network->sine[at] = (float)-sin(turn * at / POINTS);
    }
    // Triangles over the frequencies, from 60 to 7,600 Hz, evenly apart as the ear hears them.
    double edges[BANDS + 2];
    const double low = 2595 * log10(1 + 60.0 / 700), high = 2595 * log10(1 + 7600.0 / 700);
    for (int at = 0; at < BANDS + 2; ++at) edges[at] = 700 * (pow(10, (low + (high - low) * at / (BANDS + 1)) / 2595) - 1);
    for (int band = 0; band < BANDS; ++band) {
        for (int bin = 0; bin < BINS; ++bin) {
            const double hertz = bin * 31.25, up = (hertz - edges[band]) / (edges[band + 1] - edges[band]);
            const double down = (edges[band + 2] - hertz) / (edges[band + 2] - edges[band + 1]);
            network->filters[band][bin] = (float)fmax(0, fmin(up, down));
        }
    }
    return network;
}

void versailles_win_name_sound_unload(void *handle) { free(handle); }

// In place, with the points already in the order of their reversed bits.
static void transform(const Network *network, float *real, float *imaginary) {
    for (int half = 1; half < POINTS; half *= 2) {
        const int step = POINTS / (2 * half);
        for (int from = 0; from < POINTS; from += 2 * half) {
            for (int at = 0; at < half; ++at) {
                const float c = network->cosine[at * step], s = network->sine[at * step];
                const int a = from + at, b = a + half;
                const float x = real[b] * c - imaginary[b] * s, y = real[b] * s + imaginary[b] * c;
                real[b] = real[a] - x;
                imaginary[b] = imaginary[a] - y;
                real[a] += x;
                imaginary[a] += y;
            }
        }
    }
}

// How loud each band is at each moment, in logarithm and with the average taken out: a low voice reads as a loud one.
static void log_mel(const Network *network, const float *sound, float *mel) {
    double sum = 0;
    for (int moment = 0; moment < MOMENTS; ++moment) {
        float real[POINTS] = {0}, imaginary[POINTS] = {0};
        for (int at = 0; at < FRAME; ++at) {
            int place = 0;
            for (int bit = 1, left = at; bit < POINTS; bit *= 2, left /= 2) place = place * 2 + left % 2;
            real[place] = sound[moment * HOP + at] * network->hann[at];
        }
        transform(network, real, imaginary);
        for (int band = 0; band < BANDS; ++band) {
            float loud = 1e-6f;
            for (int bin = 0; bin < BINS; ++bin) loud += network->filters[band][bin] * (real[bin] * real[bin] + imaginary[bin] * imaginary[bin]);
            sum += mel[band * MOMENTS + moment] = logf(loud);
        }
    }
    const float mean = (float)(sum / (BANDS * MOMENTS));
    for (int at = 0; at < BANDS * MOMENTS; ++at) mel[at] -= mean;
}

// Adds to every output channel its part of all the input ones, at each moment, and its bias.
static void mix(const float **weights, const float *input, int inputs, int moments, float *output) {
    const float *bias = *weights + WIDTH * inputs;
    for (int channel = 0; channel < WIDTH; ++channel) {
        float *line = output + channel * moments;
        for (int from = 0; from < inputs; ++from) {
            const float weight = (*weights)[channel * inputs + from], *source = input + from * moments;
            for (int moment = 0; moment < moments; ++moment) line[moment] += weight * source[moment];
        }
        for (int moment = 0; moment < moments; ++moment) line[moment] += bias[channel];
    }
    *weights = bias + WIDTH;
}

static void keep_positive(float *values, int count) {
    for (int at = 0; at < count; ++at) if (values[at] < 0) values[at] = 0;
}

float versailles_win_name_sound_score(const void *handle, const float *samples) {
    const Network *network = handle;
    enum { ALL = WIDTH * MOMENTS };
    // What goes into a layer, what each channel is over time, and what comes out; the first takes five moments of all the bands
    // side by side.
    float *room = network && samples ? calloc(3 * ALL + (BANDS * 5 + BANDS) * MOMENTS, sizeof(float)) : NULL;
    if (!room) return -1;
    float *input = room, *over_time = room + ALL, *output = room + 2 * ALL, *wide = room + 3 * ALL, *mel = wide + BANDS * 5 * MOMENTS;
    const float *weights = network->weights;
    log_mel(network, samples, mel);
    for (int band = 0; band < BANDS; ++band) {
        for (int step = 0; step < 5; ++step) {
            for (int moment = 0; moment < MOMENTS; ++moment) {
                const int from = moment + step - 2;
                if (from >= 0 && from < MOMENTS) wide[(band * 5 + step) * MOMENTS + moment] = mel[band * MOMENTS + from];
            }
        }
    }
    int moments = MOMENTS;
    mix(&weights, wide, BANDS * 5, moments, input);
    keep_positive(input, ALL);
    // Each channel over time, then the channels among themselves, and what came in is added to it.
    for (int layer = 0; layer < LAYER_COUNT; ++layer) {
        const int kernel = LAYERS[layer][0], stride = LAYERS[layer][1], after = (moments + stride - 1) / stride;
        const float *bias = weights + WIDTH * kernel;
        for (int channel = 0; channel < WIDTH; ++channel) {
            for (int moment = 0; moment < after; ++moment) {
                float sum = bias[channel];
                for (int at = 0; at < kernel; ++at) {
                    const int from = moment * stride + at - kernel / 2;
                    if (from >= 0 && from < moments) sum += weights[channel * kernel + at] * input[channel * moments + from];
                }
                over_time[channel * after + moment] = sum > 0 ? sum : 0;
            }
        }
        weights = bias + WIDTH;
        memset(output, 0, ALL * sizeof(float));
        mix(&weights, over_time, WIDTH, after, output);
        if (stride == 1) {
            for (int at = 0; at < WIDTH * after; ++at) output[at] += input[at];
        } else {
            for (int channel = 0; channel < WIDTH; ++channel) {
                for (int moment = 0; moment < after; ++moment) over_time[channel * after + moment] = input[channel * moments + moment * stride];
            }
            mix(&weights, over_time, WIDTH, after, output);
        }
        keep_positive(output, WIDTH * after);
        float *swap = input;
        input = output;
        output = swap;
        moments = after;
    }
    // Of each channel, its average over the moments that matter and its peak; and of those, one number. The bias after the
    // attention changes nothing: what comes next only compares the moments.
    const float *attention = weights, *last = weights + WIDTH + 1;
    float looks[MOMENTS] = {0}, most = -INFINITY, total = 0, sum = last[2 * WIDTH];
    for (int channel = 0; channel < WIDTH; ++channel) {
        for (int moment = 0; moment < moments; ++moment) looks[moment] += attention[channel] * input[channel * moments + moment];
    }
    for (int moment = 0; moment < moments; ++moment) most = fmaxf(most, looks[moment]);
    for (int moment = 0; moment < moments; ++moment) total += looks[moment] = expf(looks[moment] - most);
    for (int channel = 0; channel < WIDTH; ++channel) {
        const float *line = input + channel * moments;
        float mean = 0, peak = line[0];
        for (int moment = 0; moment < moments; ++moment) {
            mean += line[moment] * looks[moment];
            peak = fmaxf(peak, line[moment]);
        }
        sum += mean / total * last[channel] + peak * last[WIDTH + channel];
    }
    free(room);
    return 1 / (1 + expf(-sum));
}

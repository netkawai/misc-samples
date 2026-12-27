/*
 * Minimal ALSA playback smoke test.
 *
 * Opens a PCM playback device, configures 48 kHz S16_LE stereo, and writes
 * a short sine tone. Useful to verify the raw ALSA path works without any
 * sound server (PipeWire/PulseAudio) installed.
 *
 * Build:  make
 * Usage:  ./alsa_test [device] [freq_hz] [duration_ms]
 *         ./alsa_test default 440 200
 *         ./alsa_test hw:0,0
 *
 * Note: if the ALSA "Master" mixer control is muted or at 0%, this will
 * succeed silently. Check with:  amixer -c 0 sget Master
 */
#include <alsa/asoundlib.h>
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

#ifndef M_PI
#define M_PI 3.14159265358979323846
#endif

int main(int argc, char **argv)
{
    const char *dev = argc > 1 ? argv[1] : "default";
    double freq = argc > 2 ? atof(argv[2]) : 440.0;
    int duration_ms = argc > 3 ? atoi(argv[3]) : 200;

    const unsigned int rate = 48000;
    const unsigned int channels = 2;
    const snd_pcm_uframes_t frames = (snd_pcm_uframes_t)(rate * duration_ms / 1000);

    snd_pcm_t *pcm = NULL;
    int err;

    if ((err = snd_pcm_open(&pcm, dev, SND_PCM_STREAM_PLAYBACK, 0)) < 0) {
        fprintf(stderr, "open(%s) failed: %s\n", dev, snd_strerror(err));
        return 1;
    }
    printf("open(%s) OK\n", dev);

    if ((err = snd_pcm_set_params(pcm, SND_PCM_FORMAT_S16_LE,
                                  SND_PCM_ACCESS_RW_INTERLEAVED,
                                  channels, rate, 1, 100000)) < 0) {
        fprintf(stderr, "set_params failed: %s\n", snd_strerror(err));
        snd_pcm_close(pcm);
        return 1;
    }
    printf("set_params OK (%u Hz S16_LE %u ch, %.0f Hz for %d ms)\n",
           rate, channels, freq, duration_ms);

    int16_t *buf = calloc(frames * channels, sizeof(int16_t));
    if (!buf) {
        fprintf(stderr, "out of memory\n");
        snd_pcm_close(pcm);
        return 1;
    }
    for (snd_pcm_uframes_t i = 0; i < frames; i++) {
        double t = (double)i / rate;
        int16_t s = (int16_t)(100.0 * sin(2.0 * M_PI * freq * t));
        buf[2 * i] = s;
        buf[2 * i + 1] = s;
    }

    if ((err = snd_pcm_prepare(pcm)) < 0) {
        fprintf(stderr, "prepare failed: %s\n", snd_strerror(err));
        free(buf);
        snd_pcm_close(pcm);
        return 1;
    }

    snd_pcm_sframes_t written = 0;
    while ((snd_pcm_uframes_t)written < frames) {
        snd_pcm_sframes_t n = snd_pcm_writei(
            pcm, buf + (snd_pcm_uframes_t)written * channels,
            frames - (snd_pcm_uframes_t)written);
        if (n < 0) {
            n = snd_pcm_recover(pcm, (int)n, 1);
            if (n < 0) {
                fprintf(stderr, "writei failed: %s\n", snd_strerror((int)n));
                free(buf);
                snd_pcm_close(pcm);
                return 1;
            }
        }
        written += n;
    }
    printf("writei OK (%ld frames)\n", (long)written);

    snd_pcm_drain(pcm);
    snd_pcm_close(pcm);
    free(buf);
    return 0;
}

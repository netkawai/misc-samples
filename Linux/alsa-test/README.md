# alsa-test

Minimal raw-ALSA playback smoke test. It opens a PCM playback device, sets
48 kHz S16_LE stereo, and writes a short sine tone. Useful to prove the ALSA
path works without PipeWire/PulseAudio running.

## Build and run

```sh
make
./alsa_test                  # default device, 440 Hz, 200 ms
./alsa_test hw:0,0 880 100   # device, frequency (Hz), duration (ms)
```

Requires `alsa-devel` (headers) and `libasound2` (runtime).

## Important: mixer state

A successful write can still be silent if the ALSA mixer is muted. On this
machine `Master` was at `0% [off]`, which muted playback while `Speaker` and
`Headphone` were at 100%.

```sh
amixer -c 0 sget Master
amixer -c 0 sset Master 80% unmute
speaker-test -c 2 -t wav -l 1
```

To persist mixer state without root (save in home, restore at login):

```sh
mkdir -p ~/.local/state/alsa
/usr/sbin/alsactl -f ~/.local/state/alsa/asound.state store
/usr/sbin/alsactl -f ~/.local/state/alsa/asound.state restore
```

See also `notes/alsa-chrome-audio.md` for the full diagnosis on this machine.

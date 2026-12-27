# Chrome audio on labwc / openSUSE Tumbleweed (raw ALSA)

## System state (2026-12-27)

- OS: openSUSE Tumbleweed
- Session: Wayland, `labwc` local build (`~/labwc/build/labwc`), no panel/bar
  (only `wlclock`, `wl-clip-persist`, `ptx`, wallpaper script in autostart).
- Sound card: HDA Intel PCH (Realtek ALC236 analog + HDMI).
- PipeWire audio server: **not installed/running**. Only client libraries and
  devel packages were present (`libpipewire-0_3-0`, `pipewire-modules-0_3`,
  `pipewire-spa-plugins-0_2`, `pipewire-devel`). No `pipewire`, `wireplumber`,
  `pipewire-pulse`, or `pulseaudio` binaries/services.
- `alsa-utils` was initially missing; installed afterwards
  (`alsamixer`, `amixer`, `alsactl`, `speaker-test`, `aplay`, `arecord`).
- User `kawai` is not in the `audio` group, but logind grants a seat ACL so
  `/dev/snd/*` is openable by the active user.

## Google Chrome audio behavior

- Chrome (`google-chrome-stable` 159.0.8154.112) has **no native PipeWire
  audio output backend**.
- It links `libasound.so.2` and `dlopen`s `libpulse.so.0` at runtime.
- If no PulseAudio socket exists, it logs:
  `Falling back to ALSA for audio output. PulseAudio is not available or could not be initialized.`
  and talks directly to ALSA.
- PipeWire support in Chrome is only for screen capture / camera (WebRTC
  portal), not audio output.
- With PipeWire installed, Chrome needs `pipewire-pulseaudio` (PipeWire's
  PulseAudio compatibility socket) to route through PipeWire. Without it,
  Chrome's ALSA fallback still works.

## Root cause of "Chrome has no sound"

Nothing was missing on the ALSA side: `libasound.so.2` was installed, the PCM
device opened, and a test tone wrote successfully.

The actual problem was the ALSA mixer:

```
Master:    Playback 0 [0%] [-65.25dB] [off]   <-- muted
Speaker:   Playback 87 [100%] [0.00dB] [on]
Headphone: Playback 87 [100%] [0.00dB] [on]
```

`Master` is a master switch/volume covering the outputs, so muting it silenced
playback even though Speaker/Headphone were at 100%.

### Fix

```sh
amixer -c 0 sset Master 80% unmute
speaker-test -c 2 -t wav -l 1
```

After unmuting, `speaker-test` exited 0 and `./alsa_test` wrote frames
successfully.

### Persist mixer state without sudo

`alsactl` lives in `/usr/sbin` and accepts `-f <file>`, so the state can be
saved in the home directory as a normal user (no root required):

```sh
mkdir -p ~/.local/state/alsa
/usr/sbin/alsactl -f ~/.local/state/alsa/asound.state store
# restore (e.g. from ~/.config/labwc/autostart):
/usr/sbin/alsactl -f ~/.local/state/alsa/asound.state restore
```

`~/.config/labwc/autostart` restores the saved state at login.

## Test tool

Source: `Linux/alsa-test/alsa_test.c` (Makefile + README in the same dir).
It opens a PCM device, sets 48 kHz S16_LE stereo, and writes a sine tone.

```sh
cd Linux/alsa-test
make
./alsa_test default 440 200
```

## Optional: proper sound server later

```sh
sudo zypper install pipewire wireplumber pipewire-pulseaudio
```

Waybar 0.16 from Tumbleweed is linked against `libwireplumber-0.5` and
`libpipewire-0.3`, so its `wireplumber` module is a native-PipeWire Wayland
widget (no PulseAudio needed). Standalone native-PipeWire tools in the repo:
`wiremix` (TUI), `helvum` (GTK4 patchbay), `qpwgraph` (Qt).

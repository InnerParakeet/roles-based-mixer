# Roles Based Mixer (SpliceKit plugin, "Role Bus")

Per-role and master effect busses for Final Cut Pro without compound clips. Loaded by SpliceKit at launch.

> **Two ways to get the mixer**
> - **Free:** install this plugin on [SpliceKit 3.3.9](https://github.com/elliotttate/SpliceKit/releases/latest). It also works on LateNite's SpliceKit 4.0 and 4.1.
> - **Built in:** [SpliceKit 4.2.0 or later](https://github.com/latenitefilms/SpliceKit/releases/latest) from LateNite Films already includes the mixer, so you don't need this plugin. Its installer needs one paid LateNite app from the Mac App Store. It doesn't have Ducking, which is new in this plugin.

## Requirements
- Final Cut Pro patched by [SpliceKit](https://github.com/elliotttate/SpliceKit) (Elliott Tate's v3.3.9, free) or [latenitefilms/SpliceKit](https://github.com/latenitefilms/SpliceKit) 4.0 or 4.1.
- Apple silicon Mac, macOS 14 or later.
- Tested with Final Cut Pro 12.4 and 13.0. The plugin reaches deep into Final Cut's internals, so a new Final Cut version can break it.

## Tested versions
Last updated December 26, 2026. All of these were tested on an Apple silicon Mac with macOS 27.2.1 and Final Cut Pro 13.0.1.

| SpliceKit | Mixer | Status |
|---|---|---|
| 3.3.9 | This plugin | Works. Main features tested with 1.2.3. Everything added since then, including Ducking, was only tested on SpliceKit 4.1.0. |
| 4.0.0 | This plugin | Works. Tested with 1.0.1, not with newer versions. |
| 4.1.0 | This plugin, 1.3.0 | Works. |
| 4.2.0 | Built in | Works, with two known bugs: muting during playback only takes effect after you stop and play again, and undoing a level change during playback stops playback. Both are fixed in this plugin since 1.2.4, and [the fixes have been sent to SpliceKit](https://github.com/latenitefilms/SpliceKit/pull/8). |

SpliceKit 4.2.0 uses its built-in mixer even if this plugin is installed. A combination that isn't listed hasn't been tested. If you use one, [tell us how it went](https://github.com/InnerParakeet/roles-based-mixer/issues/new?template=problem.yml).

## Install (ready-made, no developer tools needed)
1. Quit Final Cut Pro.
2. Open **Terminal** (Applications > Utilities), paste this line and press Return:

```
curl -fsSL https://raw.githubusercontent.com/InnerParakeet/roles-based-mixer/main/install.sh | bash
```

3. Open your SpliceKit copy of Final Cut Pro and look for **Splices > Roles Based Mixer**.

Run the same line again to update. To remove it, quit Final Cut Pro and run:

```
curl -fsSL https://raw.githubusercontent.com/InnerParakeet/roles-based-mixer/main/install.sh | bash -s uninstall
```

The installer downloads `RolesBasedMixer.zip` from the [latest release](https://github.com/InnerParakeet/roles-based-mixer/releases/latest), checks it against its published checksum and copies it into `~/Library/Application Support/SpliceKit/plugins/com.innerparakeet.rolebus/`. Please use the Terminal line rather than downloading the zip in a browser: macOS blocks plugins downloaded through a browser.

On first launch the plugin writes a 2-hour silent audio file (~3 MB) to `~/Library/Application Support/RoleBus/BusSilence.m4a`; the mix clips are made from it. Only one copy of the plugin runs at a time: if it is installed twice (for example on its own and inside a SpliceKit build), the second copy stays off.

## Ducking
Lowers the music (or another role) under the dialogue by itself. Select the mix component of Music, open the **Audio inspector** and tick **Ducking**. The plugin listens to both mixes in the background, finds the speech and draws the dips. Your volume line, faders and effects stay as they are, and **Convert** turns the dips into normal volume keyframes. The manual explains each setting.

What it listened to is cached in `~/Library/Caches/RolesBasedMixer/Ducking/`, which is safe to delete.

## Hardware faders (needs CommandPost)
Hardware mixers and control surfaces work through **[CommandPost](https://commandpost.io) 3**, a separate paid app that supports many devices. Without CommandPost the mixer works as usual, just without hardware. It is off until you switch it on.

1. In CommandPost, add your device, then open **Settings > Control Surfaces > DAW Bridge**, turn it on and set Protocol to **Mackie Control**. Quit Logic Pro, so the two don't share the bridge.
2. In Final Cut Pro, choose **Splices > Roles Based Mixer > Control Surface > CommandPost**.
3. On your device's page in CommandPost, assign the **DAW Bridge** actions (Set Track Fader, Toggle Track Mute, Next Track and so on) under **All Applications** or **Final Cut Pro**. CommandPost's own Starter Layout only covers Logic Pro and Pro Tools.

| Control | Does |
|---|---|
| Faders 1-8 | The mixer's strips from left to right, without Master |
| Knobs | Pan (press = centre) |
| Rec / Solo / Mute | Arm / solo / mute |
| Select | The strip a single-fader device controls. Also follows the clip you pick in the timeline. |
| Bank / Channel | Move by 8 strips / 1 strip |
| Play, Stop | The same in Final Cut Pro |

Motorized faders, button lights, meters and the display follow the mixer. One fader move is one undo step. The faders use the mixer's own scale, so dB marks printed on the hardware won't match exactly.

CommandPost 3.2.3 has no controls for the Master fader or Undo, so use the Master strip on screen and Undo in Final Cut Pro.

**Please note:** this has been tested with CommandPost 3.2.3 and with simulated surfaces, not yet with physical hardware. If you try it with a real surface, [tell us how it went](https://github.com/InnerParakeet/roles-based-mixer/issues/new?template=problem.yml).

## Something not working?

**Try your AI assistant first.** If you use one that can read files on your Mac, such as Claude Code,
it can often find the problem in minutes. All the source code is here for it to read. Paste this in
and describe your problem at the end:

```
I'm having a problem with this Final Cut Pro plugin: https://github.com/InnerParakeet/roles-based-mixer
Read the README, the manual, the source code and the open and closed issues.
Then check these logs on my Mac: ~/Library/Logs/RolesBasedMixer/rb.log and ~/Library/Logs/SpliceKit/splicekit.log
Tell me what's wrong and how to fix it. Ask me before you change anything, and don't touch my Final Cut Pro libraries.
If it's a bug in the plugin itself, write a short report for the developer: the cause, the exact code change you suggest, and my Final Cut Pro, SpliceKit and plugin versions. Leave out client names and project names.
My problem:
```

**Still stuck, or found a bug?**
[Report a problem](https://github.com/InnerParakeet/roles-based-mixer/issues/new?template=problem.yml) (needs a free GitHub
account) and include what your assistant found. If it worked out a fix, please send that too, either
pasted into the report or as a pull request. I'll test it and, if it works, build it into the next
version so everyone gets it.

No assistant? No problem. Please include:
- What you did, what you expected, and what happened instead.
- Your Final Cut Pro and SpliceKit versions.
- The log file if you can: in Finder, choose **Go > Go to Folder**, paste `~/Library/Logs/RolesBasedMixer` and look for `rb.log`.

Reports are public, and the log can contain project, role and file names, so look through it before you post it.

To rule the mixer out, untick **Splices > Roles Based Mixer > Roles Based Mixer Enabled** and see if the problem goes away.

It takes a village :)

## Build from source (developers)
Needs the Xcode command line tools (`xcode-select --install`). Quit Final Cut Pro first, then run `tools/install.sh` (builds and installs; `tools/install.sh build` only builds). `tools/package.sh` makes the release zip in `build/dist/`.

## Where things are
- Manual: `manual/index.html` in this folder, or **Splices > Roles Based Mixer > Roles Based Mixer Help**. **CommandPost Setup Help** next to it opens the hardware steps.
- Menu: **Splices > Roles Based Mixer** > Show/Hide Role Mixes (ctrl-opt-B), Show/Hide Role Mixer (cmd-8), Roles Based Mixer Enabled. The toolbar button (sliders icon) is the same on/off switch.
- Saved busses live inside each library: `<Library>.fcpbundle/__RoleBus/`. Silent media: `~/Library/Application Support/RoleBus/`.
- Log: `~/Library/Logs/RolesBasedMixer/rb.log`.

## Switch it off (without deleting anything)
- Untick **Splices > Roles Based Mixer > Roles Based Mixer Enabled** (or click the toolbar button). Playback and export are then dry, the mix clips are taken out of the timeline with their settings saved, and all edit guards are off. The choice persists (NSUserDefaults key `RBEnabled`); tick it again to switch back on, and the mix clips return.
- Or stop SpliceKit loading the plugin at all: quit Final Cut Pro and move the folder to `~/Library/Application Support/SpliceKit/plugins-disabled/` (move it back to re-enable). Takes effect at the next launch.

## Uninstall
Quit Final Cut Pro, then delete this folder: `rm -rf ~/Library/Application\ Support/SpliceKit/plugins/com.innerparakeet.rolebus`. Saved busses inside libraries stay (harmless); Role Mix clips already in a project then show as ordinary silent clips.

## License
MIT, Copyright (c) 2026 InnerParakeet LLC. See `LICENSE`.

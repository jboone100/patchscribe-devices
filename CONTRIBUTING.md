# Contributing a definition

A definition is one YAML file, `<manufacturer>/<model>.yaml`, plus captures of the real instrument in
`<manufacturer>/fixtures/<model>/`. The format is in [docs/SCHEMA.md](docs/SCHEMA.md); the
definitions already here are worked examples (the TX7 for a simple voice dump, the U-220 for an
address-mapped Roland, the 03R/W for packed Korg data and effects that change with their type).

## 1. Write the definition

Start from the definition of the closest instrument, and the MIDI implementation chart in your
instrument's manual. Describe, in order:

1. `midi`: how the instrument is addressed (device ID, channel) and how fast it takes data.
2. `messages`: each SysEx message it sends or answers, as a template.
3. `patches`: each kind of record (voice, patch, kit, global), its size, and every parameter: where
   it lives, its range, and how its value reads.
4. `banks`: its memory, and how a bank is dumped and requested.

Set `status: experimental` and add yourself to `authors`.

## 2. Capture your instrument

In PatchScribe, open the instrument with the new definition, choose its MIDI In and Out, then:

1. Ask for (or send from the panel) at least one **edit buffer** dump and one **bank** dump.
2. Open the MIDI monitor and click **Save Capture...**, into `<manufacturer>/fixtures/<model>/`.
3. Name each file for what it holds (`voice_init.syx`, `bank_user.syx`) and say in your pull
   request what you did on the panel first.

**Only capture patches you made, or init patches.** Factory banks, ROM and cartridges are copyright;
a pull request holding one is closed. Overwrite the factory sounds in the bank you dump, or dump a
bank of init voices.

## 3. Check it

Download the definition tools (`patchscribe-tools-<version>-macos.zip`) from this repository's
releases, then:

```
patchscribe-validate <manufacturer>/<model>.yaml
```

It loads the definition and reads every capture in its fixtures folder: each message must be one the
definition knows, and decoding it then encoding it again must give back the identical bytes. It
prints a checklist:

1. The definition loads and passes validation (schema, ranges, no overlapping fields).
2. There are real captures with at least one edit buffer and one bank record.
3. Every message in them re-encodes byte for byte, and every value is within its parameter's range.
4. A patch sent to the hardware and read back is the same: your own capture, not checked by the tool.

When 1 to 3 pass and you've done 4, set `status: community`.

Then look at the editor PatchScribe makes from it, without the instrument:

```
patchscribe-screenshots <manufacturer>/<model>.yaml
```

It draws every card of every patch type to `screenshots/<id>/`. Check the controls are grouped the way
the instrument's own panel and manual group them, and named the way the manual names them.

## 4. Open a pull request

One instrument per pull request. The check on it runs the same tools:

- every definition must load and pass validation (step 1);
- a definition marked `community` or `verified` must also pass steps 2 and 3 with its fixtures;
- the editor's images are drawn and shown in a comment on the pull request (updated on each push),
  so reviewers see the layout without the hardware. They're kept on the `screenshots` branch while
  the pull request is open, and for 30 days after.

A maintainer reviews the layout and the captures, and may ask for a capture of something specific.
Once it's merged, `index.yaml` lists it (a workflow updates it), and PatchScribe users can install it
from **More synths...** in the synth picker, with no app update.

## Your contribution's license

Everything here is [CC0 1.0](LICENSE), public domain. By opening a pull request you dedicate what it
adds to the public domain the same way, and confirm it's yours to give: a definition you wrote from
the manual and your own instrument, and captures of patches you made or init patches. Sign off each
commit to say so (`git commit -s`, the [Developer Certificate of Origin](https://developercertificate.org/));
the pull request check looks for it. You stay credited in the definition's `authors:`.

## Fixing a definition

Found a wrong range or name? Change it, and add a capture that shows the instrument's real value if
you have one. Where the manual and the instrument disagree, the instrument wins: say which page of
the manual is wrong in the pull request.

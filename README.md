# PatchScribe device definitions

Each file here describes one hardware synth, drum module or effects unit: its MIDI messages, the
layout of its patches and memory, and every parameter with its range and name. From a definition,
[PatchScribe](https://patchscribe.com) edits the instrument, keeps its patches in a librarian, and
recalls them when a DAW project opens. A definition is data, not code: adding an instrument never
needs an app release.

| Instrument | Definition | Status |
|---|---|---|
| Alesis Midiverb II | [alesis/midiverb2.yaml](alesis/midiverb2.yaml) | experimental |
| Alternate Mode drumKAT | [alternatemode/drumkat.yaml](alternatemode/drumkat.yaml) | experimental |
| E-mu Procussion | [emu/procussion.yaml](emu/procussion.yaml) | experimental |
| Korg 03R/W | [korg/03rw.yaml](korg/03rw.yaml) | experimental |
| Korg M1 | [korg/m1.yaml](korg/m1.yaml) | experimental |
| Roland D-50 | [roland/d50.yaml](roland/d50.yaml) | experimental |
| Roland JV-1080 | [roland/jv1080.yaml](roland/jv1080.yaml) | experimental |
| Roland TD-10 | [roland/td10.yaml](roland/td10.yaml) | experimental |
| Roland TD-10 with the TDW-1 | [roland/td10x.yaml](roland/td10x.yaml) | experimental |
| Roland TD-27 | [roland/td27.yaml](roland/td27.yaml) | experimental |
| Roland U-220 | [roland/u220.yaml](roland/u220.yaml) | experimental |
| Yamaha DX7 | [yamaha/dx7.yaml](yamaha/dx7.yaml) | experimental |
| Yamaha TX7 | [yamaha/tx7.yaml](yamaha/tx7.yaml) | experimental |
| Yamaha TX81Z | [yamaha/tx81z.yaml](yamaha/tx81z.yaml) | experimental |

**Statuses** (a definition's `status:`):

- **experimental**: it loads and the app can use it, but it hasn't been proven on real captures
  here yet. The app labels it so.
- **community**: *usable*. It comes with real hardware captures, and every message in them decodes
  and re-encodes byte for byte (see [CONTRIBUTING.md](CONTRIBUTING.md)).
- **verified**: usable, and a second owner has sent a patch to their own unit and read it back the
  same.

## Using a definition

In PatchScribe's synth picker, **More synths...** lists every definition here and installs the ones
the app doesn't have built in: each is checked against [index.yaml](index.yaml) (its size and SHA-256)
and validated before it's installed. A project made with an installed definition keeps a copy of
it, so the project opens on any Mac. The definitions above are all built into PatchScribe already.

## Adding an instrument

[CONTRIBUTING.md](CONTRIBUTING.md) walks through writing a definition, capturing your instrument's
dumps, checking them with the definition tools, and opening a pull request. The format is described
in full in [docs/SCHEMA.md](docs/SCHEMA.md).

Contributors whose definition reaches **community** get a PatchScribe discount.

## What's not here

No factory patch banks, ROM or cartridge data: they're the manufacturers' copyright. Users import
their own into the librarian. Captures in `fixtures/` hold only init patches and patches their
contributor made.

## License

[CC0 1.0](LICENSE): the definitions, fixtures and docs here are dedicated to the public domain. Use
them for anything, in any app, without asking or crediting; keeping a definition's `authors:` is
appreciated. Contributions are accepted under the same terms (see [CONTRIBUTING.md](CONTRIBUTING.md)).

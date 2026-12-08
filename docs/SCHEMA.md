# Device Definition Schema — v0 (draft)

A device definition describes one synth so PatchScribe can edit it, store its patches in the librarian, and recall them from a DAW project. Definitions are **data, not code**: adding a synth should never require an app release.

Status: **draft.** The core library loads and validates definitions (`patchscribe/definition.h`), and builds and parses SysEx from them (`definition_codec.h`); the plugin builds `tx7.yaml` in and exchanges all its TX7 SysEx through it (voice and bank dumps, parameter changes, operator switches, requests, send timing, host parameter names and ranges). The hand-written C++ codecs in `core/` stay as the reference the schema has to be able to express, and the library's `.syx` import still uses them. The TX7 definition produces byte-identical dumps, bank dumps, parameter changes and requests to that reference (`tests/definition_tests.cpp`). The schema is v0 until all three launch synths (TX7, U-220, 03R/W) are described in it and verified against real hardware captures.

Source format is **YAML** (easy to write and review). The app reads the YAML directly with yaml-cpp, so for now there is no JSON compile step.

---

## 1. Top level

```yaml
schema: patchscribe/device/v0
id: yamaha.tx7                 # manufacturer.model, lowercase, unique
manufacturer: Yamaha
model: TX7
family: [DX7]                  # other models that share the patch format
status: experimental           # experimental | community | verified
authors: [ "Jeff Boone" ]
docs: [ "TX7 Owner's Manual, MIDI Data Format section" ]

midi:      { ... }   # §2
messages:  { ... }   # §3
patches:   { ... }   # §4
banks:     { ... }   # §6
```

## 2. `midi` — addressing and timing

```yaml
midi:
  device_id:                # the value that goes in {dev} in message templates
    name: Device Channel
    default: 0
    range: [0, 15]
    display: "value + 1"    # shown to the user as 1..16
  timing:
    bytes_per_second: 3125  # default MIDI wire speed
    gap_after_message_ms: 1
    gap_after_bulk_ms: 120  # settle time after a full patch / bank
```

These map directly onto `patchscribe::SendScheduler::Config`.

`midi.identify` says how to find the synth on a MIDI port (the plugins' setup guide): `{ request, reply }` names a message the synth answers and its reply, or `{ area }` (address-mapped synths) an area to read. A request with `{dev}` is sent for every device id, so the reply also gives the one the synth uses (`definition::makeProbes` / `identify`):

```yaml
midi:
  identify: { request: voice_request, reply: voice_dump }        # TX7, each device channel
  identify: { area: setup }                                       # U-220, each device ID
  identify: { request: device_inquiry, reply: identity_reply }   # 03R/W, the universal device inquiry
```

## 3. `messages` — templates

Each message is a template of hex bytes and `{placeholders}`:

| Placeholder | Meaning |
|---|---|
| `{dev}` | `midi.device_id` (a full byte, or a nibble when written as `0{dev}` / `1{dev}`) |
| `{data}` | the patch/bank bytes after encoding |
| `{param}` / `{param_hi}` / `{param_lo}` | parameter address; `_hi`/`_lo` split it across bytes using `param_split` |
| `{value}` | parameter value |
| `{address}` / `{size}` | Roland-style address and size fields (big-endian, `address_bytes` wide: 3 on the U-220, 4 on the TD-10) |
| `{checksum:NAME(range)}` | a built-in checksum over the named fields, e.g. `{checksum:yamaha(data)}`, `{checksum:roland(address, data)}` |

```yaml
messages:
  voice_dump:    "F0 43 0{dev} 00 01 1B {data} {checksum:yamaha(data)} F7"
  voice_request: "F0 43 2{dev} 00 F7"
  param_change:
    template: "F0 43 1{dev} {param_hi} {param_lo} {value} F7"
    param_split: { lo_bits: 7, hi_mask: 0x03 }
```

Incoming messages are matched against the same templates, so one template serves both directions. A parse succeeds only if the checksum verifies.

#### Channel messages and computed bytes

A template can hold channel messages, several of them in a row, for synths set by MIDI controllers rather than SysEx (the 03R/W's Multi tracks). `B{param}` is a status byte whose low nibble is the parameter's number (a track's channel, 0-15). A message's `fields` are bytes computed from display expressions (see Display expressions) of `value`, of the sending parameter's siblings and of `param`, its own parameter number, each rounded and sent as `{name}` in 7 bits. `when`, also an expression, has to be non-zero for the message to be sent at all, for values MIDI can't set:

```yaml
messages:
  track_level: "B{param} 07 {value}"
  track_program:                     # bank select, then program change
    template: "B{param} 00 {msb} B{param} 20 00 C{param} {pc}"
    fields:
      msb: "if(on == 0, 58, if(program < 100, 0, if(program < 228, 56, 62)))"
      pc: "if(program < 100, program, if(program < 228, program - 100, 0))"
  track_pan:
    template: "B{param} 0A {cc}"
    fields: { cc: "floor(value * 12.7 + 0.5)" }
    when: "value <= 10"              # 11 is Prg, which can't be sent
```

The link sends a run of channel messages as separate MIDI messages (`splitMidi`).

A template may also hold several SysEx messages, for a value the synth takes as two parameters (the TX81Z's performance voice number, its MSB at the parameter's number and its LSB at the next):

```yaml
  pced_voice:
    template: "F0 43 1{dev} 10 {param_lo} {msb} F7 F0 43 1{dev} 10 {lsb_param} {lsb} F7"
    fields:
      msb: "floor(value / 128)"
      lsb_param: "param + 1"
      lsb: "value - floor(value / 128) * 128"
```

### Built-in codecs

| Name | What it does | Reference |
|---|---|---|
| `yamaha` (checksum) | 7-bit two's complement of the data sum | `yamahaChecksum` |
| `roland` (checksum) | 7-bit two's complement of address + data sum | `roland::checksum` |
| `korg_pack7` (encoding) | 7 bytes of 8-bit data → header byte of MSBs + 7 bytes | `korg::pack7` |
| `nibbles_lo_hi` (encoding) | each byte sent as two 4-bit nibbles, low first (U-220) | `definition::toWire` / `fromWire` |
| `bitfields` (encoding) | declarative bit packing, see §5 | `dx7::pack` |

Anything the built-ins can't express goes in a sandboxed **Lua** hook (§7).

## 3a. `addressing` and `areas` — address-mapped synths (Roland)

Synths like the U-220 don't have one "voice dump" message; they expose a memory map that is read with RQ1 and written with DT1. The definition describes the map, and the app generates the messages:

```yaml
addressing:
  address_bytes: 3
  address_bits: 7             # each address byte carries 7 bits (aa*16384 + bb*128 + cc)
  encoding: nibbles_lo_hi
  unit: nibble                # one address step = one nibble on the wire, i.e. half a data byte
  max_data_per_message: 128   # the device splits replies into DT1s of at most this much data

areas:
  patch_memory:
    address: 03 00 00
    size: 80                  # real bytes, after decoding
    count: 64
    stride: 00 01 20          # in address units, with 7-bit carry
```

Rules learned from the U-220 (2026-10-26):

- One logical record can span several DT1 messages; the app reassembles by address and checks for gaps.
- A request larger than the block at that address is trimmed by the device, and a request never crosses into the next unrelated block; areas with `count` are requested per slot or as one contiguous range.
- A patch type points at the `area` that holds its edit buffer. `recall_with` lists other areas that must be restored with it for exact recall (a U-220 patch plus its 6 temporary timbres). `recall: false` marks system data that is never sent on project load. `send: parameters` is a patch type with no dump, sent as each parameter's message in order after its `send_first` message (the 03R/W's Multi tracks: a GM System On, then every track); it has no `request`, and every parameter needs a `param` and a message. In the plugins, system data with a `param_message`, a `send` and a `request` (the 03R/W's drum kits) still gets a tab of its own: read from the synth when it's first shown, edited a parameter at a time, and never saved, recalled, sent, received or checked with the project. So does system data with `shown_with: <patch type>` and no `param_message` (the 03R/W's Multi Effects beside its Multi tracks): its tab shows only while that patch type plays, and each edit sends its whole dump. `plays_on` lists where its notes go to be heard (an audition phrase in the library): `device_id` (a Korg global channel), or `<patch type>:<parameter id>` naming a receive-channel parameter whose values 0-15 are channels 1-16 (larger values are Off), with `{n}` for the edit buffer's instance (the U-220's `"patch:part{n}.rx_channel"` for temporary timbre n). Each channel is played once.

From the TD-10 (2026-11-20):

- **Records in blocks.** A TD-10 kit is its common settings at `00 00` and each pad's at `0n 00` of the kit's address, with gaps between. An area lists them as `blocks` (from the record's address, each with its `size` in bytes, and a `count` and `stride` for repeated blocks); the record's image is the blocks end to end, and the blocks' sizes must add up to the area's `size`. It's written a block at a time and read back by assembling each block.
- **Records asked for one at a time.** `request_size` is the size a request must give (the TD-10 answers its kit request only with `00 01 00 00`, the manual's); such an area's records are requested alone, and a bank of them is read a record at a time, the next request going once a record is complete, as the unit ignores requests while it's still sending.
- **No edit buffer.** `edit_slot: chosen` on a patch type whose area has a `count`: the record is one memory slot, chosen per instance (the TD-10's kit 1-50), and edits, sends and recall write that slot, as the synth's own panel does. `select: <message>` makes the synth play it: the TD-10's `kit_select: "C{param} {slot}"`, a program change with `{param}` the channel and `{slot}` the slot. The channel is the patch type's first `plays_on` channel.
- `plays_on` naming a parameter of system data the app hasn't read (the TD-10's setup) uses that parameter's `default` (the drum channel's factory 10).
- Addresses of 4 bytes (`address_bytes: 4`) and a two-byte model id written in the templates (`00 0A`).
- **Upgraded units.** `variant_of: <id>` at the top level says a definition is an upgraded form of another's synth (`roland.td10x`, the TD-10 with the TDW-1 board, model id `00 2D`, is `variant_of: roland.td10`). Its own `identify` should be one the base doesn't answer (the TDW-1's asks for the setup with model `00 2D`, which a plain TD-10 ignores); a unit that answers both, as an expanded TD-10 may answer the plain one's device inquiry, is taken to be the variant.

From the Procussion (E-mu, 2026-11-21):

- **Records by number.** The Procussion's kit dump carries the kit's number (two 7-bit bytes, low first) where a Roland dump carries an address. `addressing: { address_bytes: 2, address_order: lsb_first, address_scale: 1273 }` treats it as one: kit n is a record at address n × 1273 (its size), and `{address}` is written divided by the scale. A request with no `{size}` asks for one record, so the area's records are requested one at a time.
- **`{checksum:sum(data)}`**: the data bytes' sum, 7 bits.
- **`word: le14`**: a 14-bit value in 2 bytes of 7 bits, the low 7 first (two's complement in 14 bits when signed). **`word: be14`** is the same with the high 7 first (the TX81Z's performance voice number). A 1-byte signed value is `bits: { shift: 0, width: 7 }, signed: true`.
- **Areas with a message of their own.** An area whose `dump` isn't `data_set` (the master settings, `F0 18 06 {dev} 09 {data} F7`) is read and written by its own request and dump; with no `{address}` in them, its data sets sit at the area's `address`, a number chosen past the other records that never goes on the wire.
- **Parameters by number on an addressed synth.** A `param_message` with no `{address}` (the parameter value message, `{param_lo} {param_hi} {value_lo} {value_hi}`) sends the parameter's number, as on a Yamaha or Korg. `name: { ..., param: 0, param_encoding: per_character }` sends each character as its own parameter, at param + its index.
- **A chosen slot with an edit buffer.** `edit_slot: chosen` with `send: parameters` (and a `request`): the instance owns a memory slot, read from memory; `select` makes it the kit the unit edits, and edits and Send go to that edit buffer as parameter messages (in runs of 32, each settling like a dump), never into memory.
- **Store by dump.** `store: dump` on a bank writes the record into the chosen slot with the area's dump and reads the slot back to confirm, for a synth that doesn't acknowledge writes; `writable: [64, 127]` limits Store to those slots (the Procussion's user kits; 0-63 are ROM). Slot names take `{index:03}` for three digits.
- **Data as nibbles in a dump.** `{data:nibbles}` carries each byte as two nibbles, low first, in a message without an address (the drumKAT's dumps, `F0 00 00 15 68 10 {dev} 29 7F {data:nibbles} F7`); a message that doesn't split into nibbles doesn't match.
- **A synth's own characters.** `name: { offset, length, chars: " ABC..." }` reads byte n of the name as the table's nth character, and writes a character the table hasn't as its space (the D-50's 64: space, A-Z, a-z, 1-9, 0, -). The name box takes only those characters.
- **Banks only the panel sends.** A bank with a `panel_dump`, on a device with `dumps_from_panel`, is never requested, even when the edit buffer is (the D-50 answers RQ1 for the patch it's playing, but sends its memory only from Data Transfer mode): Receive asks for the edit buffer, and Receive bank waits for the dump.
- **What to do after a send.** `after_send: <text>` on a patch type is shown as Send's reply, for a synth that wants something done at its panel once a record arrives (the drumKAT asks for Pad 8 to store the kit it was sent in the kit it's on).
- **A repeat's settings stored apart.** A parameter inside a repeat can give its own `stride`: each instance's is then at `offset + index × stride` from the record's start, not in the repeat's block (the drumKAT's inputs: each one's 25-byte block from byte 117, but its mode and link one byte apiece from bytes 12 and 31). It belongs to the instance like any other, so the repeat's `table` can show it. A `param` given as a number steps by the same stride per instance.
- **Dumps sent from the panel.** `midi.dumps_from_panel: <how>`, for a synth that can't be asked for its data (the drumKAT): Receive and Receive bank wait two minutes for the dump, and say how to send it from the panel; a `{dump}` in it is filled with the bank's or patch type's `panel_dump` (the drumKAT's `ALL KITS`), and the bank view shows the instruction until the dump starts coming in.

- **Synths with no MIDI Out.** A device with no requests, no areas and no `dumps_from_panel` (the Midiverb II, which answers program changes only) can't be read: the plugin shows no Receive or Check, doesn't ask a new instance's synth for its sound, and its record is only what the project keeps and sends (`send: parameters`, each parameter by its own channel `message`). `C{dev}` sends on the channel chosen as its device id.
- **Window size.** `editor_size: { min: [width, height], default: [width, height] }` at the top level gives the plugin window's smallest size and the size it opens at, for a synth with little to show (the Midiverb II: 960 x 520, opening at 1000 x 600). Without it the window is at least 1280 x 700 and opens at 1500 x 860.
From the TX81Z (Yamaha, 2026-12-01, from its manual):

- **A dump split over several messages.** The TX81Z's voice is its ACED dump (its own settings) and its VCED dump (the DX21's). `send` lists the messages, in the order they're sent, each with its slice of the image: `send: [{ message: aced_dump, offset: 93, size: 23 }, { message: vced_dump, offset: 0, size: 93 }]`. The slices must cover the image once each. The app sends them one after the other and puts a received voice together once every part has come (in any order, on one device id), on import and in the virtual synth as well; the validator checks each message on its own.
- **Text in a template.** `'LM  8976AE'`, in single quotes, is its characters as bytes, spaces included. `{checksum:yamaha(text, data)}` counts them as data, as the TX81Z's dumps with a header do.

From the JV-1080 (Roland, 2026-12-03, from its manual):

- **A mode change written as a data set.** The JV-1080's panel mode is the system common's first byte, so its `mode_change` is a DT1 to 00 00 00 00: `"F0 41 {dev} 6A 12 00 00 00 00 {mode} {checksum:roland(mode)} F7"`. `mode` is a field the Roland checksum can sum, as `address`, `size` and `data` are. The patch and the performance are the two patch types with `modes` (1 and 0), so an instance plays one of them, and the app sets the panel mode before it sends one.
- **Slot names counted from 1, zero-padded.** `{index + 1:03}` reads 001-128 for slots 0-127 (the JV-1080's USER:001), as `{index:03}` reads 000-127.

- **Controllers.** `midi.controller: true`, for an instrument that plays other synths rather than making sound and merges its MIDI In into its MIDI Out (the drumKAT): the plugin doesn't forward the track's MIDI to it unless the user turns that on, since what it plays comes back through the DAW and would loop.

Also from the U-220 parameter map:

- `word: le16` on a patch type means each parameter `offset` names a 16-bit little-endian word and `bits` are positions within that word (Roland's tables are drawn this way).
- Bits that no parameter describes are **preserved** from the stored image, never zeroed: U-220 factory data sets "reserved" bits.
- Individual-parameter addresses: `param` is a full address (`"10 04 1C"`), or, inside a repeat or a patch type with `param_base` / `param_stride`, the low byte relative to that base.
- Named display functions beyond simple arithmetic: `note`, `sens27`, `bend_lower`, `tone_media`, `mute_key`, `ctrl_cc`, `channel_or_off`, and the TD-10's `td10_pad` (a trigger input by number: Kick, Snare, Tom 1 .. Aux 2), all implemented (`display.h` lists what each shows). Decided (2026-10-31): `display` is a small expression language, with these as its functions (see Display expressions below).

From the 03R/W (Korg, 2026-10-26):

- **Mode preconditions.** Some synths only accept a request or a parameter change in a given mode (03R/W: program dump in Program mode, parameter change in Program Edit mode). A patch type says which with `modes: { send, request, param }` (the device's mode numbers); the app switches with the `mode_change` message, acts and switches back, and `mode_data` replies say which mode the unit is in.
- **Conditional parameters.** A parameter can be rejected while it's inactive (OSC2 in Single oscillator mode). The app must send the controlling parameter first, or skip inactive ones.
- **Type-keyed unions.** The 03R/W's effect parameter bytes change meaning with the effect type. A top-level `unions:` maps a name to its variants, each with the `values` it's for and its `parameters` (offsets from the union's start); a raw parameter takes them with `union: <name>, union_on: <parameter id>`:

  ```yaml
  unions:
    effect:
      - values: [13, 14]            # Stereo Delay, Cross Delay
        parameters:
          - { id: delay_l, name: "Delay Time L", offset: 0, word: le16, range: [0, 500] }
          - { id: feedback, name: "Feedback", offset: 2, range: [-99, 99], signed: true }
  patches:
    program:
      parameters:
        - { id: fx1.params, offset: 152, length: 8, raw: true, union: effect, union_on: fx1.type }
  ```

  The raw parameter keeps the bytes whatever the type, so bits a variant doesn't describe stay as stored. A variant's parameters get the raw parameter's id as a prefix (`fx1.params.delay_l`), aren't automatable unless they give a `param`, and are validated like the patch type's: inside the union, no overlaps, ranges that fit, and each value in one variant only. The layout engine shows them as a `UnionView` in their section, with groups per variant. `word: le16` on a parameter is a 16-bit little-endian value in 2 bytes, and `word: nib4` a 16-bit value in the low nibbles of 4 bytes, most significant first.
- **Signed bytes:** `signed: true` for two's complement bytes, and 14-bit signed values in parameter change messages.
- **Values in nibbles.** `word: nib4` is a 16-bit value in the low nibbles of 4 bytes, most significant first (the TD-10's instrument 0-599 and its pitch, signed), and `word: nib2` an 8-bit one in 2 (the TDW-1's volume adjusts, -127..+127). Each is sent alone as those bytes.
- **Settings only some instances have.** `only: [1, 2]` on a parameter inside a repeat keeps it for those values of the repeat's variable alone (the TD-10's mic type on the kick and snare pads, its shell settings on pads 1-6).
- **Unions inside a repeat.** `union_on` is filled in like an id (`"pad{pad}.head.instrument"`), and a variant's `values` can hold ranges, `[first, last]` (`values: [[0, 79]]`, the TD-10's V-KICK instruments).
  The instance's detail shows the variant the image picks after its own groups, and changes with it. A repeat's `table` can name a variant's setting by its local id (the drumKAT's `note1.note`): the cell follows the variant, and is empty when the variant hasn't that setting.
- **Variants picked by a second value.** `when: { on: <local id>, values: [...] }` on a variant: it also needs one of its own settings to hold one of these values. The drumKAT's inputs follow their mode, and a Control pad's settings then follow its control type, a byte of those same settings: several variants are for mode 16, one for each control type. Variants for the same value must all have `when`, for different values.
- **Device firmware matters.** The 03R/W manual describes a 164-byte program, but firmware 1.13 sends 172. A definition records the firmware it was verified on, and the loader should check record sizes against it.

## 4. `patches` — patch types and parameters

```yaml
patches:
  voice:
    label: Voice
    size: 155                       # bytes in the edit-buffer image
    name: { offset: 145, length: 10, charset: ascii }
    send: voice_dump                # how to push it to the edit buffer
    request: voice_request          # how to ask the synth for it (enables drift check)
    param_message: param_change     # how single parameters are sent
    parameters: [ ... ]
```

A record that grows: `grows: 4` lets a record be `size` bytes plus any whole number of 4-byte units (the M1 sequencer's 1522 bytes of songs and addresses, then 4 bytes an event). Parameters, names and texts must sit in the first `size` bytes. `library_only: true` is data the synth sends and takes only inside a combined dump (the M1's sequencer, only in its all-data dump): it needs no `send` or `request`, gets a tab of its own in the plugins whose entries are kept in the library, and is never sent, requested, recalled or saved with the project. `texts` lists names stored in the record besides its own, each shown and edited in the tab and described in the history when it changes alone:

```yaml
    texts:
      - { label: "Song {n}", offset: 20, length: 10, count: 10, stride: 96, from: 0 }
```

is 10 fields, Song 0 to Song 9, 10 characters each at 20, 116, 212 and so on. `chars` is a name's character table, and `from` (default 1) is the first `{n}`.

### Parameters

```yaml
- id: algorithm
  name: Algorithm
  offset: 134            # byte in the patch image
  param: 134             # address for param_change (defaults to offset)
  range: [0, 31]
  display: "value + 1"
  section: Global
```

Optional fields:

| Field | Meaning |
|---|---|
| `bits: { shift, width }` | the parameter occupies part of a byte |
| `enum: [ ... ]` | value names, e.g. `[ "-Lin", "-Exp", "+Exp", "+Lin" ]` |
| `display` | expression for the shown value (`value - 7`, `note(value + 12)`); see Display expressions |
| `section` / `widget` | layout hints for the generated editor (`slider`, `menu`, `switch`, `segmented`, `algorithm`); see Layout hints |
| `label` / `group` | the editor's short label ("R1") and the group it sits in within its section ("Envelope"); see Layout hints |
| `automatable: false` | hide from the DAW parameter list |
| `message: <name>` | the message that sends this parameter alone, when it isn't the patch type's `param_message` (a Multi track's level by control change, its transpose by RPN). The parameter needs a `param` |
| `default` | the value a new record starts with: a number, or an expression in which the repeat's variable is filled in (`"if({track} == 10, 228, 100)"`: track 10 starts on the drum kit). Without it, the lowest value in range |
| `loads: <area>` | a repeated number that picks a memory record: changing it as a parameter makes the synth copy that record into the area's slot for this instance (a U-220 part's `timbre` loads `timbre_temp`). The area must be in the patch type's `recall_with`. The app reads that slot back after the change, keeps the patch's records together in the library, and never interpolates the number when morphing |

### Display expressions

`display` is a small expression language, checked by the validator (`core/include/patchscribe/display.h`):

- numbers (decimals allowed), `value`, `+ - * /`, unary minus, parentheses, and function calls;
- the ids of other parameters, read from the same patch: inside a repeat, a local id names the same instance first (`osc.mode` on op3's coarse reads `op3.osc.mode`). The validator checks they exist. Where only the one value is known (a DAW's automation text), such an expression shows the plain value;
- the result shows as many decimals as the expression's most precise number: `427.4 + value * 0.1` reads `428.7`, and `value + 1` reads as an integer;
- `note(n)` names MIDI note `n`, and `signed(n)` adds the sign (`+3`, `−3`, `±0`). `dx7_frequency(mode, coarse, fine)` gives a DX7 operator's ratio (`0.50`, `14.0`) or, in fixed mode, its frequency (`1.000 Hz`). `tx81z_ratio(mode, coarse, fine, shown)` gives a TX81Z operator's ratio as the unit displays it (`1.00`, `4.31`), or in fixed mode the number `shown`. These four can only be the whole expression. Octaves are numbered so that middle C (60) is C4, unless the device sets `midi.middle_c_octave` (the TX7 sets 3: Yamaha calls middle C "C3");
- for computed message bytes (`fields`, `when`, `default`): one comparison (`<`, `<=`, `>`, `>=`, `==`, `!=`, giving 1 or 0), `if(c, a, b)` (a when c isn't 0, else b) and `floor(x)`;
- other function names (`sens27`, `ctrl_cc`, ...) parse, so a definition can use them before they're implemented. Until then the plain value is shown.

An `enum` takes precedence over `display`: the value names are shown as written.

### Repeated groups

Operators, partials, tones and so on are written once and repeated:

```yaml
- repeat:
    as: op
    values: [6, 5, 4, 3, 2, 1]   # storage order
    stride: 21                   # bytes between repeats
  section: "OP{op}"
  parameters:
    - { id: "op{op}.eg.rate1", name: "OP{op} EG Rate 1", offset: 0, range: [0, 99] }
```

`offset` inside a repeat is relative to the start of that repeat.

How the loader expands repeats (as implemented in `core/src/definition.cpp`):

- A repeat lists its `values` (storage order), or gives `from` (default 1) and `count`. `base` is the offset of the first repeat, and `stride` the bytes between repeats.
- `{var}` is replaced in `id`, `name` and `section`. Named transforms such as `{note(key)}` are left as written for the editor to format.
- An `id` that doesn't contain its repeat's variable gets it as a prefix, so ids stay unique: the 03R/W's `vdf.cutoff` inside `repeat: { as: osc }` becomes `osc1.vdf.cutoff` and `osc2.vdf.cutoff`.
- `param` written as an address string (`"10 04 1C"`) is absolute. Written as a number, it's relative to the repeat's `param_base` + index × `param_stride`, if the repeat has either. The patch type's own `param_base` / `param_stride` select an instance (U-220 temporary timbre 1–6) and are added when the message is sent.
- A parameter with no `param` gets its `offset` as its address, but only when it is automatable and the patch type has a `param_message`. So the TX7 needs no `param` fields, and the 03R/W's `automatable: false` fields get no address.
- A patch type with `param_pages` numbers its parameters from that table instead, and no parameter defaults to its offset. It's for a synth that names a parameter by the edit page that shows it and the position on that page, where the pages depend on another parameter's value (the M1's Tables 5 and 6: the pages follow the oscillator mode, or the combination type):

  ```yaml
  param_pages:
    by: osc_mode                  # the parameter whose value picks the pages
    position_base: 8              # the number of the first position (A is 8)
    pages:
      - { page: 0, at: [~, ~, assign, ~, hold] }             # one page for every value
      - { page: [~, 2, ~], at: [osc2.multisound, ...] }      # one per value of `by` from its minimum; ~: none
      - { page: [10, 19, 10], at: [pitch_mg.wave, ~, ..., [pitch_mg.osc1, pitch_mg.osc2], pitch_mg.key_sync] }
  ```

  `at` lists the page's positions: a parameter id, `~` for none, or a list of 1-bit parameters the synth changes as one value, the first in the lowest bit. The number is page × 128 + `position_base` + index, for a message's `{param_hi} {param_lo}`. An entry may give a union's page instead of `at` (`{ page: [15, 24, 15], union: fx1.params }`, the M1's effect parameter page). Then each variant parameter with `at: <index>` in the union (`- { id: "pre_delay", at: 1, offset: 3, ... }`) is at that position, so one union serves both effects and both patch types, each placing its page. The number is chosen from the record's value of `by` when the change is sent. A parameter that isn't in the table goes as the whole record. So does one whose page the record's current value doesn't have (an OSC2 parameter while the program is Single).

### Layout hints

The generated editor is laid out from these (`core/include/patchscribe/layout.h`). Every stored parameter appears once; nothing is TX7-specific.

- **Sections** become captioned blocks, in definition order. A section's parameters are shown in their `group`s (captioned, in first-appearance order). `group` can be set on a parameter, or on a list item that holds parameters, for all of them.
- **`label`** is the short label in the editor. Without one, the name is shown without its section ("OP1 Velocity Sens" in section OP1 reads "Velocity Sens"). A label can follow another parameter: `label: { by: osc.mode, values: [Ratio, Frequency] }` gives one label per value of `by` (from its minimum), named as in display expressions; the first is used where there's no patch to read (a table header). A parameter can also become a menu while another has a value: `menu: { by: osc.mode, when: 1, names: [...] }` offers the names, from its minimum, while `by` is `when` (the DX7's coarse frequency picks one of 4 ranges in fixed mode); a stored value past the names is offered as itself, so it's kept. Otherwise it's shown as its own widget. `menu` can be a list, the first that applies used; `by` and `when` can be lists, all of whose values must match, and `names` can name an enum: the JV-1080's wave number is named from INT-A's list while `[wave.group, wave.group_id]` are `[0, 1]`, and from INT-B's while they're `[0, 2]`. With `read: name` the value also reads as its name wherever it's shown (a table cell, a slider's value), not only in the menu.
- **A repeat** becomes a table with a row per instance (in ascending value order, OP1 first, whatever the storage order), plus the selected instance's groups. On the repeat:
  - `table: [osc.coarse, osc.detune, level, envelope]`: the columns, as parameter ids without the instance (`osc.coarse` for `op3.osc.coarse`), or `envelope` for a small graph of the repeat's envelope;
  - `enable: { param: op_enable, bits: [0, 1, 2, 3, 4, 5] }`: an on/off button per row, one bit of one parameter, listed in the repeat's value order;
  - `caption: { row: "Op {op}", title: "Operator {op}", column: Operator }`: how an instance is named in its row and over its detail, and the heading of the name column. Each is optional; the row and title default to the `section`, and `{...}` is filled in as in a section;
  - `envelope: { shape: dx7, rates: [...], levels: [...] }`: drawn as one graphic, from local ids. A list gives several.
- **`envelope:`** on a list item with a `section` does the same for a section that isn't repeated (the TX7's Pitch EG).
- **`widget: segmented`** shows a few values side by side, one click each (an octave: 32', 16', 8', 4'); six values at most. Outside the card editor it's a slider.
- **`widget: menu`** shows the value in a box that lists every value when clicked (an effect type, from 47); it takes two places in its group's row. **`widget: switch`** is an on/off switch, for a parameter with exactly two values. Without a widget a parameter is a slider.
- **A union** (`union` / `union_on`, below) whose `union_on` parameter sits in a group of the same section is shown in that group, under its own controls: each of the variant's groups gets a caption (the first names the value, "Delay/Hall · Delay", then "Hall"), and the group keeps room for its largest variant, so it doesn't change size when the value does. Otherwise its groups follow the section's, as columns of their own.
- **`names: { area: program_memory, then: gm_programs }`** on a parameter whose value picks a record of a memory area (a combination timbre's program): its values below the area's record count are shown with that record's name, as the app last read the bank from the synth (it reads it when such a record is first shown with the synth connected, and with Read names; Receive bank and Store refresh them), and the values after them with the `then` enum's names (the 03R/W's ROM programs, G01 Piano..). The area's count plus the enum's length must cover the range.
- **Envelope shapes:** `dx7` (four rates and four levels: L4 up to L1 at R1, to L2, to L3, held, back to L4 at R4), or `segments` for any envelope of times and levels: each time takes the level to the next level; the last is the release, so the level before it is held while the key is down. A level of `"0"` is a fixed zero, and one level more than there are times is where it starts. The 03R/W's pitch EG: `{ shape: segments, rates: [attack_time, decay_time, release_time], levels: [start_level, attack_level, "0", release_level] }`.

#### The card editor

`editor: cards` at the top of a definition edits every patch type as cards (all three synths): a strip of cards along the top, the picked card's panels under it, and the quick controls along the bottom. Each panel is boxed, with its title, an optional `tag` at the right ("VDF"), its envelope's graph, then its parts: a caption over controls drawn as bars (the label on the left and the value on the right, over a fill showing where the value sits; drag sideways, Shift for fine steps, double-click for the loaded value). In a bar, a parameter with words for values is a menu unless they're Off and On (a switch). A parameter with `widget: algorithm` is drawn as the algorithm at the top of its panel (the TX7's Voice card); clicking an operator there opens the operators' table card on it. The TX7 plugin adds a Function card after the voice's cards for its function data.

Without `cards:` of its own, a patch type gets a card per section (a panel per group, an envelope over the group of its times and levels, two to a row), a card per instance of a repeat with up to 4 instances, and for a repeat with more, one card holding its table and the selected instance's settings. `cards:` lays a patch type out by hand:

```yaml
    cards_out: OUT                 # after the last card, behind an arrow
    cards:
      - title: "Oscillator {osc}"
        repeat: osc                # a card per instance; ids are looked up in it first, then in the patch type
        summary: "{osc{osc}.multisound} · cutoff {vdf.cutoff}"   # under the title; ids in braces show their values
        panels:
          - title: Filter envelope
            tag: VDF EG
            envelope: { shape: segments, rates: [...], levels: [...] }
            columns: 2             # controls to a row (1 to 4)
            params: [vdf_eg.attack_time, vdf_eg.attack_level]
            parts:
              - { caption: Response, params: [vdf.eg_time_kbd, vdf.eg_time_vel] }
      - title: Effects
        arrow: true                # an arrow before it: the signal flows into it
        panels: [...]
      - { title: Timbres, table: timbre }   # a repeat's table and the selected instance's settings
      - { title: Kit 1, table: i1, play: kit1.key }   # picking a row plays the note its kit1.key holds, on the patch type's plays_on channels
      - title: Timbres                      # or a grid: the repeat's instances as columns, a row per setting
        grid: timbre
        panels:                             # each panel is a group of rows; its params are local ids
          - { title: Program, params: [timbre_mode, program, level, pan] }
```

A grid card (the 03R/W combination's 8 timbres) labels each row at the left and shows each cell as a bar without its label, so a column reads as one instance.

`"{var}"` in a card for a repeat is filled in with the instance's value, so `"osc{osc}.multisound"` names OSC2's multisound on the Oscillator 2 card. A union whose `union_on` parameter is in a panel adds its variant's groups to that panel, captioned as in the tabbed editor, with room kept for its largest variant. Validation requires every stored parameter (other than raw union bytes and repeat on/off switches) to be shown exactly once, and every id and summary id to exist.

**`quick:`** lists up to 8 knobs that move several parameters together, keeping their differences: a knob's position is the average of its parameters' positions in their ranges, and turning it moves each by the same distance (each kept in its range). They're published to the host first, as "Quick controls", before the patch type's other parameters, which are grouped by card. Their parameters must be automatable (a `param`, not raw), so the host moves them as it moves the knob. A patch type kept once per instance (not the U-220's six timbres) gets them. `only: modulators` makes a knob move only those of its parameters that belong to operators the patch's algorithm (its `widget: algorithm` parameter) makes modulators, as the algorithm stands: the TX7's Brightness lists every operator's output level and moves the modulators'. With an algorithm of carriers only it has nothing to move and is drawn faint.

```yaml
    quick:
      - { name: Brightness, hint: "Both cutoffs", params: [osc1.vdf.cutoff, osc2.vdf.cutoff] }
```

- **`widget: algorithm`** on a parameter draws the device's `algorithms` (top level), picked by the parameter's value:

```yaml
algorithms:
  - { mod: [[2, 1], [6, 5], [5, 4], [4, 3]], carriers: [1, 3], feedback: [6, 6] }   # 1
```

`mod` lists `[modulator, target]` pairs, and `feedback` is `[from, to]` (the same operator for a plain feedback loop). Operators are numbered as on the panel. The editor places the operators from this topology (carriers on the bottom row, each modulator above the lowest-numbered operator it modulates), so no positions are written. A repeat whose values are 1..N, where N is the highest operator the algorithms name, is taken to be the operators, and its rows say carrier or modulator.

### Template placeholders the codecs support so far

Hex bytes, `{dev}` as a full byte or as the low nibble after a hex digit (`1{dev}`), `{data}`, `{checksum:yamaha(data)}`, `{param_hi}`, `{param_lo}` and `{value}`: everything the TX7 uses. For Roland: `{address}`, `{size}` and `{checksum:roland(...)}` over any of `address`, `size`, `data` and `mode`; `{data}` carries the wire bytes (nibbles on the U-220), and `definition_codec.h` builds area requests, splits area writes into data sets of `max_data_per_message`, reassembles replies by address, and sends individual parameters (one byte at the parameter's address, plus `param_stride` per instance) and names (nibbles at the name's `param`). A patch type's `param_base` is added to its relative `param` numbers when the definition loads. For Korg: `{data:korg_pack7}` (the data packed 8-to-7 on the wire; the codec's data stays unpacked), `{value_lo}` / `{value_hi}` (the value in two 7-bit halves, signed per the message's `value: { bits, signed }`), `{bank}`, `{mode}` and `{slot}` (a memory slot's number, for a bank's `store` message). Channel messages: `B{param}` (a status nibble and the parameter's number) and a message's computed `{fields}`. Areas without an address are dumped whole in one message (`makeAreaDump` / `parseAreaDump`) and carry their `bank`. Any other placeholder fails with an "unsupported template token" error.

## 5. Bitfield encodings

Some formats store the same patch two ways, e.g. the DX7's 155-byte VCED edit buffer and 128-byte packed VMEM bank entry. An encoding maps the patch image to the stored form:

```yaml
encodings:
  vmem:
    size: 128
    repeat: { as: op, count: 6, src_stride: 21, dst_stride: 17 }
    map:
      - { dst: 0,  copy: { src: 0, length: 11 } }
      - { dst: 11, fields: [ { src: 11, width: 2, shift: 0 }, { src: 12, width: 2, shift: 2 } ] }
```

The app checks every encoding by round-tripping: `decode(encode(x)) == x` for random valid patches, and `encode(decode(capture)) == capture` for real hardware captures.

## 6. `banks`

```yaml
banks:
  internal:
    label: Internal (32 voices)
    patch: voice
    slots: 32
    slot_names: "{index + 1}"
    encoding: vmem
    dump: bank_dump
    request: bank_request
```

`store:` names a message that writes the patch type's edit buffer into one slot of the bank: the 03R/W's Program Write Request, `"F0 42 3{dev} 30 11 {bank} {slot} F7"`, with `{slot}` the slot number and `{bank}` the area's. The editor's Store on <synth>... sends the record, then this, after reading the bank to show what each slot holds and keeping a copy of it in the library. The synth's `write_completed` and `write_error` messages, when the definition has them, say how it went; the virtual synth answers them as well (it doesn't model memory protect).

```yaml
banks:
  programs: { label: "Programs A00-A99", patch: program, area: program_memory, slot_names: "A{index:02}", store: program_write }
```

## 6a. `combined` — dumps of several parts

A message that carries several things one after another, such as the 03R/W's all-data dump. Its `{data}` is the parts end to end, in order: one record of a patch type (`patch`), every record of an area (`area`), or bytes the definition doesn't describe yet (`name` and `size`). The app reads the records out of it (an import finds its programs and combinations), the validator re-encodes it, and the virtual synth answers its request.

```yaml
combined:
  all_data:
    label: All data
    request: all_data_request
    dump: all_data_dump          # "F0 42 3{dev} 30 50 00 {data:korg_pack7} F7"
    parts:
      - { patch: global }
      - { patch: drums }
      - { area: combination_memory }
      - { area: program_memory }
      - { patch: multi }
```

A part not described yet is written by its size, `{ name: drums, size: 840 }`, and kept as raw bytes; that's how the 03R/W's drum kits and multi setup were carried until they were described.

A last part can grow with a count the message carries: `{ name: sequencer, size: 1522, per_value: 4 }` is 1522 bytes plus 4 for each the dump's `{value_lo} {value_hi}` counts (the M1's all-data dump, `"F0 42 3{dev} 19 50 {bank} {value_lo} {value_hi} {data:korg_pack7} F7"` with `value: { bits: 14 }`, carries its sequencer's event count before the packed data). Writing the dump back puts the part's count there. A patch type part grows the same way when the patch type has `grows: <bytes>`: `{ patch: sequencer }` takes its `per_value` from it.

`bank: <byte>` is the dump's `{bank}` byte, which tells layouts of one message apart: the M1's all-data dump says in its 00mc byte how the M1 is allocated, so `all_data` (bank 0: 100 programs and 100 combinations) and `all_data_50` (bank 2: 50 and 50, its parts shorter areas) share the message, and a dump is read as the one whose bank it carries. Banks of the same patch type can be told apart the same way, by their areas' `bank` (the M1's `programs` and `programs_50`). When the synth answers one bank's request as another of the same patch type asked for with the same bytes, the plugins take the bank that came; library banks go with the bank of their size.

## 7. Lua hooks (escape hatch)

When a synth can't be described declaratively, a definition may include a Lua script with any of these functions:

```lua
function encode(patch_bytes) return stored_bytes end
function decode(stored_bytes) return patch_bytes end
function checksum(bytes) return byte end
```

Scripts run in a sandbox: no file, network or OS access, a memory limit and an instruction limit.

## 7a. Validation

`definition::validate()` checks what the loader doesn't: every parameter and the name inside the patch, bits that fit their byte (or `le16` word), ranges that fit their storage (signed or not), no two parameters on the same bit, unique ids, and references to messages, areas, encodings and patch types that exist. For banks with an encoding it checks that every byte the encoding reads is inside the patch, every byte it writes is inside the stored form, and packed fields fit in 7 bits without overlapping. All three launch definitions pass.

## 8. Verification (what "usable" means)

A definition is **usable**, and qualifies for the contributor discount, when:

1. It passes `patchscribe-validate` (schema, ranges, no overlapping fields).
2. It includes real **hardware captures** in `fixtures/`: at least one edit-buffer dump and one bank dump.
3. Every capture parses, and re-encoding it reproduces the **exact same bytes**. Every value its records hold is also within its parameter's range: the app clamps a value outside it when it sends the record back or keeps it in the library, changing the sound. A value the synth's own data uses but the manual doesn't document widens the range (the field's full width, with the unnamed values shown as numbers) or, for bits the manual doesn't describe, narrows the parameter's `bits` so they're kept as they are.
4. Sending a patch, then requesting it back from the hardware, returns the same patch (recorded by the contributor with the PatchScribe monitor's *Save Capture*).

It's **verified** when a second owner repeats step 4 on their own unit.

`patchscribe-validate` checks steps 1 to 3 (built with the core, in `build/tools/`):

```
patchscribe-validate [--verbose] <definition.yaml> [capture.syx | folder ...]
```

It loads and validates the definition, then reads every message of the captures (the files and folders given, or `fixtures/<name>/` or `fixtures/` beside the definition): each must be one the definition knows, and decoding it then encoding it again through the definition must give back the identical bytes (dumps through their patch type, bank or area, data sets by address, other messages by their template). It counts the edit buffers and bank records found, prints a checklist, and exits 0 only when steps 1 to 3 pass. `--verbose` lists every message, not just the ones that fail.

To check the layout without the synth, `patchscribe-screenshots` draws the generated editor to PNG images (built with the plugin, on the Mac, in `build/plugin/patchscribe-screenshots_artefacts/Release/`):

```
patchscribe-screenshots [--out <folder>] [--size <width>x<height>] [--scale <n>] <definition.yaml> ...
```

Each patch type is opened as a new record (every parameter at its default) in the plugin's own editor, at the size it has in a plugin window of the definition's default size, and every card (or tab) is drawn at 2x to `<out>/<device id>/<patch type>-<nn>-<card>.png` (`out` is `screenshots`). Attach the images that changed to the pull request, so reviewers see the layout without the hardware.

---

## Open questions for v1

- Multi-part patches: the U-220 draft uses **linked patch types** (patch + `recall_with: [timbre_temp]`). Confirm with the 03R/W combination (8 programs) before v1.
- Global/system data: should it be recallable per project, or always excluded?
- Display expressions: a tiny expression language vs. a fixed list of named transforms.

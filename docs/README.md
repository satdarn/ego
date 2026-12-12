# Ego Specifications

This directory defines the Ego stack. The documents are normative for the implementation and are versioned together. When behavior and documentation disagree, the documentation wins until it is deliberately revised.

## Reading order

1. [ISA](isa.md) — what the hardware executes.
2. [ABI](abi.md) — how software uses the hardware.
3. [Executable format](executable-format.md) — how programs are stored and loaded.
4. [Language](language.md) — how programs are written and compiled.
5. [OS](os.md) — how programs are scheduled, isolated, and given services.

## Versioning

Each document carries its own version. The current baseline is:

| Component | Version |
|-----------|---------|
| ISA | 0.1 (draft) |
| ABI | 0.1 (draft) |
| EGOEXE | 1 |
| Language | 0.1 (draft) |
| OS | 0.1 (draft) |

Changes that affect binary compatibility require a version bump and a note in the relevant document. The ISA and EGOEXE format are expected to freeze before the self-hosting milestone.

## Conventions

- Addresses are byte addresses unless stated otherwise.
- Integers are little-endian.
- `u32`, `i32`, `usize`, etc. follow the language definitions in [language.md](language.md).
- Bit ranges are written `[msb:lsb]`, inclusive.
- "Must" denotes a requirement; "should" denotes a strong recommendation; "may" denotes an option.
- Reserved bits and fields must be written as zero and ignored on read unless a document says otherwise.

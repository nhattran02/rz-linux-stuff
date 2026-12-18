# dts_parse.sh

A small script that helps you read a device tree split across many files.

It shows:

- which files a `.dts` file includes
- which nodes each file creates (`+`) or overrides (`~`)
- which `#if` condition a node depends on

## Usage

```sh
./dts_parse.sh FILE.dts             # include tree + nodes per file
./dts_parse.sh FILE.dts -l LABEL    # where a label is defined and overridden
./dts_parse.sh FILE.dts -a          # list all labels
```

## Example

```sh
./dts_parse.sh arch/arm64/boot/dts/renesas/r9a08g046l48-smarc.dts
```

```
Include order
-------------
r9a08g046l48-smarc.dts
└─r9a08g046l48.dtsi
  └─r9a08g046.dtsi
└─rzg3l-smarc-som.dtsi

Parse order
-----------
r9a08g046.dtsi
  + soc (soc)   under /
    + adc@10058000 (adc0)   under /soc
rzg3l-smarc-som.dtsi
  ~ &adc0                                1 props
```

## How to read it

| Symbol | Meaning |
| --- | --- |
| `+` | A new node. The label is in `( )`. |
| `~` | An override. The node was defined in an earlier file. |
| `[C1]` | The node exists only if condition `C1` is true. The list of conditions is printed at the end. |

Files are listed in parse order. The file that is included last is parsed first.

## Trace one label

```sh
./dts_parse.sh FILE.dts -l adc0
```

It prints where `adc0` is defined, which files override it, and the final values.

## Limits

- `#if` is not evaluated. Nodes from all branches are shown, each with its condition.
- Macros are read only from `#define` lines in the `.dts` and `.dtsi` files.

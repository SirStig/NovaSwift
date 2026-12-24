# Reverse engineering

Sources, strongest first:

1. The original executable (EV Nova CE, Windows), decompiled. Behaviour is cited by function
   address. Where reading was not enough, a routine was run alone under emulation.
2. The [Nova Bible](https://andrews05.github.io/evstuff/guides/evnbible.html). Field meanings,
   no formulas.
3. The ResForge templates in
   `third_party/ResForge/Plugins/Sources/NovaTools/Templates.rsrc`, for field offsets.

```
novaswift-extract tmpl <Templates.rsrc> <id>    # spöb 520, shïp 518, shän 517, wëap 522
novaswift-extract raw data/base <type> <id>     # check against real bytes
```

The template dumper walks union sections in sequence, so its offsets for `wëap` and `shän`
branches are not the real record layout.

No decompiled code is kept in the repository.

- [DATA_FORMAT](DATA_FORMAT.md): containers and sprites
- [RESOURCE_FIELDS](RESOURCE_FIELDS.md): verified field offsets and control bits
- [ENGINE_RULES](ENGINE_RULES.md): what the executable does
- [PILOT_IMPORT](PILOT_IMPORT.md): original pilot files

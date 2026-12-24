# Resource fields

Offsets are bytes into the resource, big-endian, checked against real data.

### `mïsn` — 1970 bytes

```
@0   AvailStellar (i16)      @46  CompRewardGovt (i16)
@2   (unused)                @48  CompLegalReward (i16)
@4   AvailLocation (i16)     @50  ShipSubtitle STR# (i16)
@6   AvailRecord (i16)       @52  BriefText dësc (i16)
@8   AvailRating (i16)       @54  QuickBrief dësc (i16)
@10  AvailRandom (i16)       @56  LoadCargoText dësc (i16)
@12  TravelStellar (i16)     @58  DropCargoText dësc (i16)
@14  ReturnStellar (i16)     @60  CompletionText dësc (i16)
@16  CargoType (i16)         @62  FailureText dësc (i16)
@18  CargoQty (i16)          @64  TimeLimit (i16)
@20  CargoPickup (i16)       @66  CanAbort (i16)
@22  CargoDropoff (i16)      @68  ShipDoneText dësc (i16)
@24  ScanMask (u16)          @72  AuxShipCount (i16)
@28  PayVal (i32)            @74  AuxShipDude (i16)
@32  ShipCount (i16)         @76  AuxShipSystem (i16)
@34  ShipSystem (i16)        @80  Flags1 (u16)
@36  ShipDude (i16)          @82  Flags2 (u16)
@38  ShipGoal (i16)          @88  RefuseText dësc (i16)
@40  ShipBehavior (i16)      @90  AvailShipType (i16)
@42  ShipName STR# (i16)
@44  ShipStart (i16)

@92    AvailBits   (255-byte NUL-terminated NCB TEST string)
@347   OnAccept    (255)     @1112  OnFailure (255)
@602   OnRefuse    (255)     @1367  OnAbort   (255)
@857   OnSuccess   (255)     @1622  Require (8 bytes)
                             @1630  DatePostIncrement (i16)
                             @1632  OnShipDone (255)
@1887  AcceptButton (C32)  @1919 RefuseButton (C33)  @1952 DisplayWeight (i16)
```

Offer text follows EV Nova's convention: `dësc` id `3872 + missionID`
(verified: mïsn 128 → dësc 4000 "Delivery to Earth").

### `crön` — fixed head + 3 NCB strings

```
@0 firstDay @2 firstMonth @4 firstYear @6 lastDay @8 lastMonth @10 lastYear
@12 Random @14 Duration @16 PreHoldoff @18 PostHoldoff @20 IndepNews STR# @22 Flags
@24 EnableOn (255)  @279 OnStart (255)  @534 OnEnd (255)
```

### `ränk` — 152 bytes

```
@0 Weight @2 Govt @4 PriceModifier @6 Salary(i32) @10 SalaryCap(i32)
@14 Contribute(8) @22 Flags @24 ConvName(C64) @88 ShortName(C64)
```

### `dësc` / `STR#`

`dësc` is a leading NUL-terminated C-string (the narrative text) followed by
picture/movie/flags. `STR#` is a `u16` count then that many Pascal strings.

## Control bits (NCB)

TEST strings gate availability and use `( )` grouping and `[ ]` counted sets. SET strings apply
effects.

TEST does not use normal precedence (EV Nova CE, sha256 `08fa47d2…`, wrapper 0x00447F20,
tokenizer 0x00448BE0, evaluator 0x00449020):

- Every `&` or `|` starts from the latest operand. With bits 2 and 3 set, `b1 & b2 & b3` is true.
  With only bit 1 set, `b1 | b2 & b3` is false. Doubled `&&` is one token.
- Repeated `!` sets one pending negation: `!!b1` is `!b1`, but `!(!b1)` is `b1`.
- `[ ]` counts true operands, compared with `=`, `<`, `>`. `( [b1 b2 b3] = 2 )` works; without
  the spaces it can return false.
- Only a result of exactly one passes.

Parenthesise every binary operation in new plug-ins.

Operands (case-insensitive):

| token | meaning |
|-------|---------|
| `bN` | control bit N is set |
| `oN` | player has outfit N |
| `eN` | player has explored system N |
| `pN` | unregistered ≤ N days (registered player ⇒ always true) |
| `g` | player is male |

Example (real mïsn #128): `!(b511 | b515) & !b350`.

**SET** (side effects), whitespace-separated ops:

| token | effect | token | effect |
|-------|--------|-------|--------|
| `bN` `!bN` `^bN` | set / clear / toggle bit | `GN` `DN` | grant / remove outfit |
| `SN` `AN` `FN` | start / abort / fail mission | `KN` `LN` | activate / deactivate rank |
| `MN` `NN` | move to system | `CN` `EN` `HN` | change ship (variants) |
| `YN` `UN` | destroy / regen stellar | `PN` | play sound |
| `XN` | explore system | `TN` | change ship title (STR#) |
| `Q` `QN` | leave stellar (opt. message) | `R(a b)` | random 50/50 |

Example (real mïsn #128 OnSuccess): `b350 b6666`.

## `gövt` (192 bytes)

```
voiceType@0 flags1@2 flags2@4 scanFine@6 crimeTolerance@8 smugglePenalty@10
disablePenalty@12 boardPenalty@14 killPenalty@16 shootPenalty@18 initialRecord@20
maxOdds@22 classes@24(x4) allies@32(x4) enemies@40(x4) skillMult@48 scanMask@50
commName@52(16) targetCode@68(16) require@84(8) jamming1-4@92 mediumName@100(64)
mapColor@164 shipColor@168 interface@172 newsPic@174
```

## `shïp` (1860 bytes)

```
inherentAI@66 strength@70 inherentGovt@72
weapons@18 (4 x id,count,ammo)   fifth slot@1742
outfits@78 (4 x id,count)        second table@880 (empty in stock data)
HireRandom@906 (i16)   OnCapture@976 (255)   OnRetire@1231 (255)
UpgradeTo@1832 (id)    EscUpgrdCost@1834 (i32)
EscSellValue@1838 (i32, 0 in stock: 10% of Cost)   EscortType@1842 (i16)
```

The fuel field is at @10 (recharge @94): 100 units is one jump, and the afterburner uses it.

## `oütf` (1028 bytes)

```
displayWeight@0 mass@2 techLevel@4 modType@6 modVal@8 maximum@10 flags@12 cost@14(i32)
modifiers 2-4 @18/22/26 (type, value)   contribute@30(8) require@38(8)
availability@46(255) onPurchase@301(255) onSell@556(255)
name@811(64) lowercaseName@875(64) lowercasePlural@939(65)
itemClass@1004 scanMask@1006 buyRandom@1008 requireGovt@1010
```

`modVal` is a `wëap` id for both weapon (1) and ammunition (3) outfits.

## `jünk` (676 bytes)

```
soldAt@0 (8 ids)  boughtAt@16 (8 ids)  basePrice@32  flags@34  scanMask@36
lcName@38(64)  abbrev@102(64)  buyOn@166(255)  sellOn@421(255)
```

## `öops` (282 bytes)

```
stellar@0  commodity@2  priceDelta@4  duration@6  freq@8  activateOn@10(256)
```

A `STR ` resource at 9300-9305 overrides a commodity base price; otherwise STR# 4004 is used.

## `flët` (306 bytes)

```
leadShip@0  escorts@2 (x4)  min@10 (x4)  max@18 (x4)  govt@26  linkSyst@28
appearOn@30(256)  quote STR#@286  flags@288 (0x0001 freighters carry random cargo)
```

## `spöb` domination fields

```
tribute@10 (-1 or 0: 1000 x tech level)  defenseDude@28  defCount@30
flags2@32 (0x0020 always dominated)  onDominate@54(255)  onRelease@309(255)
```

`defCount` above 1000 means waves: the last digit is the wave size, and the other digits, with
1 subtracted from the first, are the total. 1082 is 8 ships in waves of 2; 7006 is 600 in waves
of 6.

## AI fields

| Resource | Offsets |
|---|---|
| `düde` | AIType 0, govt 2, flags 4, ships[16] 8, probs[16] 40 |
| `sÿst` | dudes[8] 68, probs[8] 84, avgShips 100, govt 102 |
| `wëap` | reload 0, duration 2, armorDmg 4, shieldDmg 6, guidance 8, speed 10 |

`përs` ShieldMod (offset 40, percent) scales both shields and armor when positive
(armor helper 0x004637A0).

`flët.LinkSyst`: -1 any system; 128-2175 one system; 10000+ a government's systems; 15000+ its
allies' systems; 20000+ any other government's; 25000+ its enemies'.

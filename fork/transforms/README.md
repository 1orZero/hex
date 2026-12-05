# Traditional Chinese numerals for macOS dictation

This optional Hex transformation converts numbers in selected Taiwan Mandarin expressions into Chinese numerals. For example, `第2次花了2個月` becomes `第二次花了兩個月`. A Chinese month and day convert together, as in `十二月三號` → `12月3號`. An accompanying Chinese year converts as well: `二〇二六年十月十日` → `2026年10月10日`. Standalone years, months and days, Chinese weekdays such as `星期一`, and fullwidth-comma lists such as `1，2，3個` stay as written. Times, prices, and technical identifiers remain protected. The transformation runs locally after recognition and does not change the speech model, need network or program access, or read dictation history.

## Install and enable

1. Back up `~/.config/hex/hex.config.ts`, then copy [zh-tw-numerals.ts](zh-tw-numerals.ts) next to it.
2. Add the import to the top of your existing configuration and the property to its existing `transformations` object. Do not replace the file or create a second configuration.

   ```ts
   import { createNumeralTransform } from "./zh-tw-numerals.ts"
   // Inside the existing transformations object:
   "zh-tw-numerals": createNumeralTransform({ tier3: true }),
   ```

3. Wait for Hex to reload the configuration. In Output, add the step to the mode you want to change. Place it after `traditional-chinese` or `jev` and before `cjk-spacing` if you use those steps.

If your existing configuration uses network requests or programs, editing the file invalidates its previous approval. Review the requested permissions before approving it again. The numerals step itself requires no new permissions.

## Disable or restore

- Set `tier3: false` to leave standalone counters and durations such as `2個月` unchanged. Date, idiom, approximation, ordinal, and weekday rules still run.
- To disable all conversions, remove the step from the mode in Output. You can then delete its property, import, and module, or restore your configuration backup.

See the [synthetic evaluation](../../tests/fixtures/numerals-qa/README.md) for coverage and reproduction steps. The evaluation measures text rules and does not test Qwen recognition.

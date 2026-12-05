type Interval = { start: number; end: number }
type Edit = Interval & { value: string }
type Match = Interval & { id: string; tier: 1 | 2 | 3; order: number; edits: Edit[] }
type Options = { tier3?: boolean }
type Template = { id: string; pieces: string[]; expression: RegExp }

const numbers = ["", "一", "二", "三", "四", "五", "六", "七", "八", "九", "十"]
const values = new Map(numbers.slice(1).map((word, index) => [word, index + 1]))
values.set("兩", 2)
const han = /^\p{Script=Han}$/u
const digit = /^[0-9]$/
const counter = "個月|小時|分鐘|個|次|遍|位|天|年|秒|張|本|台|件"
const units = "ms|s|min|h|Hz|kHz|MHz|GHz|B|KB|MB|GB|TB|KiB|MiB|GiB|px|mm|cm|m|km|g|kg|mL|L|V|W|A|°C|°F"
const currencies = [
  "AED AFN ALL AMD ANG AOA ARS AUD AWG AZN BAM BBD BDT BGN BHD BIF BMD BND BOB BOV BRL BSD BTN BWP BYN BZD",
  "CAD CDF CHE CHF CHW CLF CLP CNY COP COU CRC CUP CVE CZK DJF DKK DOP DZD EGP ERN ETB EUR FJD FKP GBP GEL",
  "GHS GIP GMD GNF GTQ GYD HKD HNL HTG HUF IDR ILS INR IQD IRR ISK JMD JOD JPY KES KGS KHR KMF KPW KRW",
  "KWD KYD KZT LAK LBP LKR LRD LSL LYD MAD MDL MGA MKD MMK MNT MOP MRU MUR MVR MWK MXN MXV MYR MZN NAD",
  "NGN NIO NOK NPR NZD OMR PAB PEN PGK PHP PKR PLN PYG QAR RON RSD RUB RWF SAR SBD SCR SDG SEK SGD SHP SLE",
  "SOS SRD SSP STN SVC SYP SZL THB TJS TMT TND TOP TRY TTD TWD TZS UAH UGX USD USN UYI UYU UYW UZS VED VES",
  "VND VUV WST XAF XAG XAU XBA XBB XBC XBD XCD XCG XDR XOF XPD XPF XPT XSU XTS XUA YER ZAR ZMW ZWG",
].join(" ").replace(/ /g, "|")
const technicalChar = /[A-Za-z0-9０-９_.\-/\\#@:+=*^~%$＿．－／＼＃＠：＋＝＊＾～％＄±−×÷≤≥‰°]/
const technicalToken = new RegExp(`${technicalChar.source}+`, "g")
const plainDigits = /^[0-9]+$/
const approximatePairs = new Set(["1:2", "2:3", "3:4", "3:5", "4:5", "5:6", "6:7", "7:8", "8:9"])
const numericSeries = /[0-9]+(?:(?: *、 *| +)[0-9]+)+/g
const commaSeries = new RegExp(`(?<!${technicalChar.source})[0-9]+(?:(?: *[、，] *| +)[0-9]+)+`, "g")
const approximation = new RegExp(`([0-9]+)( *、 *| +)([0-9]+)( *)(${counter}|成)`, "g")
const noApproximatePrefix = /(?:第|星期|週|禮拜) *$/
const telephone = /(?:[+＋] *)?(?:[0-9]+|\([0-9]+\))(?:(?:[ -]+|\b(?=\())(?:[0-9]+|\([0-9]+\)))+/g
const protectedPatterns = [
  /0[0-9]*|[0-9]{4,}/g,
  /[0-9]+(?:,[0-9]+)+/g,
  /[0-9]+(?: *[-~～–—−至] *[0-9]+)+/g,
  /(?:(?:西元|民國) *)?[0-9]+ *年 *[0-9]+ *月(?: *[0-9]+ *[日號])?/g,
  /(?:西元|民國) *[0-9]+(?: *年)?/g,
  /[0-9]+ *(?:年代|月|日|號)(?: *[0-9]+ *[日號])?/g,
  /[0-9]+ *點 *(?:鐘|半|[0-9]+ *分)/g,
  /(?:上午|下午|凌晨|中午|晚上) *[0-9]+ *點(?: *[0-9]+ *分)?/g,
  /(?:分機|電話|編號|郵遞區號) *[：:]? *[0-9]+/g,
  new RegExp(`(?:\\p{Sc}|(?<![A-Za-z])(?:${currencies})) *[0-9]+`, "gu"),
  /[0-9]+ *(?:元|塊錢|美元|台幣|美金|圓)/g,
  /百分之 *[0-9]+/g,
  new RegExp(`[0-9]+ +(?:${units})(?![A-Za-z0-9_])`, "g"),
  /(?<![A-Za-z0-9_])(?:HTTP|Python|macOS|IPv|USB) +[0-9]+/g,
]

const templates = [
  "一下子", "一下", "一些", "一會兒", "一起", "一直", "一樣", "一般",
  "一定", "一半", "一再", "萬一",
  "有一點", "多一點", "少一點", "快一點", "慢一點", "早一點", "晚一點", "差一點", "一點點",
  "一舉兩得", "三心二意", "五花八門", "獨一無二", "十全十美", "一五一十", "七上八下", "十之八九",
].map((id): Template => {
  const pieces = [...id]
  const pattern = pieces.map((char, index) => {
    const value = values.get(char)
    const gap = index > 0 && (value !== undefined || values.has(pieces[index - 1])) ? " *" : ""
    return gap + (value === undefined ? char : `(${char}|${value})`)
  }).join("")
  return { id, pieces, expression: new RegExp(`(?=(${pattern}))`, "gu") }
})

const ordinal = /第( *)([0-9]+)(?:( +)(?=\p{Script=Han}))?/gu
const weekday = /(星期|週|禮拜)( *)([0-9]+)/g
const weekdayPrefix = /(?:星期|週|禮拜) *$/
const asciiYearPrefix = /[0-9]+ *年 *$/
const calendarEra = /(?:民國|西元前?|公元前?) *$/
const chineseUnit = "[一二三四五六七八九]"
const numeralBoundary = "(?<![0-9０-９零〇一二兩两三四五六七八九十廿卅卌百千萬万億亿兆壹貳贰參叁肆伍陸陆柒捌玖拾佰仟])"
const chineseDate = new RegExp(
  numeralBoundary +
  `(十[一二]?|${chineseUnit})( *)月( *)(三十一?|二?十${chineseUnit}?|${chineseUnit}) *[日號]`,
  "g",
)
const chineseYearPrefix = new RegExp(`${numeralBoundary}([零〇一二兩三四五六七八九十百千]+) *年 *$`)
const yearDigits = new RegExp(`^${chineseUnit}[零〇一二三四五六七八九]{0,3}$`)
const yearPlaces = new RegExp(
  `^(?:([一二兩三四五六七八九])千)?(?:([一二兩三四五六七八九])百)?([零〇])?(${chineseUnit}?十)?(${chineseUnit})?$`,
)
const quantity = new RegExp(`([0-9]+)( *)(${counter})`, "g")

function intersects(a: Interval, b: Interval): boolean {
  return a.start < b.end && b.start < a.end
}

function fullNumber(text: string, start: number, end: number): boolean {
  return !digit.test(text[start - 1] ?? "") && !digit.test(text[end] ?? "")
}

function numberStart(text: string, start: number): number {
  let left = start
  while (left > 0 && text[left - 1] === " ") left--
  if (left === start || left === 0) return start
  const previous = text.codePointAt(left - 1)
  const index = previous !== undefined && previous >= 0xdc00 && previous <= 0xdfff ? left - 2 : left - 1
  return han.test(text.slice(index, left)) ? left : start
}

function protection(text: string): Interval[] {
  const locks: Interval[] = []
  for (const found of text.matchAll(technicalToken)) {
    if (/[0-9]/.test(found[0]) && !plainDigits.test(found[0])) {
      locks.push({ start: found.index, end: found.index + found[0].length })
    }
  }
  for (const [index, pattern] of protectedPatterns.entries()) {
    for (const found of text.matchAll(pattern)) {
      const start = found.index
      const end = start + found[0].length
      if (index !== 0 || fullNumber(text, start, end)) locks.push({ start, end })
    }
  }
  for (const found of text.matchAll(telephone)) {
    const count = found[0].replace(/[^0-9]/g, "").length
    if (count >= 7 && count <= 15) locks.push({ start: found.index, end: found.index + found[0].length })
  }
  for (const found of text.matchAll(commaSeries)) {
    if (found[0].includes("，")) locks.push({ start: found.index, end: found.index + found[0].length })
  }
  for (const found of text.matchAll(numericSeries)) {
    const digits = found[0].match(/[0-9]+/g) ?? []
    const start = found.index
    const end = start + found[0].length
    if (digits.length !== 2 || !approximatePairs.has(digits.join(":")) || noApproximatePrefix.test(text.slice(0, start))) {
      locks.push({ start, end })
    }
  }
  locks.sort((a, b) => a.start - b.start || a.end - b.end)
  const merged: Interval[] = []
  for (const lock of locks) {
    const last = merged[merged.length - 1]
    if (last && lock.start < last.end) last.end = Math.max(last.end, lock.end)
    else merged.push(lock)
  }
  return merged
}

function tierOne(text: string): Match[] {
  const matches: Match[] = []
  for (const [order, { id, pieces, expression }] of templates.entries()) {
    for (const found of text.matchAll(expression)) {
      let cursor = found.index
      let capture = 2
      let valid = true
      const edits: Edit[] = []
      for (const [index, char] of pieces.entries()) {
        while (text[cursor] === " ") cursor++
        const token = values.has(char) ? found[capture++] : char
        const end = cursor + token.length
        if (token !== char) {
          if (!fullNumber(text, cursor, end)) {
            valid = false
            break
          }
          let right = end
          if (index < pieces.length - 1) while (text[right] === " ") right++
          edits.push({ start: numberStart(text, cursor), end: right, value: char })
        }
        cursor = end
      }
      if (valid && edits.length) {
        matches.push({ id, tier: 1, order, start: found.index, end: cursor, edits })
      }
    }
  }
  for (const found of text.matchAll(approximation)) {
    const [, a, separator, b, gap] = found
    const start = found.index
    if (!approximatePairs.has(`${a}:${b}`) || noApproximatePrefix.test(text.slice(0, start))) continue
    const second = start + a.length + separator.length
    matches.push({
      id: "approximation", tier: 1, order: templates.length, start, end: start + found[0].length,
      edits: [
        { start: numberStart(text, start), end: second, value: a === "2" ? "兩" : numbers[Number(a)] },
        { start: second, end: second + b.length + gap.length, value: b === "2" ? "兩" : numbers[Number(b)] },
      ],
    })
  }
  return matches
}

function lowerTiers(text: string, useCounters: boolean): Match[] {
  const matches: Match[] = []
  for (const found of text.matchAll(ordinal)) {
    const [, gap, digits, tail = ""] = found
    const value = Number(digits)
    if (value < 1 || value > 10) continue
    const start = found.index
    const end = start + found[0].length
    matches.push({ id: "ordinal", tier: 2, order: 0, start, end, edits: [
      { start: start + 1, end: start + 1 + gap.length + digits.length + tail.length, value: numbers[value] },
    ] })
  }
  for (const found of text.matchAll(weekday)) {
    const [, word, , digits] = found
    const value = Number(digits)
    if (value < 1 || value > 6) continue
    const start = found.index
    const end = start + found[0].length
    matches.push({ id: "weekday", tier: 2, order: 1, start, end, edits: [
      { start: start + word.length, end, value: numbers[value] },
    ] })
  }
  if (useCounters) for (const found of text.matchAll(quantity)) {
    const [, digits, gap] = found
    const start = found.index
    const value = Number(digits)
    if (value < 1 || value > 10 || noApproximatePrefix.test(text.slice(0, start))) continue
    matches.push({ id: "quantity", tier: 3, order: 0, start, end: start + found[0].length, edits: [
      { start: numberStart(text, start), end: start + digits.length + gap.length, value: value === 2 ? "兩" : numbers[value] },
    ] })
  }
  return matches
}

function dateValue(word: string): string {
  const [first, last] = word.split("十")
  if (last === undefined) return String(numbers.indexOf(first))
  return String((first === "" ? 1 : numbers.indexOf(first)) * 10 + numbers.indexOf(last))
}

function yearEdit(prefix: string): Edit | undefined {
  const found = chineseYearPrefix.exec(prefix)
  if (!found) return
  const [, word] = found
  let year: number
  if (yearDigits.test(word)) {
    year = Number([...word].map(char => values.get(char) ?? 0).join(""))
  } else {
    const places = yearPlaces.exec(word)
    if (!places) return
    const [, thousands, hundreds, zero, tens, ones] = places
    const skippedPlace = (thousands && !hundreds && (tens || ones)) || (hundreds && !tens && ones)
    if (Boolean(zero) !== Boolean(skippedPlace)) return
    year = (values.get(thousands) ?? 0) * 1000 + (values.get(hundreds) ?? 0) * 100
      + (tens ? Number(dateValue(tens)) : 0) + (values.get(ones) ?? 0)
  }
  if (!year || (year < 100 && !calendarEra.test(prefix.slice(0, found.index)))) return
  return { start: found.index, end: found.index + word.length, value: String(year) }
}

function rewrite(text: string, useCounters: boolean): string {
  const hasAscii = /[0-9]/.test(text)
  const locks = hasAscii ? protection(text) : []
  const changes: Edit[] = []
  for (const found of text.matchAll(chineseDate)) {
    const start = found.index
    const prefix = text.slice(0, start)
    if (weekdayPrefix.test(prefix)) continue
    const [, month, beforeMonth, afterMonth, day] = found
    const dayStart = start + month.length + beforeMonth.length + 1 + afterMonth.length
    const year = yearEdit(prefix)
    locks.push({ start: year?.start ?? asciiYearPrefix.exec(prefix)?.index ?? start, end: start + found[0].length })
    if (year) changes.push(year)
    changes.push(
      { start, end: start + month.length, value: dateValue(month) },
      { start: dayStart, end: dayStart + day.length, value: dateValue(day) },
    )
  }
  if (!hasAscii && changes.length === 0) return text
  const free = (match: Match): boolean => !locks.some(lock => intersects(lock, match))
    && !match.edits.some(edit => locks.some(lock => intersects(lock, edit)))
  const proposals = hasAscii ? tierOne(text).filter(free) : []
  proposals.sort((a, b) => (b.end - b.start) - (a.end - a.start) || a.order - b.order)
  const edits = new Map<number, Edit>()
  for (const match of proposals) {
    for (const edit of match.edits) {
      let digitStart = edit.start
      while (text[digitStart] === " ") digitStart++
      const other = edits.get(digitStart)
      if (!other) edits.set(digitStart, edit)
      else if (other.value === edit.value) {
        other.start = Math.min(other.start, edit.start)
        other.end = Math.max(other.end, edit.end)
      }
    }
  }
  const occupied: Interval[] = [...edits.keys()].map(start => {
    let end = start + 1
    while (digit.test(text[end] ?? "")) end++
    return { start, end }
  })
  for (const edit of edits.values()) changes.push(edit)
  const lower = hasAscii ? lowerTiers(text, useCounters) : []
  lower.sort((a, b) => a.tier - b.tier || a.start - b.start || b.end - a.end || a.order - b.order)
  for (const match of lower) {
    if (!free(match) || occupied.some(span => intersects(span, match))) continue
    occupied.push(match)
    changes.push(...match.edits)
  }
  changes.sort((a, b) => a.start - b.start || a.end - b.end)
  let cursor = 0
  let output = ""
  for (const edit of changes) {
    output += text.slice(cursor, Math.max(cursor, edit.start)) + edit.value
    cursor = Math.max(cursor, edit.end)
  }
  return output + text.slice(cursor)
}

export function createNumeralTransform({ tier3 = true }: Options = {}) {
  return {
    name: "Traditional Chinese numerals (Taiwan)",
    transform(text: string): string {
      return rewrite(text, tier3)
    },
  }
}

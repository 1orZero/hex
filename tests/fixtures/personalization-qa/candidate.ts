const lexicon: { term: string; alias: string }[] = __QA_LEXICON__

const rules = lexicon.map(({ term, alias }) => {
  const literal = alias.replace(/[.*+?^${}()|[\]\\]/g, "\\$&")
  const spelling = literal.replace(/[a-z]/g, (letter) => "[" + letter + letter.toUpperCase() + "]")
  return { term, pattern: new RegExp("(模組代號|套件名稱)( *)" + spelling + "(?=$|[\\s，。！？、,.!?])", "g") }
})

export default {
  transformations: {
    "qa-canonical-name": {
      name: "QA canonical name",
      transform: (text: string) => rules.reduce(
        (result, { term, pattern }) => result.replace(pattern, (_, prefix, spaces) => prefix + spaces + term),
        text,
      ),
    },
  },
}

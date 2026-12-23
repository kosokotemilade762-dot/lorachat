# Agreeing on words

Use this when you and the user, or two people on the project, mean different things by one word.

1. Pick the words that carry meaning: things, statuses, roles, actions. Start with 5 to 7 at most.
2. Ask one plain question per word: "When you say *invoice*, do you mean the PDF a supplier sends,
   or the record in our system?" Offer the smallest definition first. If it can be just an ID for
   now, say so.
3. Write each one in `docs/GLOSSARY.md`: term, one-sentence meaning, concrete example, what it is not.
4. Name files, screens and functions after these terms.
5. When a meaning changes, update the row and keep the old meaning under "used to mean".

Rules:
- Propose a meaning and let the user confirm it. A wrong glossary is worse than none.
- One word, one meaning. Split an overloaded word ("supplier invoice", "our invoice record").
- If the project already defines the words somewhere (schema, enums, docs), start from that.
- If the disagreement is really about the product, settle that with the user first.
- Keep it to one page. It holds words, not things to build.

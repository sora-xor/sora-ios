# Old Akkadian localization policy

The `akk` locale uses a readable scholarly Latin transliteration. It follows Old
Akkadian spelling and morphology where the source material permits, including
case endings and mimation. Cuneiform is not used because a single normalized UI
term can have several period- and context-dependent sign spellings.

Modern software and finance concepts are expressed as semantic compounds made
from ancient words. The compounds are intentionally transparent neologisms;
they do not claim that the complete modern phrase is attested in an ancient
text.

| Modern concept | Akkadian rendering | Semantic image |
| --- | --- | --- |
| wallet | `bīt kaspim` | house of silver/money |
| account | `nikkassum` | reckoning/account |
| network | `ḫarrānum` | road or journey |
| node | `bābum` | gate |
| transaction | `tērtum` | instruction, report, or dispatched matter |
| hash | `kunukkum` | seal or sealed mark |
| block | `libittum` | brick |
| blockchain | `ṣerret libittim` | chain of bricks |
| backup | `ṭuppum šanûm` | second tablet |
| password | `awāt pītim` | word of opening |
| passphrase | `ṣerret awātim` | chain of words |
| seed | `zēr niṣirtim` | seed of the secret |
| liquidity | `mê kaspim` | waters of silver/money |
| liquidity pool | `būrtum` | well |
| decentralized | `lā bēlim` | without a single lord |
| email | `ṭuppum ša šamêm` | tablet of the heavens |
| smartphone | `ṭuppum qātim` | hand-tablet |
| vote | `ṭēmum` | considered decision or counsel |
| curve | `qaštum` | bow, used as the image of a curve |

Names, ticker symbols, standards, formulas, and protocol identifiers remain
literal when changing them would make the product unsafe or ambiguous: SORA,
Polkaswap, XOR, QR, PIN, IBAN, JSON, URL, TBC, XYK, and `x*y=k` are examples.

## English fallbacks for the test locale

The Nexus build includes this partial test locale. The section above the
generated marker contains the local entries. For remaining keys, the section
below it copies the exact current English strings. This also covers direct
bundle lookups that would otherwise display raw identifiers or outdated text.
These entries still need translation and language review.

Add reviewed translations above the marker. After editing English or the
test locales, run `python3 SoraPassport/Scripts/sync-tester-fallbacks.py --write`
from the repository root and review the diff. Run the same command without
`--write` to check for stale entries without changing files.

Primary language references:

- I. J. Gelb, *Old Akkadian Writing and Grammar*: <https://isac.uchicago.edu/sites/default/files/uploads/shared/docs/mad2.pdf>
- I. J. Gelb, *Glossary of Old Akkadian*: <https://isac.uchicago.edu/sites/oi.uchicago.edu/files/uploads/shared/docs/mad3.pdf>
- Oracc, *Early Akkadian glossary*: <https://oracc.museum.upenn.edu/dcclt/cbd/akk-x-earakk/onebigfile.html>


# Genre-Familien

Wikidata fuehrt feine, nach Film und Serie getrennte Genres (P136), teils ohne deutsche
Bezeichnung. Der Server fasst sie fuer `GET /genres`, den Filter `genre=` und die Kurzfassung in
`GET /titel` zu Familien zusammen; die Namen der Familien stehen hier in de und en, also immer in
der angefragten Sprache. Ein Genre ohne Familie steht unter `sonstiges` mit seinem Namen aus
Wikidata. Familien nach der Genre-Liste von TMDB (ohne "TV-Film").

Zuordnung: zuerst die Tabelle (Q-ID, auch leer fuer "bewusst Sonstiges"), sonst die Wortregeln
auf den Namen in de und en (Teilwort, klein geschrieben). Ein Genre kann zu mehreren Familien
gehoeren. Neue Genres: Zeile in `GenreFamilien.zuordnung` ergaenzen, dann dieses Skript.

Diese Seite schreibt `FilmhortProtokoll/scripts/genre-familien.py` aus `GenreFamilien.swift`.

## Familien

| id | de | en |
|---|---|---|
| `action` | Action | Action |
| `abenteuer` | Abenteuer | Adventure |
| `animation` | Animation | Animation |
| `dokumentation` | Dokumentation | Documentary |
| `drama` | Drama | Drama |
| `familie` | Familie | Family |
| `fantasy` | Fantasy | Fantasy |
| `historie` | Historie | History |
| `horror` | Horror | Horror |
| `komoedie` | Komödie | Comedy |
| `krieg` | Krieg | War |
| `krimi` | Krimi | Crime |
| `musik` | Musik | Music |
| `mystery` | Mystery | Mystery |
| `romantik` | Romantik | Romance |
| `science-fiction` | Science-Fiction | Science Fiction |
| `thriller` | Thriller | Thriller |
| `western` | Western | Western |
| `sonstiges` | Sonstiges | Other |

## Tabelle (97 Genres)

| Q-ID | Genre (Wikidata, de) | Familien |
|---|---|---|
| [Q319221](https://www.wikidata.org/wiki/Q319221) | Abenteuerfilm | Abenteuer |
| [Q56064758](https://www.wikidata.org/wiki/Q56064758) | Abenteuerserie | Abenteuer |
| [Q15898171](https://www.wikidata.org/wiki/Q15898171) | Survival-Film | Abenteuer |
| [Q188473](https://www.wikidata.org/wiki/Q188473) | Actionfilm | Action |
| [Q2678111](https://www.wikidata.org/wiki/Q2678111) | Actionkomoedie | Action, Komödie |
| [Q343782](https://www.wikidata.org/wiki/Q343782) | Actionserie | Action |
| [Q3990883](https://www.wikidata.org/wiki/Q3990883) | Actionthriller | Action, Thriller |
| [Q2297927](https://www.wikidata.org/wiki/Q2297927) | Agentenfilm | Action, Thriller |
| [Q2642760](https://www.wikidata.org/wiki/Q2642760) | Buergerwehrfilm | Action |
| [Q16538713](https://www.wikidata.org/wiki/Q16538713) | chase film | Action |
| [Q1776156](https://www.wikidata.org/wiki/Q1776156) | Frauen mit Waffen | Action |
| [Q846544](https://www.wikidata.org/wiki/Q846544) | Katastrophenfilm | Action |
| [Q1033891](https://www.wikidata.org/wiki/Q1033891) | Martial-Arts-Film | Action |
| [Q3745429](https://www.wikidata.org/wiki/Q3745429) | Ninjafilm | Action |
| [Q20656232](https://www.wikidata.org/wiki/Q20656232) | Science-Fiction-Action-Film | Action, Science-Fiction |
| [Q1535153](https://www.wikidata.org/wiki/Q1535153) | Superheldenfilm | Action, Fantasy |
| [Q15858553](https://www.wikidata.org/wiki/Q15858553) | Wuxia-Film | Action |
| [Q202866](https://www.wikidata.org/wiki/Q202866) | Animationsfilm | Animation |
| [Q581714](https://www.wikidata.org/wiki/Q581714) | Zeichentrickserie | Animation |
| [Q93204](https://www.wikidata.org/wiki/Q93204) | Dokumentarfilm | Dokumentation |
| [Q102429885](https://www.wikidata.org/wiki/Q102429885) | Coming-of-Age-Film | Drama |
| [Q1366112](https://www.wikidata.org/wiki/Q1366112) | Dramaserie | Drama |
| [Q859369](https://www.wikidata.org/wiki/Q859369) | Dramedy | Drama, Komödie |
| [Q645928](https://www.wikidata.org/wiki/Q645928) | Filmbiografie | Drama, Historie |
| [Q130232](https://www.wikidata.org/wiki/Q130232) | Filmdrama | Drama |
| [Q116514801](https://www.wikidata.org/wiki/Q116514801) | historisches Filmdrama | Drama, Historie |
| [Q1786567](https://www.wikidata.org/wiki/Q1786567) | Krankenhausserie | Drama |
| [Q113485322](https://www.wikidata.org/wiki/Q113485322) | Krimidrama | Drama, Krimi |
| [Q7210294](https://www.wikidata.org/wiki/Q7210294) | political drama | Drama |
| [Q628165](https://www.wikidata.org/wiki/Q628165) | Roadmovie | Drama |
| [Q116456802](https://www.wikidata.org/wiki/Q116456802) | war drama | Drama, Krieg |
| [Q98526245](https://www.wikidata.org/wiki/Q98526245) | fantasy television series | Fantasy |
| [Q157394](https://www.wikidata.org/wiki/Q157394) | Fantasyfilm | Fantasy |
| [Q326439](https://www.wikidata.org/wiki/Q326439) | High Fantasy | Fantasy |
| [Q7644030](https://www.wikidata.org/wiki/Q7644030) | supernatural fiction | Fantasy, Mystery |
| [Q3634883](https://www.wikidata.org/wiki/Q3634883) | Uebernatuerlicher Film | Fantasy |
| [Q17013749](https://www.wikidata.org/wiki/Q17013749) | Historienfilm | Historie |
| [Q542475](https://www.wikidata.org/wiki/Q542475) | Kostuemfilm | Historie |
| [Q652256](https://www.wikidata.org/wiki/Q652256) | Monumentalfilm | Historie |
| [Q31888058](https://www.wikidata.org/wiki/Q31888058) | Geisterfilm | Horror |
| [Q20220309](https://www.wikidata.org/wiki/Q20220309) | Horror-Fernsehserie | Horror |
| [Q200092](https://www.wikidata.org/wiki/Q200092) | Horrorfilm | Horror |
| [Q1342372](https://www.wikidata.org/wiki/Q1342372) | Monsterfilm | Horror |
| [Q604725](https://www.wikidata.org/wiki/Q604725) | Psycho-Horror | Horror |
| [Q123291714](https://www.wikidata.org/wiki/Q123291714) | religious horror | Horror |
| [Q10663882](https://www.wikidata.org/wiki/Q10663882) | Sciencefiction-Horrorfilm | Horror, Science-Fiction |
| [Q909586](https://www.wikidata.org/wiki/Q909586) | Splatterfilm | Horror |
| [Q2137852](https://www.wikidata.org/wiki/Q2137852) | Vampirfilm | Horror |
| [Q3072049](https://www.wikidata.org/wiki/Q3072049) | Zombiefilm | Horror |
| [Q1747837](https://www.wikidata.org/wiki/Q1747837) | Zombiekomoedie | Horror, Komödie |
| [Q663106](https://www.wikidata.org/wiki/Q663106) | Buddy-Film | Komödie |
| [Q5442753](https://www.wikidata.org/wiki/Q5442753) | Female Buddy-Film | Komödie |
| [Q157443](https://www.wikidata.org/wiki/Q157443) | Filmkomoedie | Komödie |
| [Q622548](https://www.wikidata.org/wiki/Q622548) | Filmparodie | Komödie |
| [Q9335576](https://www.wikidata.org/wiki/Q9335576) | komoediantische Fernsehserie | Komödie |
| [Q7225114](https://www.wikidata.org/wiki/Q7225114) | politische Satire | Komödie |
| [Q860626](https://www.wikidata.org/wiki/Q860626) | romantische Komoedie | Komödie, Romantik |
| [Q5778924](https://www.wikidata.org/wiki/Q5778924) | Schwarze Komoedie | Komödie |
| [Q170238](https://www.wikidata.org/wiki/Q170238) | Sitcom | Komödie |
| [Q369747](https://www.wikidata.org/wiki/Q369747) | Kriegsfilm | Krieg |
| [Q904447](https://www.wikidata.org/wiki/Q904447) | Military-Science-Fiction | Krieg, Science-Fiction |
| [Q185867](https://www.wikidata.org/wiki/Q185867) | Film noir | Krimi |
| [Q496523](https://www.wikidata.org/wiki/Q496523) | Heist-Movie | Krimi |
| [Q19367312](https://www.wikidata.org/wiki/Q19367312) | Krimi-Thriller | Krimi, Thriller |
| [Q959790](https://www.wikidata.org/wiki/Q959790) | Kriminalfilm | Krimi |
| [Q2421031](https://www.wikidata.org/wiki/Q2421031) | Neo-Noir | Krimi |
| [Q842256](https://www.wikidata.org/wiki/Q842256) | Musikfilm | Musik |
| [Q1200678](https://www.wikidata.org/wiki/Q1200678) | Mysteryfilm | Mystery |
| [Q1054574](https://www.wikidata.org/wiki/Q1054574) | Liebesfilm | Romantik |
| [Q20656352](https://www.wikidata.org/wiki/Q20656352) | Alternativer Historienfilm (Alternativweltgeschichte) | Science-Fiction |
| [Q1077883](https://www.wikidata.org/wiki/Q1077883) | Biopunk | Science-Fiction |
| [Q174526](https://www.wikidata.org/wiki/Q174526) | Cyberpunk | Science-Fiction |
| [Q20443008](https://www.wikidata.org/wiki/Q20443008) | Dystopiefilm | Science-Fiction |
| [Q1341051](https://www.wikidata.org/wiki/Q1341051) | Endzeitfilm | Science-Fiction |
| [Q47009776](https://www.wikidata.org/wiki/Q47009776) | Endzeitfilm (post-apokalyptisch) | Science-Fiction |
| [Q140472311](https://www.wikidata.org/wiki/Q140472311) | science fiction television series | Science-Fiction |
| [Q471839](https://www.wikidata.org/wiki/Q471839) | Science-Fiction-Film | Science-Fiction |
| [Q468478](https://www.wikidata.org/wiki/Q468478) | Space Opera | Science-Fiction |
| [Q4235011](https://www.wikidata.org/wiki/Q4235011) | Space Western | Science-Fiction, Western |
| [Q1894374](https://www.wikidata.org/wiki/Q1894374) | tech noir | Science-Fiction |
| [Q104765957](https://www.wikidata.org/wiki/Q104765957) | Zeitreisefilm | Science-Fiction |
| [Q109733333](https://www.wikidata.org/wiki/Q109733333) | Politthrillerfilm | Thriller |
| [Q590103](https://www.wikidata.org/wiki/Q590103) | Psychothriller | Thriller |
| [Q11304653](https://www.wikidata.org/wiki/Q11304653) | spannender Film | Thriller |
| [Q580850](https://www.wikidata.org/wiki/Q580850) | Techno-Thriller | Thriller |
| [Q2484376](https://www.wikidata.org/wiki/Q2484376) | Thriller | Thriller |
| [Q67175872](https://www.wikidata.org/wiki/Q67175872) | Thrillerserie | Thriller |
| [Q491158](https://www.wikidata.org/wiki/Q491158) | Anti-Western | Western |
| [Q172980](https://www.wikidata.org/wiki/Q172980) | Western | Western |
| [Q23653](https://www.wikidata.org/wiki/Q23653) | Anthologieserie (Form, kein Genre) | Sonstiges |
| [Q883179](https://www.wikidata.org/wiki/Q883179) | Blaxploitation (Stroemung) | Sonstiges |
| [Q599558](https://www.wikidata.org/wiki/Q599558) | Erotikfilm | Sonstiges |
| [Q20442589](https://www.wikidata.org/wiki/Q20442589) | LGBT-Film (Thema) | Sonstiges |
| [Q25110269](https://www.wikidata.org/wiki/Q25110269) | Mischfilm | Sonstiges |
| [Q21401869](https://www.wikidata.org/wiki/Q21401869) | Rueckblenden-Film (Erzaehlform) | Sonstiges |
| [Q2973181](https://www.wikidata.org/wiki/Q2973181) | Spekulativer Spielfilm (Oberbegriff) | Sonstiges |
| [Q132803402](https://www.wikidata.org/wiki/Q132803402) | white savior film (Motiv) | Sonstiges |

## Wortregeln

| Teilwort | Familien |
|---|---|
| `action` | Action |
| `martial` | Action |
| `wuxia` | Action |
| `abenteuer` | Abenteuer |
| `adventure` | Abenteuer |
| `animation` | Animation |
| `animated` | Animation |
| `zeichentrick` | Animation |
| `anime` | Animation |
| `dokument` | Dokumentation |
| `documentary` | Dokumentation |
| `drama` | Drama |
| `kinder` | Familie |
| `children` | Familie |
| `famili` | Familie |
| `fantasy` | Fantasy |
| `übernatürlich` | Fantasy |
| `supernatural` | Fantasy |
| `histori` | Historie |
| `biograf` | Historie |
| `biograph` | Historie |
| `biopic` | Historie |
| `horror` | Horror |
| `zombie` | Horror |
| `vampir` | Horror |
| `splatter` | Horror |
| `slasher` | Horror |
| `gruselfilm` | Horror |
| `komödi` | Komödie |
| `comedy` | Komödie |
| `sitcom` | Komödie |
| `parodie` | Komödie |
| `parody` | Komödie |
| `satire` | Komödie |
| `krieg` | Krieg |
| `war film` | Krieg |
| `war drama` | Krieg |
| `war television` | Krieg |
| `krimi` | Krimi |
| `kriminal` | Krimi |
| `crime` | Krimi |
| `noir` | Krimi |
| `heist` | Krimi |
| `detektiv` | Krimi |
| `detective` | Krimi |
| `polizei` | Krimi |
| `police` | Krimi |
| `gangster` | Krimi |
| `musical` | Musik |
| `musik` | Musik |
| `music` | Musik |
| `mystery` | Mystery |
| `romant` | Romantik |
| `romance` | Romantik |
| `liebesfilm` | Romantik |
| `science-fiction` | Science-Fiction |
| `science fiction` | Science-Fiction |
| `sciencefiction` | Science-Fiction |
| `sci-fi` | Science-Fiction |
| `cyberpunk` | Science-Fiction |
| `dystop` | Science-Fiction |
| `space` | Science-Fiction |
| `weltraum` | Science-Fiction |
| `thriller` | Thriller |
| `western` | Western |

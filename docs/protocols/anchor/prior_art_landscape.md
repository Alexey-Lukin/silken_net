# Prior-Art Landscape — SilkenNet (novelty evidence + anti-capture scan)

> **Що це:** карта попереднього рівня техніки навколо SilkenNet. Під **defensive-publication** поставою
> ([`00_01 §8`](../../00_01_Vision_Mission_and_Roadmap.md)) її мета **подвійна**: (a) **доказ новизни** для наукової статті [⊕ 2026-12-22: без предмета — Статтю 1 не публікуємо, три інші статті знято з плану ([`00_02 §2`](../../00_02_Academic_Integration_and_IP.md)); лишається (b)]; (b)
> **анти-захоплення FTO-lite** — підтвердити, що жодна третя сторона вже не тримає блокуючого патенту на
> ту саму синергію, тож наше відкрите використання безпечне. **Це НЕ patentability-пошук перед поданням
> заявки** (ми не подаємо — [`00_01 §8`](../../00_01_Vision_Mission_and_Roadmap.md)).
> **Cross-ref:** [`defensive_disclosure.md`](defensive_disclosure.md) (що саме ми розкриваємо) ·
> [`00_01 §8`](../../00_01_Vision_Mission_and_Roadmap.md) (постава) ·
> [`00_02 §4.1`](../../00_02_Academic_Integration_and_IP.md) (TISC може прогнати ці запити).

---

## Метод сканування

Шукати **широко**, full-text, у патентних базах (PATENTSCOPE / Espacenet / Google Patents) + NPL
(Scholar / Lens.org). Proximity `NEARn`, wildcard `*`, кожен OR-набір у дужках.
**Дві цілі — дві оптики:**
- **Новизна для статті:** жодне одне джерело не поєднує нашу комбінацію + дві синергії → це й
  підкреслює стаття. Кожен компонент окремо очікувано має prior art — це нормально.
- **Анти-захоплення:** чи немає **чинного патенту третьої сторони** на саму синергію (EBFC-as-sensor /
  gyroid-as-EBFC-electrode), що міг би заблокувати мережу. Якщо є — оцінити freedom-to-operate.

---

> ⏳ **СТАТУС: query-set написано, пошуки ще НЕ прогнані.** Таблиці hit-логу порожні, а висновок нижче сформульований **умовно** («очікуваний результат… якщо нема чинного блокуючого патенту»). Це **план FTO-перевірки**, а не її результат — не цитувати як «новизну підтверджено». Прогін + hit-лог = residual у [`00_07`](../../00_07_Action_Plan_Tracker.md) UNI.3. ⚠️ **Присудом UNI.3 прогін РОЗЧЕПЛЕНО з публікацією:** він є freedom-to-operate (чи не наступаємо на чуже), а не передумовою disclosure — режими незалежні, і захисна публікація на прогін НЕ чекає. Ця клауза доти вимагала протилежного. ⊕ Підстави розчеплення (дім — тут, з 2026-09-30): (1) defensive publication новизни НЕ вимагає — їй потрібні публічність, дата й enabling-опис, і всі три вже є; (2) FTO машина не закриває в принципі — блокувати може лише чинний патент за прочитанням претензій, Scholar-папір не блокує нікого; (3) Query Set 1–5 використовують `NEARn` + CPC-поля — експертні режими Espacenet/PATENTSCOPE, не веб-пошук.
>
> ⚖️ **КОЛИ проганяти — ратифіковано founder 2026-11-08 за рекомендацією: не зараз.** Тригер — перша подія, у якій вузол ВИГОТОВЛЯЮТЬ або ВЖИВАЮТЬ поза лабораторією: польовий пілот на дереві чи замовлення серійної партії, що раніше; тоді — окреме котирування FTO в патентного повіреного, обраного для ™ ([`00_07`](../../00_07_Action_Plan_Tracker.md) UNI.15; він уже в нитці), TISC — опційно. **Підстава:** FTO судить чинні патенти проти того, що ми робимо, а сьогодні вузол не виготовляється й не стоїть у полі (System TRL 3), тож висновок, отриманий зараз, застаріє до того, як знадобиться; prior art розкриття від FTO не залежить. **Ціна:** якщо чинний чужий патент є, дізнаємось пізніше — але до виготовлення й до польового вжитку. **Найслабша ланка:** пошук і висновок тривають тижнями, тож запит іде, щойно пілот набуває дати, а не в день монтажу. Умова ноги «писати при знятті паузи листів» описувала паузу, а не потребу, і цим присудом знята. ⊕ **Канал уточнено того ж дня після «так»** (адверсарне ревʼю): повіреного для ™ ще не обрано (⚖️-нога [`00_07`](../../00_07_Action_Plan_Tracker.md) UNI.15), а кандидатів обирали за фахом у торговельних марках, тоді як FTO на винахід потребує фаху у винаходах — тож на тригері канал — патентний повірений із профілем винаходів (обраний для ™ — лише якщо має цей фах), TISC — опційно; «не зараз» і тригер від цього не змінились, уточнення повернуто founder-у.

> ⚠️ **2026-12-19 ([`00_07`](../../00_07_Action_Plan_Tracker.md) DOC-T.134):** предмет Query Set 1 зняв Б2 (тризонний анкер), Query Set 2 і 5 — П1 (EBFC) — [`01_03 §4`](../../01_03_Node_Rulings.md), Query Set 4 — ⚖️ 2026-10-04 (позначка ⚫ біля самого набору); живою лишається хіба LoRa-половина Query Set 3 без «bio-powered»; набір для вузла продукту ще не написано — нога `00_07` UNI.3. Тригер ⚖️ 2026-11-08 вище стоїть.

## Query Set 1 — Coaxial Gyroid Anchor (геометрія + матеріал)
> 🔴 **Матеріальну вісь РОЗШИРЕНО 2026-09-08, і підстава не косметична: до того запити звужувались до титану, тоді як bake-off (`01_02 §2.5`, [`HW.24`](../../00_07_Action_Plan_Tracker.md)) містить ТАНТАЛ, Nb/Zr-родину й золочені варіанти.** Блокуючий патент на ту саму гіроїд-синергію в танталі просто не витягнувся б — а порожній hit-лог прочитався б як «чисте поле», тобто як ДОКАЗ свободи дії. Файл застерігає про статус прогону («пошуки ще НЕ прогнані»), але не застерігав про ПОКРИТТЯ самого запиту, і саме друге тихіше. ⛔ Розширюючи матеріальну вісь тут, розшир її й у [`defensive_disclosure.md`](defensive_disclosure.md) — щит і розвідка мусять описувати ОДИН рід.


```
("gyroid" OR "TPMS" OR "triply periodic minimal surface") NEAR15 ("titanium" OR "Ti-6Al-4V" OR "Ti alloy" OR "tantalum" OR "niobium" OR "zirconium" OR "biocompatible metal" OR "porous metal") AND (implant* OR anchor* OR scaffold*)
```
```
("gyroid" OR "TPMS" OR lattice*) NEAR15 (tree* OR plant* OR wood* OR xylem OR trunk*) AND (sensor* OR monitor* OR implant* OR IoT)
```
**CPC:** A01G 7/00, A01G 29/00 (рослини); A61L 27/06 (Ti-імпланти); B33Y 70/80/00 (адитивне).

## Query Set 2 — EBFC mediator chemistry
```
("enzymatic biofuel cell" OR "enzymatic fuel cell" OR "biofuel cell") NEAR20 (tree* OR plant* OR xylem OR sap)
```
```
(("flavin adenine dinucleotide" NEAR5 "glucose dehydrogenase") OR "FAD-GDH") AND (osmium OR "redox polymer" OR "redox mediator")
```
```
(laccase OR "bilirubin oxidase") NEAR15 (ZIF OR "zeolitic imidazolate" OR MOF OR nanozyme*) AND ("oxygen reduction" OR ORR OR cathode*)
```
**CPC:** G01N 27/327 (enzyme-біосенсори); H01M 8/16 (biofuel cells); C12N 9/04 (оксидоредуктази).
> 🔎 **Відомий prior art** (літ-скан): Os-медіація FAD-GDH established (Degani-Heller 1987→; Os-PVI window
> +15…+489 mV, Zafar 2012; тюнінг обвіозний через Lever E_L 1990); laccase/ZIF-катоди опубліковані (Cu/Zn-ZIF,
> Cu-ZIF-67). → це **очікувано** і **підкреслює**, що наша новизна — у синергії (EBFC = одночасно
> живлення *і* сенсор — заявлено; як властивість знято 2026-10-25, [`01_03 §4`](../../01_03_Node_Rulings.md)), а не в хімії компонентів. Деталі — [`defensive_disclosure.md`](defensive_disclosure.md) §1.

## Query Set 3 — LoRa mesh + bio-powered forest monitoring
```
(LoRa OR LoRaWAN OR LPWAN) NEAR15 (forest* OR tree* OR vegetation) AND (monitor* OR sensor* OR IoT)
```
```
("self-powered" OR "energy harvest*" OR "biofuel cell") NEAR15 (sensor* OR node* OR wireless) AND (tree* OR plant* OR forest*)
```
```
("non-linear" OR nonlinear OR chaotic OR "strange attractor" OR "Lorenz" OR "dynamical system*") NEAR15 (sensor* OR monitor* OR diagnos*) AND (health OR status OR homeostasis OR anomaly)
```
```
("carbon credit*" OR "measurement, reporting and verification" OR "digital MRV" OR dMRV) AND (blockchain OR token* OR "distributed ledger") AND (forest* OR tree*)
```
> ⚠️ Не шукати голий "Lorenz attractor" (→0, хибне «чисте поле»); писати «measurement, reporting and
> verification» повністю (акронім MRV колізіонує).
**CPC:** G06Q 50/02 (agri-digital); H04W 84/18 (mesh); H02J 7/00, G16Y (harvesting/IoT).

## Query Set 4 — Self-healing coating + Query Set 5 — anti-biofouling zwitterionic membrane

> ⚫ Набір 4 лишається історією пошуку: self-healing покриття знято з протоколу ([`01_02 §3`](../../01_02_Ti_6Al_4V_Metallurgy_and_DMLS.md), ⚖️ 2026-10-04).
```
("self-healing" OR "self-repair*") NEAR15 (coating* OR microcapsule*) AND (titanium OR "Ti-6Al-4V" OR tantalum OR niobium OR "biocompatible metal")
```
```
(zwitterion* OR sulfobetaine OR SBMA OR PSBMA) NEAR15 (Nafion OR "proton exchange membrane" OR PEM)
```
**CPC:** C09D 5/08 (anti-corr); A61L 27/34 (anti-foul); C08J 5/22 / H01M 8/1067 (ion-exchange).

---

## Попередники вимірювача ходу стовбура

Вхід до набору для вузла продукту й до другого захисного розкриття ([`00_07`](../../00_07_Action_Plan_Tracker.md) UNI.3): сам вимір старий, і наш текст мусить це казати першим. Не патентний пошук і не повний перелік: рядки 1727 і 1918–1921 звірено з текстом сканів 2026-12-31, рядки 1905 і 1917 — лише за переказом Мак-Дугала 1921 року.

| Рік | Хто | Що зроблено | Джерело |
|---|---|---|---|
| 1727 | S. Hales | важіль на стеблі лози, кінець — латунний дріт 18 дюймів: зміна товщини на 0.01 дюйма (≈ 0.25 мм) рухала б його на ≈ 0.1 дюйма. Ні тепло, ні холод, ні «плач» лози його не рухали; дощ розпирав стебло щоразу, а висохло — вернулось. Сам Гейлз каже: вода входить крізь пори й розпирає стебло; наше прочитання — та сама завада, що мокра кора на сосні. Найраніша спроба, яку ми знайшли | *Vegetable Staticks*, дослід XXXIX, с. 120 — archive.org/details/mobot31753000812500 |
| 1905 | Friedrich | самописний сталевий обруч довкола стовбура на роликах; похибки від тепла не враховано | за MacDougal 1921 |
| 1917 | Mallock | стрічка з інвару довкола стовбура, оптичний відлік | за MacDougal 1921 |
| 1918–1921 | D. T. MacDougal | «дендрограф»: плаваюча рама довкола стовбура з металу з малим тепловим ходом (інвар), важіль до зачищеної кори (з вересня 1920 — через кварцовий стрижень), самописець зі збільшенням звичайно ×10, ще ×15 і ×22; одне дерево під безперервним записом із вересня 1919 | *Growth in Trees*, doi:10.5962/bhl.title.31294 — archive.org/details/growthintrees00macduoft |

---

## Лог на кожен hit

| № / DOI | Назва | Assignee | Які фічі розкриває | Чинний патент? (анти-захоплення) | Новизна нашої синергії vs цей hit |
|---|---|---|---|---|---|

> **Висновок-рамка:** очікуваний результат — компоненти мають prior art, але **синергія A (EBFC =
> одночасно живлення + `delta_t`-сенсор; заявлена, а як властивість знята 2026-10-25)** не вчиться ніким → новизна стоїть (новизна ⊥ істинність), і
> якщо нема чинного блокуючого патенту на синергію — наше відкрите використання вільне (анти-захоплення
> підтверджено). Будь-який near-hit на саму синергію → ескалювати на FTO-оцінку ([`00_01 §8`](../../00_01_Vision_Mission_and_Roadmap.md)).

# Carbon + Biodiversity Integrity-Standards — gap-analysis (SilkenNet)

> **Що це:** orientation-мапа integrity-стандартів вуглецевого й biodiversity-ринку — яким планкам мусить відповідати кредит і заява покупця про нього. Сьогодні вона **запаркована**: вуглець — лише гіпотеза платника ([`00_01 §1`](../../00_01_Vision_Mission_and_Roadmap.md)), роботи за нею немає.
> **Коли відкривати:** рецепти відродження BIZ.9 (buyer-side планки) і BIZ.23 (§4.1 · §4.5) — §🗄️ трекера, [`00_07`](../../00_07_Action_Plan_Tracker.md); пускач — перший вуглецевий платник (BIZ.27). ⚖️ Архів вуглецевої четвірки — founder 2026-12-15, делеговано ([`00_04 §8`](../../00_04_Nature_as_a_Service_Contracts.md)).
> **Concern-шар** (як [`procurement/`](../procurement/rfq_registry.md) / [`paper/`](../paper/self_review_checklist.md)) — **НЕ канон**: усе тут — робоча чернетка й вказівники на канон; правити факт у його домі ([`00_06 §2`](../../00_06_SSOT_Documentation_Standard.md)), не тут.
> **⏳ Станом на 2026-07-24.** Спирається на зовнішнє право/ринок, що рухається незалежно від нас — перед використанням звіряй актуальність; пізніша звірка окремого твердження несе власну дату.
> **⚠️ Не юридична / податкова / фінансова порада.** Робочий вхід у платну консультацію з фахівцем, не її заміна.
> **Дім стану:** [`00_07`](../../00_07_Action_Plan_Tracker.md) — BIZ.9 і BIZ.23 (обидва в §🗄️ з 2026-12-16).
> ⊕ **2026-12-24 — зрізано до живого:** зведення (§0, §6), позиціювання токена (§7) і перетини, що повторювали §2–§4 (§8), — надгробками; у «наш стан» токен SCC, знятий зрізом W1, замінено телеметрією вузла. Стандарти, дати й джерела не переписано й не перезвірено. Тіла — тег `pre-business-carbon-cut-2026-12-24`.

---

> ## ⚠️ СТАТУС ДОКУМЕНТА: ORIENTATION gap-analysis — НЕ юридична/фінансова/compliance-порада
>
> Призначення — orientation, не рішення. Стандарти рухаються поквартально (CCP-статуси, VCMI-версії, SBTi-фази, IAPB-recommendations, ISSB-consolidation) — перед реальним контрактом верифікуй на первинному джерелі + carbon/ESG-юрист.
>
> **Читати НАД:** [`carbon_registry_matrix`](carbon_registry_matrix.md) (metrology-gap-присуд + registry-matrix) — цей документ = **buyer-side integrity-шар ПОВЕРХ** registry-side registry-matrix. Registry-matrix відповідає «у який реєстр плагінитись»; тут — «яким integrity-планкам мусить відповідати кредит/претензія, щоб institutional-buyer МІГ його купити без репутаційного ризику». **Джерела-first:** [`R3_carbon_registries.md`](../research/R3_carbon_registries.md) · [`R4_biodiversity_credits.md`](../research/R4_biodiversity_credits.md).
>
> **Легенда впевненості:** 🟢 висока (офіц. стандарт-док / ≥2 незалежні джерела) · 🟡 середня (одне якісне джерело / trade-press) · 🔴 низька (paywall / суперечливо).
>
> **Наскрізний guardrail (не пом'якшую):** жоден integrity-стандарт нижче НЕ може бути задоволений сирою телеметрією вузла → визнаним кредитом. Усі вони оперують на **кредиті** (ICVCM/ISO) та **claim'і покупця** (VCMI/Oxford/SBTi). Трек на випадок відродження — бути **MRV-data / permanence-шаром, що живить ЧУЖИЙ кредит**, який цим планкам відповідає. Тому колонка «наш стан» усюди = «не задовольняє прямо; підсилює відповідність host-кредиту принципу X».

---

## 0. Bottom-line наперед

🗄️ Зведення повторювало розділи нижче — знято; тіло — тег `pre-business-carbon-cut-2026-12-24`.

---

## 1. Архітектура integrity-стеку (як планки складаються)

Institutional-покупець проходить кредит крізь **чотири незалежні шари**, будь-який червоний = deal-breaker:

```
SUPPLY-integrity     →  реєстр + методологія (registry-matrix: Verra/GS/Isometric …)
CREDIT-integrity     →  ICVCM CCP-label (§2.1) — «чи цей кредит high-integrity»
                        + rating-агенції BeZero/Sylvera/Calyx AAA-D (§2.5) — de-facto due-diligence
CLAIM-integrity      →  VCMI (§2.2) / Oxford (§2.3) / SBTi (§2.4) — «чи я МОЖУ це купити й що сказати»
VERIFICATION-backbone→  ISO 14064-3 / -2 (§3) — незалежна валідація/верифікація під усім
```

**Ключ для SilkenNet:** ми не входимо у ЖОДЕН із цих шарів як емітент кредиту. Ми входимо **під** SUPPLY-шаром — як dMRV-data-provider (§5), чиї дані VVB перевіряє за **ISO 14064-3**, а кредит потім набуває CCP-label. Наша enterprise-credibility = **акредитація нашої data-ролі**, не сертифікація нашого числа.

---

## 2. Carbon-integrity стандарти

### 2.1 ICVCM Core Carbon Principles (CCP) — планка №1 для кредиту (🟢)

10 принципів у 3 категоріях ([ICVCM](https://icvcm.org/core-carbon-principles/); [Assessment Framework PDF](https://icvcm.org/wp-content/uploads/2024/02/CCP-Section-2-V2-FINAL-6Feb24.pdf)):

| # | Принцип | Категорія | Дотик до SilkenNet |
|---|---|---|---|
| 1 | Effective governance | **Governance** | реєстр-рівень |
| 2 | Tracking | Governance | — (експорт у реєстр ARCH.5 — §🗄️) |
| 3 | Transparency | Governance | continuous telemetry = сильний transparency-актив |
| 4 | Robust independent 3rd-party validation & verification | Governance | ⚑ наш data-фід має пройти VVB (ISO 14064-3) |
| 5 | **Additionality** | **Emissions Impact** | host-проєкт, не ми; наш permanence ≠ additionality (REDD+-пастка → registry-matrix) |
| 6 | **Permanence** | Emissions Impact | per-tree телеметрія: втрату дерева видно як ТИШУ вузла із затримкою свіпу (тиша → повідомлення → польовий аудит), подію встановлює польовий аудит; реального часу немає — пʼєзо зрізано ⚖️ 2026-09-29 ([`02_01 §6`](../../02_01_Hardware_Architecture_and_BOM.md)) |
| 7 | **Robust quantification** of reductions/removals | Emissions Impact | 🔴 **metrology-gap живе ТУТ** — телеметрія вузла не квантифікує tCO₂e |
| 8 | **No double-counting** | Emissions Impact | ⚑ **прямий зчеп з UA-Article-6** (§3.3) |
| 9 | Sustainable development benefits & safeguards | **Sustainable Dev** | — (acoustic co-benefit знято разом із пʼєзо, §4.4) |
| 10 | Contribution toward net-zero transition | Sustainable Dev | наратив-рівень |

**Що робить кредит CCP-eligible/approved:** програма подає доказ відповідності всім 10 через Assessment Framework; ICVCM схвалює **Category of credits** (не окремий кредит), тоді програма ставить CCP-label. **Стан ринку:** програми, що покривають **~98% обсягу**, — CCP-Eligible; **30+ методологій** схвалено (nature/methane/removals); але лише **~10% реально виданих 2025 кредитів** несуть label ([CORSIA/Sylvera 2025](https://www.sylvera.com/blog/sylvera-state-of-carbon-credits-2025-market-shifts-from-volume-to-value)). **Чому критичний 2025-26:** rating-агенції + VCMI + procurement-політики де-факто зробили CCP мінімальним порогом; no-CCP-реєстри (Cercarbono/BioCarbon у registry-matrix) → institutional-дисконт/відмова.

> **Наш стан по P7 (несуче):** CCP-принцип 7 «Robust quantification» — саме той, який телеметрія вузла **не може задовольнити прямо**. Це не діра в нас, а точна локалізація: живити можна P6 (Permanence — через тишу вузла, без реального часу) + P3 (Transparency) host-кредиту, а P7 лишається за remote-sensing-методологією реєстру. Продавати власну облікову одиницю як P7-quantification без methodology-ID = unbacked-baseline-claim класу Verra-2023.

### 2.2 VCMI Claims Code of Practice — планка claim'у покупця (🟢)

VCMI (Voluntary Carbon Markets Integrity Initiative) регулює **що покупець МОЖЕ заявити**, купивши кредити ([VCMI v3.0, квіт-2025](https://vcmintegrity.org/wp-content/uploads/2025/04/VCMI-Claims-Code-of-Practice-April-2025-Version-3.0.pdf); [Sylvera explainer](https://www.sylvera.com/blog/vcmi-claims-code-of-practice-explainer)):

- **3 tiers** (частка remaining-емісій, покрита кредитами понад near-term reduction-target): **Silver** 10–50% · **Gold** 50–100% · **Platinum** 100%+. Trade-press: більшість компаній ідуть одразу на Platinum (branding-driven) ([Fastmarkets](https://www.fastmarkets.com/insights/vcmi-seeing-wide-support-for-claims-code-of-practice-most-companies-pursuing-platinum-status/)).
- **4-етапний процес:** foundational criteria → вибір claim → quality/use-thresholds → **third-party verification претензії**.
- ⚑ **Hard-gate (несуче):** **з 01.01.2026 VCMI вимагає retire CCP-approved АБО Article-6.4 кредитів.** Interim (до дати) — CORSIA-eligible або disclosed-due-diligence проти всіх 10 CCP.
- Паралельно — **Scope 3 Action Code of Practice** (value-chain-інтервенції).

> **Наш стан:** VCMI-компанія фізично не купить наш host-кредит, якщо він не CCP/Article-6.4. → **CCP-eligibility реєстру, під який ведемо пілот, — не опція, а вхідний квиток.** Ще один аргумент за Isometric/Verra/GS (CCP-eligible, registry-matrix §2) проти Cercarbono/BioCarbon.

### 2.3 Oxford Principles for Net-Zero Aligned Carbon Offsetting (revised 2024) — форма портфеля (🟢)

Академічна планка «як має виглядати credible net-zero offsetting» ([Oxford, лют-2024 PDF](https://www.smithschool.ox.ac.uk/sites/default/files/2024-02/Oxford-Principles-for-Net-Zero-Aligned-Carbon-Offsetting-revised-2024.pdf)). 4 принципи:

1. **Cut emissions first** + забезпеч environmental integrity використаних кредитів + регулярно ревізуй стратегію.
2. **Shift to carbon removal** offsetting (від avoidance до removals) до net-zero-дати.
3. **Shift to durable storage** (низький reversal-ризик) для residual-емісій.
4. **Support innovative & integrated** підходи (розвиток ринку).

> **Наш стан (двосічно):** P2/P3 (durable removals) — виклик для **живого лісу** (нижча durability за geologic storage), АЛЕ прямо валідує **death-path Puro biochar-CORC** (registry-matrix §2.2) як durable-removal. P1 «environmental integrity» + P4 «innovative approaches» — **де наш continuous-dMRV наратив лягає позитивно**: ми і є той «innovative integrated approach» до integrity-моніторингу.

### 2.4 SBTi Corporate Net-Zero Standard V2 — найжорсткіша чесність (🟢)

Планка **найбільших** enterprise-покупців (ті, хто має science-based target). Хронологія: draft-1 18.03.2025 → draft-2 06.11.2025 → **фінал 11.06.2026, чинний 01.02.2027** (V1/V2 паралельно до 31.01.2028) ([SBTi V2 PDF](https://files.sciencebasedtargets.org/production/files/Corporate-Net-Zero-Standard-version-2.pdf); [Quantis](https://quantis.com/insights/the-sbti-corporate-net-zero-standard-v2-what-the-final-version-changes-in-practice-for-companies/)).

- **Offsets заборонені для Scope 1-2 target-delivery.** Для Scope 3 — обмежене/умовне використання.
- **«Climate contributions» ≠ target-залік:** підтримують verified mitigation-outcomes, але **окремі** від дій, що виконують Scope 1/2/3 targets, і **не offset'ять/не нейтралізують** власні викиди ([SBTi deep-dive](https://sciencebasedtargets.org/blog/deep-dive-the-role-of-carbon-credits-in-sbti-corporate-net-zero-standard-v2)).
- Нейтралізація residual-емісій кредитами — лише **ПІСЛЯ** досягнення net-zero (mid-century) і переважно **removals durable**.

> **Наш стан (несуче для позиціювання):** SBTi-committed компанія купує наш клас forest-credit **як climate-contribution / beyond-value-chain**, НЕ як залік свого target. Це стеля, яку **не можна замовчувати** в pitch (інакше — accusation of greenwashing enablement). Але: climate-contribution-ринок реальний і зростає; чесний frame = «фінансуй verified forest-permanence як contribution поза своїм ланцюгом», не «обнуль свій slate нашим кредитом».

### 2.5 Rating-агенції — de-facto procurement-gate (🟢)

BeZero · Sylvera · Calyx Global конвергували на **8-точковій AAA-D шкалі** (Calyx приєднався січ-2025); з нішевого due-diligence-інструменту стали **near-standard кроком institutional-procurement** ([Sentinel Earth](https://www.sentinelearth.com/post/carbon-credit-rating-agencies); [Climate-Decode](https://climate-decode.com/insights/vcm-series/vcm-2026-era-of-integrity/who-rates-carbon-rating-agencies)). High-integrity-кредит коштує ~+300% до low-quality (registry-matrix/R3). Немає єдиного «high-quality»-визначення — кожна агенція має власну модель.

> **Наш стан:** continuous per-tree telemetry (втрата дерева — як тиша вузла, без реального часу) — саме той **новий доказовий сигнал**, який rating-агенції поки не мають від інших проєктів → потенційний rating-uplift host-кредиту (permanence-risk-компонент). Це **чесний диференціал**, який можна кількісно продати реєстру/девелоперу, не претендуючи на quantification.

---

## 3. ISO 14064 (verification-backbone) + Corresponding Adjustments

### 3.1 ISO 14064 — enterprise GHG-стандарт, під усім (🟢)

Серія ISO 14064 — глобальний backbone GHG-обліку/верифікації ([ISO 14064 огляд](https://en.wikipedia.org/wiki/ISO_14064); [ANSI на 14064-5](https://blog.ansi.org/iso-14064-5-verification-validation-ghg-statements/)):

| Частина | Рівень | Дотик до SilkenNet |
|---|---|---|
| **14064-1** | Org-рівень: інвентар Scope 1/2/3 емісій+removals | покупець-корпорація рахує СВІЙ slate тут |
| **14064-2** | **Project-рівень: baselines, monitoring, quantification** | ⭐ **сюди фізично лягає MRV-data host-проєкту** — наш data-фід живить P-2-моніторинг |
| **14064-3** | Validation/verification GHG-assertions | ⚑ **VVB перевіряє наш data-фід ТУТ** — та сама ISO, що згадана як умова Verra-vetted-DSP |
| **14064-5:2025** | **Remote verification techniques** (новий) | 🟢 **прямо релевантно dMRV** — ISO кодифікує дистанційну верифікацію = попутний вітер нашому continuous-моніторингу |

> **Наш стан:** ISO 14064-2/-3 — це стандарт, під який наш dMRV-data мусить бути **verifiable**, не «прийнятий на віру». 14064-5:2025 (remote V&V) — інституційне визнання, що continuous/remote-дані можуть бути верифіковані → структурний попутний вітер MRV-data-провайдеру. Enterprise-checklist прямо називає «accredited independent verifier following **ISO 14064-3**» як quality-benchmark ([Verra vetted-DSP context](https://www.ccarbon.info/news/verra-announces-vetted-data-service-providers-for-arr-methodology/)).

### 3.2 Corresponding Adjustments / CORSIA — enterprise-implications (🟢)

- **CA-механіка:** host-країна піднімає свій NDC-inventory на суму переданого outcome (уникнути double-count). Для **чисто voluntary claims CA формально НЕ вимагається** за поточним guidance — але це **contested** і найвищий-tier ринку дрейфує до бажання CA-backed (R3 §3.1).
- **CORSIA (авіація, compliance):** вимагає **CA + Letter of Authorization** для 2021+ vintage. Станом на лют-2026 — лише **7 країн видали LoA** ([Sylvera 2025](https://www.sylvera.com/blog/corsia-carbon-credit-supply-demand-airlines-compliance); [Carbon-Direct на LoA](https://www.carbon-direct.com/insights/carbon-credits-and-letters-of-authorization-cutting-through-the-confusion)). ~46% виданих 2025 кредитів — з CORSIA-eligible методологій.
- **Enterprise-сигнал:** покупці дедалі частіше платять премію за credits, що витримують scrutiny; CA-статус — один із факторів найвищого tier.

### 3.3 UA-специфіка (founder-scope — несуче) 🟢/🔴

- **NDC покриває 100% LULUCF** → forest-removal = prima-facie double-count проти власного NDC (R3 §3.3). **Це прямо активує CCP-принцип 8 «No double-counting»** — CCP-label фізично вимагає розв'язати це.
- **UA прийняла Article-6-pilot 18.06.2026** (authorization/issuance/transfer + нацреєстр; **forestry — пріоритетний сектор**). 🔴 **Невідомо, чи вимагатиме authorization і для чисто voluntary (не-Стаття-6) кредитів** — Carbon Pulse за paywall.
- **Host-country authorization creep** (прецедент Zimbabwe 2023) → приймаючі країни дедалі трактують ВЕСЬ carbon-export як такий, що потребує держ-sign-off.

> **Зчеп integrity × UA:** ланцюг = **CCP P8 (no double-count) → вимагає розв'язаного UA-NDC-overlap → залежить від UA-Article-6-authorization-режиму (невідомий) → без нього CCP-label (а отже й VCMI-claim) під питанням.** Тому U1 (authorization для voluntary?) — не «UA-адмін-дрібниця», а **вузол, що блокує весь carbon-integrity-стек для UA-лісу**. Відповідь — за прямим запитом Міндовкілля/нац-focal-point, НЕ web (registry-matrix §3.3, U1), і ставить це питання оператор проєкту, не ми; наше там одне — про постачальника даних ([`mindovkillia_article6_request`](../outreach/mindovkillia_article6_request.md) §3). ⛔ Рамку «найдешевша дія з найбільшим de-risk» і «передумова» для запиту відкликано ⚖️ founder 2026-08-29 (аналіз CCP P8 × UA-NDC — не предмет того присуду), а сам запит **відкладено** тим самим присудом — з тригером, який тепер стоїть після відродження BIZ.9 (прочитання машини — 📌 рядка §🗄️ BIZ.9); підстави — там само, §0.

---

## 4. Biodiversity-integrity стандарти (nascent) + biodiversity-монетизація стрім

> biodiversity-монетизація — **стрім ПОВЕРХ carbon**, не заміна: [`00_07`](../../00_07_Action_Plan_Tracker.md) BIZ.23, у §🗄️ за ⚖️ 2026-12-15 (відродження з першим вуглецевим платником, BIZ.27; монетизувати — лише з носієм fauna-виміру, HW.52). Integrity-каркас тут на ~15 років молодший за carbon — «carbon market ~2008» (R4).

### 4.1 IAPB Framework — планка №1 biodiversity (🟢)

International Advisory Panel on Biodiversity Credits (засн. Франція+UK 2023) запустив **Framework на COP16 (Калі, 28.10.2024)** ([IAPB](https://www.iapbiocredits.org/framework); [Igarapé](https://igarape.org.br/en/iapb-launches-biodiversity-credit-markets-framework-at-cop16/)):

- **21 принцип у 3 категоріях:** (1) **verified outcomes for nature**, (2) **equity & justice for people**, (3) **good governance for markets**.
- **Core-вимоги:** незалежна third-party верифікація · transparency (design+implementation) · inclusive social equity (IPLC-участь і benefit).
- 🔴 **НЕСУЧЕ для монетизації:** **IAPB explicitly НЕ підтримує міжнародний biodiversity-offsetting — «compensation must be local-to-local and like-for-like».**
- ⊕ **Звірено 2026-11-04, після COP17:** сторінка Framework досі каже «IAPB does not support international biodiversity offsetting approaches: compensation must be local-to-local and like-for-like» ([IAPB Framework](https://www.iapbiocredits.org/FRAMEWORK/framework)). На COP17 IAPB винесла на публічну консультацію проєкти «Standards for High Integrity Nature Markets & Nature Credits» — консультація закривається **2027-01-08** ([IAPB Standards](https://www.iapbiocredits.org/FRAMEWORK/standards)); до того це проєкт, не чинна планка. ⚠️ **Це позиція консультативної панелі, не норма ринку:** BCA допускає compensatory claims із запобіжниками — «transparency of impacts, adherence to the mitigation hierarchy, and demonstration of equivalence» (Discussion Paper 2 of 5, жовт-2026, [BCA PDF](https://www.biodiversitycreditalliance.org/wp-content/uploads/2026/10/How-Can-Greenwashing-Be-Avoided.pdf)), а BioCarbon Biodiversity Standard v5.0 (07.09.2026) прямо допускає «biodiversity offsetting or compensation for biodiversity loss» за дотримання законодавства (§4.5).

> **Що це означає для biodiversity-стріму (пряма відповідь):** biodiversity-кредит **структурно не може продаватись як міжнародний offset** (на відміну від tCO₂e). Монетизація = **stewardship/contribution-модель** («фінансуй verified local biodiversity-uplift»), не «обнуль свій biodiversity-слід нашим кредитом за кордоном». Це **той самий honesty-клас**, що carbon-SBTi-стеля (§2.4): продаємо внесок, не залік. Для UA це також означає, що biodiversity-кредит НЕ несе Article-6-CA-навантаження (CA — carbon-механізм) — але несе IAPB local-to-local-обмеження натомість. ⊕ 2026-11-04: «структурно не може» правдиве в рамці IAPB і реєстрів, що на неї стали (§4.5); ринок загалом offset не забороняє (BCA, BioCarbon — вище), тож stewardship — наш ВИБІР рівня integrity, а не єдина можлива модель.

### 4.2 BCA High-Level Principles — індустрійний консенсус (🟢)

Biodiversity Credit Alliance + WEF + IAPB спільна робоча група; **High-Level Principles оновлено трав-2025** ([BCA PDF](https://www.biodiversitycreditalliance.org/wp-content/uploads/2025/05/377455_High_Level_Principles_to_Guide_the_Biodiversity_Credit_Market_En_v7_May-2025.pdf); [WEF](https://www.weforum.org/publications/high-level-principles-to-guide-the-biodiversity-credit-market/)):

- **Визначення biodiversity-credit:** «certificate that represents a **measured and evidence-based unit of positive biodiversity outcome that is durable and additional** to what would otherwise have occurred».
- **High-integrity = verified outcomes for Nature + equity/fairness for people + good governance for markets** (дзеркалить IAPB).
- **Stacking (carbon+biodiversity на одній ділянці):** BCA — «Yes, **if additionality criteria met**» (форвардна guidance, ще не фінальний протокол; R4 §3). ⚠️ Атрибуція (звірено 2026-11-04): це відповідь із [FAQ BCA](https://www.biodiversitycreditalliance.org/faqs/) — сторінка «Updated as of 22 May, 2024», рівень впевненості «Low», — а не з High-Level Principles 2025.

### 4.3 TNFD — demand-side тиск, не crediting-механізм (🟢)

TNFD = **disclosure-стандарт** (як carbon-reporting), не приймає MRV напряму — створює **попит-side тиск**: 733+ орг / 56 країн / $17.7T AUM під управлінням зобов'язались звітувати (лист-2025). MoU з IFRS Foundation (лист-2025) → консолідація під **ISSB**; ISSB Exposure Draft (nature-disclosure) — до **COP17** (R4 §2).

### 4.4 Наш стан у biodiversity-integrity (🟢, чесно)

| Вимога стандарту | Наш стан | Розрив |
|---|---|---|
| Measured/evidence-based **outcome** (BCA) | — акустичного каналу на вузлі немає (пʼєзо зрізано ⚖️ 2026-09-29) | 🔴 приладу під biodiversity-outcome немає зовсім; ринкове застереження лишається: acoustic-only structurally incomplete (PAM = лише вокалізуючі таксони, Bell & Malerba 2025) |
| **Species-level** (Cercarbono/Savimbo ISBM — єдиний живий acoustic-реєстр) | — (акустики на вузлі немає) | 🔴 ISBM вимагає **56 indicator species**, не родову «є фауна»; нести сюди нам нічого |
| **Незалежна 3rd-party верифікація** (IAPB/BCA core) | on-chain anchor + telemetry | ⚑ найслабше місце ВСЬОГО ринку (Royal Society серп-2025: топ-11 постачальників 2/3, найгірше — саме verification-незалежність) |
| **IPLC equity + local governance** | — | 🔴 UA-ліс 73% державний → governance через держлісгосп, не IPLC-схема (структурно інший) |
| **Local-to-local, like-for-like** (IAPB) | — | ⚑ визначає монетизацію-модель = stewardship, не міжнародний offset |

> **⚠️ Fauna-класу як виміру в нас більше немає — несуче, не пом'якшувати:** пʼєзо з Солдата зрізано ⚖️ 2026-09-29 ([`02_01 §6`](../../02_01_Hardware_Architecture_and_BOM.md)), TinyML на Солдаті паркується, тож integrity-заяви, що спирались на fauna як доказ біорізноманіття, знято. Звук — властивість ділянки, а не дерева; якщо колись знадобиться, його чесний носій — прилад Королеви ([`00_07`](../../00_07_Action_Plan_Tracker.md) HW.52 — далека опція, не план), і тоді застереження про польову валідність моделі (навчена на ESC-50-проксі, не на польових даних) повертається разом із ним.

### 4.5 Хто приймає stewardship/contribution-модель (звірено 2026-11-04, BIZ.23)

| Реєстр / стандарт | Рамка claim (дослівно) | Статус | Джерело |
|---|---|---|---|
| **Verra Nature Framework** (SD VISta) | «Nature Credits represent positive investments in nature and may not be used for offsetting» | чинний з 29.10.2024; анонс 20.11.2025 — відкрити сертифікацію всім проєктам з 01.01.2026 (саме відкриття анонсом не доведено) | [Verra](https://verra.org/methodologies/nature-framework/) · [анонс](https://verra.org/verra-to-open-nature-framework-certification-process-widely/) |
| **Plan Vivo — PV Nature** | «contributions to nature-positive outcomes, not compensation for biodiversity damage elsewhere» | позиційна заява про stacking, «Published: 05/06/2026» (формат дати на сторінці неоднозначний) | [Plan Vivo](https://www.planvivo.org/news-insights/position-statement-on-stacking-biodiversity-and-carbon-credits) |
| **BioCarbon Biodiversity Standard v5.0** — контрприклад | допускає «biodiversity offsetting or compensation for biodiversity loss, provided that all applicable legal requirements are strictly complied with» | 07.09.2026 | [BioCarbon PDF](https://biocarbonstandard.com/wp-content/uploads/BCR_Biodiversity-Standard.pdf) |

> **Відповідь на питання BIZ.23:** stewardship-модель приймають Verra Nature Framework і Plan Vivo, і обидва прямо відмовляють кредитові в offset-ролі; ринок загалом не одностайний (BioCarbon, BCA — §4.1). Позицію CBD щодо credits ⊥ offsets цей скан не встановив: остаточного тексту рішень COP17 у звірці не знайдено (сторінка рішень cbd.int тексту не віддала), а пресреліз закриття стосується підсумків загалом. Акустичну половину скану (хто приймає акустичний доказ) свідомо не робили — вона чекає носія ділянки (§4.4) [⊕ 2026-12-16: і першого вуглецевого платника — рецепт відродження BIZ.23 §🗄️, п. (4)].

> **Biodiversity bottom-line:** **входу ЗАРАЗ немає** — co-benefit evidence трималось на акустиці вузла, а її знято; окремого SKU теж немає. Cercarbono/Savimbo ISBM — на радар лише як ринковий факт. COP17 (Єреван, 19–30 жовт-2026) = точка переоцінки ринку (ISSB ED + biodiversity credits «from concept to central pillar»). ⊕ 2026-11-04: COP17 відбулась і закрилась 31.10.2026 ([пресреліз CBD](https://www.cbd.int/doc/press/2026/pr-2026-10-31-cop17-en.pdf)); переоцінка — §4.1 (IAPB без змін, проєкти стандартів на консультації — дата там же) і §4.5. Прогноз «from concept to central pillar» — із датованого знімка R4, не з підсумків COP17.

---

## 5. dMRV-стандарти — де наш MRV-data-provider трек лягає (🟢/🟡)

**Emerging enterprise-стандарти для digital/sensor-MRV — і тут з'явилися РЕАЛЬНІ двері для нашої ролі** (на відміну від «стати реєстром»):

| Стандарт / механізм | Що це | Дотик до SilkenNet |
|---|---|---|
| **GCC «Procedure for Approval of DMRV Solution Providers»** | Перша формальна процедура **пре-акредитації sensor/data-провайдерів**, інтегрованих у registry-workflow ([GCC dMRV Hub](https://globalcarboncouncil.com/gcc-digital-mrv-hub/)) | ⭐ **найпряміша акредитаційна двері для нашого класу** — «trusted sensor provider», а не quantification-джерело |
| **Verra vetted-DSP** (Sylvera/Kanop/Chloris) | Vetting, що DSP-підхід відповідає VM0047 SI-benchmark; НЕ гарантує прийняття для конкретного проєкту, дані все одно йдуть через VVB (ISO 14064-3) ([Verra](https://verra.org/verra-announces-vetted-data-service-providers-for-arr-methodology/)) | ⚑ структурний шаблон нашого треку — АЛЕ наявні DSP = **remote-sensing**; ми — **ground-truth continuous**, комплемент, не drop-in (registry-matrix §1.3A) |
| **Isometric «science-first» MRV** | 300+ Science Network рецензує протоколи; **Certify** = continuous data-submission engine, ~1-міс цикл, buyer-pays, Isometric-appointed VVB ([Climate-Decode](https://climate-decode.com/insights/vcm-series/vcm-2026-era-of-integrity/isometric-science-first-removals-registry)) | найкращий philosophical-fit для continuous-dMRV (registry-matrix §2.1) |
| **World Bank Carbon Markets Infrastructure WG** (technical note, 2024-25) | Міжнародна dMRV-governance-робота ([SustainCERT](https://www.sustain-cert.com/news/driving-scalable-climate-action-sustaincert-helps-shape-the-world-bank-s-guidance-on-digital-mrv)) | стандартизаційний вектор — моніторити |
| **GHG Protocol Land Sector & Removals Standard** (фінал v1.0 30.01.2026, чинний 01.01.2027) | Перший GHGP-стандарт для land/removals-обліку на **корпоративному рівні** ([GHGP LSR PDF](https://ghgprotocol.org/sites/default/files/2026-06/Land-Sector-and-Removals-Guidance-v1.0.pdf)) | ⚑ визначить, як **enterprise-покупець** обліковує land-removals у власному inventory (ISO 14064-1-суміжно) → формує попит на verifiable land-MRV-дані |
| **ISO 14064-5:2025** (remote V&V) | Кодифікує дистанційну верифікацію | §3.1 — попутний вітер |

> **Наш стан (несуче, позитивне):** на відміну від carbon-quantification (де metrology-gap закритий), **dMRV-provider-акредитація — це двері, які реально відчиняються** (GCC-procedure, Verra-vetting, Isometric-Certify). Тут безперервна телеметрія вузлів на конкретних деревах — **диференційований актив**, не претензія (permanence — лише через тишу вузла, без реального часу). Експорту в реєстр у коді немає (registry-matrix §1.3). **Гейт — не код, а BIZ.9-методолог + institutional buyer + проходження vetting-процедури конкретного реєстру.**

---

## 6. Master gap-analysis (стандарт × вимога × наш metrology-gap-стан × дія)

🗄️ Таблиця зводила «наш стан» із §2–§5 — знято; тіло — тег `pre-business-carbon-cut-2026-12-24`.

---

## 7. Позиціювання: SCC=Condition + MRV-service — чесно й enterprise-attractive

🗄️ Токен SCC знято (присуд фасаду 2026-12-01, [`00_01 §1`](../../00_01_Vision_Mission_and_Roadmap.md); ⚖️ «П4 — W1», [`01_03 §4`](../../01_03_Node_Rulings.md)), а D-MRV-моніторинг за плату знято тим самим присудом ([`00_01 §5`](../../00_01_Vision_Mission_and_Roadmap.md)); тіло — тег `pre-business-carbon-cut-2026-12-24`. Трек на випадок відродження — [`carbon_registry_matrix`](carbon_registry_matrix.md) §1.3.

---

## 8. Явні перетини (founder scope-refinement) — integrity-стандарти × нові items

🗄️ Перетини повторювали §2–§4 — знято; тіло — тег `pre-business-carbon-cut-2026-12-24`.

### 8.1 CCP/VCMI (carbon-integrity) × biodiversity-стрім

Живе те, чого немає вище: **CCP не сертифікує biodiversity** (carbon-only-стандарт) — biodiversity-стрім потребує ОКРЕМОГО каркасу (IAPB/BCA §4), не CCP; а CCP-принцип 9 «Sustainable development benefits & safeguards» дає biodiversity увійти в carbon-integrity-frame як co-benefit ДО окремого biodiversity-кредиту — це ринковий факт, а не наша пропозиція: приладу під нього немає (§4.4).

### 8.2 BCA/IAPB (biodiversity-integrity) × biodiversity-монетизація

→ §4.1 і рецепт відродження BIZ.23 (§🗄️ трекера, [`00_07`](../../00_07_Action_Plan_Tracker.md)).

### 8.3 CCP/VCMI (carbon-integrity) × UA-Article-6-authorization

→ §3.3; biodiversity-кредит Article-6-CA-навантаження НЕ несе — §4.1.

---

## 9. Ключові невідомі (доповнюють registry-matrix §7)

| # | Невідоме | Впевненість | Хто закриває |
|---|---|---|---|
| E1 | Чи прийме конкретний реєстр наш ground-sensor як **vetted dMRV-DSP-канал** (не quantification) | 🔴 (не питали реєстр) | 👤 запит Verra Forest Carbon Tech WG / Isometric / GCC dMRV-procedure |
| E2 | UA-Article-6: authorization для voluntary? (= registry-matrix U1, тепер зчеплено з CCP-P8) | 🔴 | ⚖️ нац-focal-point (не web) |
| E3 | Точний SBTi-V2-режим для land-based contributions post-01.02.2027 | 🟡 | моніторити SBTi-guidance-хвилю |
| E4 | Species-level biodiversity-вимір для ISBM/BCA-grade — предмета ЗАРАЗ немає: акустику вузла знято (§4.4) | — | прилад ділянки ([`00_07`](../../00_07_Action_Plan_Tracker.md) HW.52) — далека опція, не план |
| E5 | Як GHGP-LSR-Standard (чинний 01.01.2027) змінить enterprise-попит на land-MRV-дані | 🟡 | моніторити implementation-guidance |

> **Дисклеймер:** integrity-стандарти рухаються поквартально (CCP-статуси, VCMI-версії, SBTi-фази 2027-28, IAPB-recommendations, ISSB-consolidation до COP17). Числа/дати тут — orientation, не committed-дані для контракту. Перед рішенням — первинне джерело + carbon/ESG-юрист.

---

## Джерела (за секціями, з датами)

**ICVCM CCP:** [Core Carbon Principles (icvcm.org)](https://icvcm.org/core-carbon-principles/) · [CCP Assessment Framework Section 2 v2, лют-2024 PDF](https://icvcm.org/wp-content/uploads/2024/02/CCP-Section-2-V2-FINAL-6Feb24.pdf) · [Senken corporate-buyer guide](https://www.senken.io/academy/icvcm-integrity-council-for-the-voluntary-carbon-market) · [VCM.fyi CCP-tracker](https://vcm.fyi/icvcm-ccp-tracker) · [MSCI first CCP-qualifying projects](https://www.msci.com/research-and-insights/blog-post/the-first-core-carbon-principles-qualifying-projects-the-vcm-steps-on-the-gas)

**VCMI:** [Claims Code of Practice v3.0, квіт-2025 PDF](https://vcmintegrity.org/wp-content/uploads/2025/04/VCMI-Claims-Code-of-Practice-April-2025-Version-3.0.pdf) · [Sylvera explainer](https://www.sylvera.com/blog/vcmi-claims-code-of-practice-explainer) · [Fastmarkets — Platinum-adoption](https://www.fastmarkets.com/insights/vcmi-seeing-wide-support-for-claims-code-of-practice-most-companies-pursuing-platinum-status/) · [Norton Rose Fulbright](https://www.nortonrosefulbright.com/en/knowledge/publications/a3ee21be/vcmi-claims-code-of-practice)

**Oxford Principles:** [Revised 2024 PDF (Smith School)](https://www.smithschool.ox.ac.uk/sites/default/files/2024-02/Oxford-Principles-for-Net-Zero-Aligned-Carbon-Offsetting-revised-2024.pdf) · [Net Zero Climate огляд](https://netzeroclimate.org/publications/oxford-principles-for-net-zero-aligned-carbon-offsetting-revised-2024/) · [IOP revised principles paper](https://iopscience.iop.org/article/10.1088/1748-9326/adf23d)

**SBTi CNZS V2:** [Final V2 PDF, черв-2026](https://files.sciencebasedtargets.org/production/files/Corporate-Net-Zero-Standard-version-2.pdf) · [SBTi deep-dive: role of carbon credits](https://sciencebasedtargets.org/blog/deep-dive-the-role-of-carbon-credits-in-sbti-corporate-net-zero-standard-v2) · [Quantis — final version in practice](https://quantis.com/insights/the-sbti-corporate-net-zero-standard-v2-what-the-final-version-changes-in-practice-for-companies/) · [goodcarbon — V2 now final](https://resources.goodcarbon.earth/blog/update-sbti-corporate-net-zero-standard-version-2.0-is-now-final)

**ISO 14064:** [ISO 14064 (Wikipedia огляд)](https://en.wikipedia.org/wiki/ISO_14064) · [ANSI на 14064-5 V&V](https://blog.ansi.org/iso-14064-5-verification-validation-ghg-statements/) · [SGS 14064-1](https://www.sgs.com/en-us/services/iso-14064-1-verification-quantify-and-report-greenhouse-gas-ghg-emissions-and-removals) · [Asuene enterprise-guide](https://asuene.com/us/blog/understanding-iso-14064-the-global-standard-for-greenhouse-gas-accounting)

**Corresponding Adjustments / CORSIA:** [Sylvera State of Carbon Credits 2025](https://www.sylvera.com/blog/sylvera-state-of-carbon-credits-2025-market-shifts-from-volume-to-value) · [Sylvera CORSIA supply/demand](https://www.sylvera.com/blog/corsia-carbon-credit-supply-demand-airlines-compliance) · [Carbon-Direct — Letters of Authorization](https://www.carbon-direct.com/insights/carbon-credits-and-letters-of-authorization-cutting-through-the-confusion) · [Verra Art-6/CORSIA label guidance](https://carbonherald.com/verra-updates-article-6-and-corsia-label-guidance-releases-new-tool-for-credit-buyers/)

**Rating-агенції:** [Sentinel Earth — BeZero/Sylvera/Calyx](https://www.sentinelearth.com/post/carbon-credit-rating-agencies) · [Climate-Decode — who rates the raters](https://climate-decode.com/insights/vcm-series/vcm-2026-era-of-integrity/who-rates-carbon-rating-agencies) · [Carbon Pulse — ratings drive sales PDF](https://carbon-pulse.com/wp-content/uploads/2025/08/Winning-the-Carbon-Credit-Market_-How-Project-Ratings-Drive-Sales.pdf)

**IAPB / BCA (biodiversity-integrity):** [IAPB Framework](https://www.iapbiocredits.org/framework) · [Igarapé — IAPB launch COP16](https://igarape.org.br/en/iapb-launches-biodiversity-credit-markets-framework-at-cop16/) · [BCA High-Level Principles v7, трав-2025 PDF](https://www.biodiversitycreditalliance.org/wp-content/uploads/2025/05/377455_High_Level_Principles_to_Guide_the_Biodiversity_Credit_Market_En_v7_May-2025.pdf) · [WEF High-Level Principles](https://www.weforum.org/publications/high-level-principles-to-guide-the-biodiversity-credit-market/) · [Royal Society — high-integrity biodiversity credits, серп-2025](https://royalsocietypublishing.org/rspb/article/292/2053/20250990/234518/Towards-high-integrity-biodiversity-credits)

**TNFD/ISSB:** [TNFD](https://tnfd.global/) · [IFRS — ISSB welcomes TNFD support, лист-2025](https://www.ifrs.org/news-and-events/news/2025/11/issb-welcomes-tnfd-support-nature-related-disclosure/)

**dMRV-стандарти:** [GCC Digital MRV Hub](https://globalcarboncouncil.com/gcc-digital-mrv-hub/) · [Verra vetted DSP ARR](https://verra.org/verra-announces-vetted-data-service-providers-for-arr-methodology/) · [ccarbon — vetted DSP + ISO 14064-3](https://www.ccarbon.info/news/verra-announces-vetted-data-service-providers-for-arr-methodology/) · [Isometric science-first (Climate-Decode)](https://climate-decode.com/insights/vcm-series/vcm-2026-era-of-integrity/isometric-science-first-removals-registry) · [SustainCERT — World Bank dMRV guidance](https://www.sustain-cert.com/news/driving-scalable-climate-action-sustaincert-helps-shape-the-world-bank-s-guidance-on-digital-mrv) · [GHG Protocol Land Sector & Removals Standard v1.0 PDF](https://ghgprotocol.org/sites/default/files/2026-06/Land-Sector-and-Removals-Guidance-v1.0.pdf) · [GHGP LSR — what you need to know](https://ghgprotocol.org/blog/land-sector-and-removals-standard-what-you-need-know)

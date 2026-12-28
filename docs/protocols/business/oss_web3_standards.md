# Web3/Token + Open-Source Enterprise Best-Practices — Gap-Analysis

> **Що це:** практики, за якими судять відкритий проєкт, — ліцензія в кожному файлі (SPDX/REUSE), перелік складників (SBOM) і CRA, скан ліцензій, OpenSSF, підпис внеску (DCO), заробіток поверх AGPL: що з цього в нас стоїть, чого не робимо й чому. Перша половина огляду була про запуск токена; токена немає, і її розділи лишились адресами.
> **Concern-шар** (як [`procurement/`](../procurement/rfq_registry.md) / [`paper/`](../paper/self_review_checklist.md)) — **НЕ канон**: усе тут — робоча чернетка й вказівники на канон; правити факт у його домі ([`00_06 §2`](../../00_06_SSOT_Documentation_Standard.md)), не тут.
> **⏳ Станом на 2026-07-24.** Спирається на зовнішнє право/ринок, що рухається незалежно від нас — перед використанням звіряй актуальність. Блоги в посиланнях — web-огляд 2025–26, орієнтир, а не підстава.
> **⚠️ Не юридична / податкова / фінансова порада.** Робочий вхід у платну консультацію з фахівцем, не її заміна.
> **Дім стану:** [`00_07`](../../00_07_Action_Plan_Tracker.md) — BIZ.24 (SBOM/CRA), UNI.16 (питання юристу про ліцензії); політика DCO — [`00_01 §8`](../../00_01_Vision_Mission_and_Roadmap.md) (UNI.20 — §🗄️).
> 🗄️ **Знято** (⚖️ «П4 — W4» і «П4 — W1», [`01_03 §4`](../../01_03_Node_Rulings.md)): DAO і токен голосу SFC, мінт SCC, гаманець і контракти токена. Тіла розділів — тег `pre-legal-securities-cut-2026-12-24`.

**Вхідні артефакти:** [`R5_trademark_ip`](../research/R5_trademark_ip.md) (AGPL, CLA ⊥ DCO; далі — R5 §X) · [`eu_market_entry`](../legal/eu_market_entry.md) (CRA — первинка) · [`securities_review`](../legal/securities_review.md) Блоки 4–5 (питання юристу)

**Легенда:** ✅ стоїть · 🟢 робимо зараз · 🟡 за тригером · ⚪ не цілимо

---

## 0. Головна теза

Практики 2025–26 сходяться на **«substance over form + verifiable transparency»**: вірять не заяві, а тому, що можна перевірити. У нас перевірне вже стоїть — ліцензійні теги під гейтом, агрегований SBOM, підпис походження на вхідних PR, публічні бейджі, — і від токена воно не залежить. Решта чекає тригера (вихід на ринок ЄС, §3.2) або юриста (§4, §5).

---

## 1. Token-launch legal best-practices

🗄️ ⚖️ «П4 — W1» (founder 2026-12-04, [`01_03 §4`](../../01_03_Node_Rulings.md)) — предмет знято: токена немає, запуску не буде. Тіло — тег.

### 1.1 Securities-safe token-design (US, 2025-26) — 🔴 ПРЯМО ПРО BIZ.22

🗄️ Що сталося з кожною рисою, яку ці патерни просили прибрати, — [`securities_review`](../legal/securities_review.md), F1–F15; BIZ.22 — в архіві. Живе одне правило, і воно про тексти: **без інвестиційної мови в публічних доках і комунікаціях** — сторінок документації це теж стосується. Частину носить HARD-гейт `scripts/offering_lexicon_check.rb`: README, значення локалей, код застосунку. Сторінок `docs/` він не читає.

### 1.2 MiCA whitepaper (Art. 6) — 🟡 token-launch-gate

🗄️ Whitepaper потрібен для публічної пропозиції токена в ЄС — без токена предмета немає.

### 1.3 Pre-launch instruments (SAFT vs SAFE+token-warrant) — 🟡

🗄️ Інструменти передпродажу токена — без предмета.

### 1.4 TGE-governance best-practices — 🟡

🗄️ Lockup, vesting, Token Transparency Framework — без предмета. Аудит контракту якоря перед mainnet — окрема робота, [`05_04 §11`](../../05_04_Ethereum_L1_State_Anchor.md).

---

## 2. Foundation-governance best-practices — 🟡/⚪

🗄️ ⚖️ «П4 — W4» і «П4 — W1» ([`01_03 §4`](../../01_03_Node_Rulings.md)) — предмет знято: фонд мав би тримати токен і DAO. Хто чим володіє й хто підписує договори — [`00_01 §8`](../../00_01_Vision_Mission_and_Roadmap.md) і [`entity_structure`](../legal/entity_structure.md).

---

## 3. Open-source-compliance enterprise — 🟢 (наша найдешевша credibility-зона)

### 3.1 SPDX per-file headers + REUSE — 🟢, прив'язка UNI.3 (DOC-T.47 ✅ закрито)

- **REUSE spec (FSFE)** — стандарт машиночитаного ліцензування: SPDX-заголовок у кожному файлі + `LICENSES/` + `reuse lint`; з ним сканери ліцензій читають репозиторій без здогадок ([reuse.software/comparison](https://reuse.software/comparison/), [SPDX tools](https://spdx.dev/tools/open-source-tools/), 2025).
- ✅ **Стоїть з 2026-07:** per-file SPDX по source-дереву; двигун — `scripts/spdx_headers.rb`, його `--check` — **HARD-гейт** ([`00_06 §3`](../../00_06_SSOT_Documentation_Standard.md)). Скоуп, стелі й причина кожного виключення — шапка скрипта (дім, бо не розходиться з кодом). `reuse lint` у CI немає.
- **Чому `contracts/` — MIT, а не AGPL** (ратифіковано 2026-07-24, DOC-T.47; матриця — `/NOTICE` і [`00_01 §8`](../../00_01_Vision_Mission_and_Roadmap.md)): (1) composability — copyleft-контракт відлякує кожного, хто будував би поверх; (2) контракт якоря імпортує OpenZeppelin (MIT); (3) компілятор Solidity і verify-інструменти очікують SPDX-ідентифікатор і найкраще працюють із permissive ([Solidity docs — SPDX](https://docs.soliditylang.org/en/latest/contracts.html), [SPDX-in-Solidity огляди](https://medium.com/@Oseokhale/understanding-spdx-license-in-solidity-b903e47ebbfc), 2025). Чи є розгорнутий байткод «conveying» і чи є взаємодія з контрактом мережевим використанням за §13 — юридично невизначені зони; MIT ці питання знімає. Копілефт тримає решта коду: Rails, прошивка, інструменти.

### 3.2 SBOM + EU CRA — 🟢 почати, 🟡 hard-обов'язок; прив'язка **BIZ.24**

- **Норми, дати й класифікація — [`eu_market_entry.md`](../legal/eu_market_entry.md)**, звірені первинкою; тут їх не повторюємо. ⚠️ Блоги, з яких починався огляд, пропускали дві речі: першим настає кібер-делегований акт до RED, а не CRA (§1 там же), і обов'язки CRA Art. 14 з 2026-09-11 поширюються на **всі** продукти на ринку, а не лише на розміщені після повного застосування 2027-12-11 (§2).
- **Чому це про нас:** CRA б'є не по SaaS, а по **виробнику заліза** — Soldier і Queen з прошивкою є «product with digital elements». Виняток для некомерційного FOSS нас не покриє: продаж пристрою — самостійна підстава, а «open-source steward» за Art. 3(14) — юрособа, ІНША за manufacturer (§3 там же).
- **Сьогодні поза скоупом** не через FOSS-виняток, а тому, що продукт не розміщено на жодному ринку (`SECURITY.md`). 🟡 Тригер — перший EU-контрагент або EU-пілот (⚖️ founder 2026-09-23, [`00_01 §4`](../../00_01_Vision_Mission_and_Roadmap.md)): SBOM у технічній документації, процес 24-годинного звіту про вразливості й відповідь, хто саме manufacturer (BIZ.20). ⛔ Не ставити це як розвилку «manufacturer vs steward» — steward'а обрати не можемо.
- ✅ **SBOM стоїть з 2026-07-25:** агрегований CycloneDX 1.7 усієї polyglot-поверхні — `.github/workflows/sbom.yml` (щотижня; на реліз — лише створений токеном власника: реліз від release-please цього воркфлоу не будить, [`00_07`](../../00_07_Action_Plan_Tracker.md) DEPLOY-1) із власними `sbom_merge.rb` / `sbom_conda_lock.rb` / `sbom_submodules.rb`, бо сабмодулів `firmware/extern` не бачить жоден із перевірених сканерів, а `conda-lock.yml` не читає жоден. ⚠️ **Стелі названо в шапці workflow, і зелений прогін їх не знімає.** Окремо `mirror-ghcr.yml` додає SBOM контейнерного образу.

### 3.3 License-scanning + OpenSSF — 🟢

- **Драбинка скану ліцензій** для нашого масштабу: SPDX (стоїть) → SBOM (стоїть) → точковий прогін **ScanCode** (безкоштовний; у репозиторії слідів прогону немає) → ⚪ **ORT**, лише якщо захочемо повний policy-pipeline. **FOSSA/Black Duck** — комерційні, для нас зайві ([Aikido top-scanners 2025](https://www.aikido.dev/blog/top-open-source-license-scanners), [AppSec Santa 2026](https://appsecsanta.com/sca-tools/open-source-license-compliance)).
- ✅ **OpenSSF — тримати, не додавати:** **Best Practices Badge** — silver з 2026-06-25 (OPS.10 — §🗄️) знято 2026-12-28 чесністю: заявка in progress, 99 %, лишився `crypto_working` (CCM ще не біг на кремнії, а службові кадри — AES-128-ECB; [`SECURITY_ASSURANCE_CASE`](../../SECURITY_ASSURANCE_CASE.md) §6) і **Scorecard GitHub Action** — щотижня й на push у `main`, SARIF і публічний бейдж ([`06_07 §1`](../../06_07_CICD_and_Runbook_Index.md)). ⚪ **Gold не цілимо:** вимагає ≥2 maintainers, а проєкт веде одна людина.

---

## 4. CLA/DCO contribution-governance — 🟢, прив'язка UNI.20 (ВНЗ; §🗄️ 2026-10-12, політика — `00_01 §8`)

Стан поля 2025–26 — консенсус зсунувся до DCO: **CNCF** вимагає CLA або DCO і **рекомендує DCO** («unless strong necessity») ([cncf/foundation#130](https://github.com/cncf/foundation/issues/130)); **OpenInfra Foundation** перейшла з CLA на DCO 1 липня 2025 ([openinfra.org/dco](https://openinfra.org/dco/)); ядро Linux — походження DCO; **Nextcloud (AGPL!) — DCO-only**, прямий прецедент нашої ліцензії (R5 §5.2).

✅ **У нас — DCO, з 2026-07-25:** `CONTRIBUTING.md` §DCO + власний гейт `scripts/dco_check.rb` (workflow `dco.yml`), required-чек `DCO passed`. Чому власний, а не сторонній GitHub App, — шапка скрипта. Дві чесні межі:

1. **ВНЗ.** DCO студента-фізособи покриває **вільні PR**, але НЕ обов'язково — внесок у межах формального гранту чи керованої роботи. Первинку за правом України зроблено 2026-09-23: вирішує **договір, у звʼязку з яким створено внесок**, а не слова «дипломна» чи «грант» ([`ip_carve_out_draft`](../legal/ip_carve_out_draft.md) §9 — наше читання; питання юристу — §9.7, з 2026-10-12 не ставимо). Тому перший документ співпраці з ВНЗ мусить нести окремий IP-пункт: каркас — [`vendor_templates.md §C.8`](../procurement/vendor_templates.md), формулювання — за юристом. Каналу зі студентськими контрибуціями з 2026-10-12 немає; пункт про дані з ВНЗ — нога UNI.10.
2. **Dual-licensing.** Комерційна dual-license поверх AGPL (§5) вимагає, щоб licensor мав **повні права на весь релліцензований код**. DCO лишає copyright у контриб'юторів, тож зовнішні DCO-контрибуції **не можна** включити в комерційну ліцензію без згоди авторів. Саме тому dual-license-компанії (MongoDB історично, Grafana Labs) тримають **CLA**, а Nextcloud (DCO) монетизує підпискою й послугами. Сьогодні це не блокер: founder — основний автор ядра, внески інших невеликі, а їхній режим — питання юристу ([`securities_review`](../legal/securities_review.md) Блок 4 п. 3). Отже dual-license реалізовна лише на founder-owned ядрі, а масовий зовнішній потік вимагав би перегляду в бік легкого license-grant-CLA. ⏳ Тригер перегляду — **перша змерджена зовнішня контрибуція** ([`00_01 §8`](../../00_01_Vision_Mission_and_Roadmap.md)).

---

## 5. AGPL-commercial best-practices — 🟢 підтвердження пози, 🟡 механіка

- AGPL + комерція — доведений патерн: Grafana/Loki/Tempo (перехід Apache→AGPL саме заради монетизації), Mattermost, Bitwarden, Nextcloud, MongoDB (історично) ([Grafana relicense-to-AGPL](https://grafana.com/blog/grafana-loki-tempo-relicensing-to-agplv3/), [Grafana licensing](https://grafana.com/licensing/), [Monetizely AGPL-vs-MIT](https://www.getmonetizely.com/articles/should-you-license-your-open-source-saas-under-agpl-or-mit-a-decision-guide-for-founders), [Viprasol OSS business models](https://viprasol.com/blog/open-source-business-model/), 2025–26; R5 §4.4). Моделей чотири: **open-core** (платні enterprise-фічі), **dual-license** («хочеш закритий форк — купи ліцензію»; вимагає зібраного copyright — §4), **hosted SaaS**, **support-контракти**.
- AGPL працює **як комерційний захист**: конкурент може захостити форк, але зобов'язаний публікувати всі свої модифікації (§13).
- Той самий §13 стосується й нас. Як далеко по ланцюгу користувачів іде обовʼязок пропонувати код і чи справді ключі, production-дані, ваги моделі та знак лишаються поза ним (так каже R5 §4.3), — питання юристу: [`securities_review`](../legal/securities_review.md) Блок 5, пп. 1 і 3.

**Де ми:** ліцензійна постава (AGPL + CERN-OHL-S + CC-BY-SA + знак + defensive publication — [`00_01 §8`](../../00_01_Vision_Mission_and_Roadmap.md)) цим практикам відповідає; це підтвердження, не зміна. 🟡 Моделі поверх AGPL не обрано: хто платитиме, не вирішено ([`00_01 §5`](../../00_01_Vision_Mission_and_Roadmap.md); BIZ.27), а hosted SaaS для організацій (NaaS) знято з місії 2026-12-01. Каркас договору каже, що частина коду під AGPL, і до відповіді юриста не обіцяє клієнтові обсягу обовʼязку за §13 ([`msa_skeleton §B.9.2`](../legal/msa_skeleton.md)). Порада цього огляду ширша — клієнт має знати про своє право на код ДО підписання, бо це знімає найбільший комерційний сюрприз §13, — і чекає вона тієї самої відповіді.

---

## 6. Зведена gap-матриця (стандарт × наш стан × phase-gate)

🗄️ Рядки 1–6 (securities-дизайн, Howey-висновок, whitepaper, SAFE/SAFT, TGE, фонд) — без предмета, тег.

| # | Best-practice | Наш стан | Що далі | Трекер |
|---|---|---|---|---|
| 7 | REUSE/SPDX per-file headers | ✅ теги по source-дереву + HARD-гейт | — | UNI.3 |
| 8 | Ліцензійна карта доків = коду | ✅ `/NOTICE` і [`00_01 §8`](../../00_01_Vision_Mission_and_Roadmap.md) вирівняно, contracts = MIT | — | DOC-T.47 (closed) |
| 9 | SBOM у CI; CRA: звітність з 2026-09-11, повне застосування 2027-12-11 | ✅ агрегований SBOM і SBOM образу; продукт не розміщено на ринку | 🟡 процеси manufacturer'а — з першим EU-контрагентом або EU-пілотом | **BIZ.24** |
| 10 | OpenSSF Scorecard + Best Practices Badge | 🟡 in progress, 99 % (silver знято 2026-12-28, лишився `crypto_working` — `00_07` FW.2) + ✅ Scorecard Action | тримати; ⚪ gold не цілимо | OPS.10 §🗄️ |
| 11 | DCO + гейт | ✅ власний гейт `scripts/dco_check.rb`, required-чек із 2026-07-25 | IP-пункт про дані з ВНЗ — нога UNI.10 | UNI.20 §🗄️ |
| 12 | AGPL-монетизація: open-core / dual-license / hosted / support | постава відповідає, модель не обрано | 🟡 разом із відповіддю, хто платить | BIZ.27 |

---

## 7. Пріоритети

**✅ Зроблено:** SPDX-теги й ліцензійна карта · DCO з гейтом · агрегований SBOM · Scorecard і бейдж.

**🟡 За тригером:** процеси виробника за CRA — перший EU-контрагент або EU-пілот (BIZ.24) · модель заробітку поверх AGPL — коли стане відомо, хто платить (BIZ.27).

**Чекає юриста** (подання юр-колії, UNI.16): §13 і межі Corresponding Source · standing і режим чужих внесків · IP-пункт про дані з ВНЗ (UNI.10).

**⚪ Не цілимо:** ORT-policy-pipeline · OpenSSF gold. 🗄️ Черга запуску токена (whitepaper, фонд, vesting, CASP-аналіз) і progressive decentralization — без предмета.

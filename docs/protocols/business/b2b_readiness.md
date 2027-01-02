# Enterprise B2B-Readiness — що спитає організація-покупець і що в нас є (procurement · GDPR · SOC 2 / ISO 27001)

> **Що це:** що велика організація перевіряє в постачальника перед підписом, що з цього в нас готове і де воно живе. Писалося під NaaS-модель — платний моніторинг лісу для організацій, яку знято з місії 2026-12-01 ([`00_01 §1`](../../00_01_Vision_Mission_and_Roadmap.md)), а з коду 2026-12-21 (⚖️ «П4 — договір NaaS», [`01_03 §4`](../../01_03_Node_Rulings.md)). Зрізано 2026-12-25 до того, що чинне незалежно від моделі; попереднє тіло — тег `pre-b2b-readiness-cut-2026-12-25`.
> **Коли він знадобиться:** §1, §3 і 🟡-рядки §4 — якщо покупцем стане організація, що перевіряє постачальників. Чи буде такий, не вирішено: хто платить — відкрите ([`00_01 §5`](../../00_01_Vision_Mission_and_Roadmap.md)). §2 покупця не чекає: GDPR вмикає перша обробка даних людей, а не договір.
> **Concern-шар** (як [`procurement/`](../procurement/rfq_registry.md) / [`paper/`](../paper/self_review_checklist.md)) — **НЕ канон**: усе тут — робоча чернетка й вказівники на канон; правити факт у його домі ([`00_06 §2`](../../00_06_SSOT_Documentation_Standard.md)), не тут.
> **⏳ Станом на 2026-08-29** (зрізано 2026-12-25; того дня звірено лише графу «Де ми» — із деревом, не із законом і не з ринком)**.** Спирається на зовнішнє право/ринок, що рухається незалежно від нас — перед використанням звіряй актуальність. Дата — підлога, а не остання звірка ([`legal_registry §2`](../legal/legal_registry.md)).
> **⚠️ Не юридична / податкова / фінансова порада.** Робочий вхід у платну консультацію з фахівцем, не її заміна.
> **Дім стану:** [`00_07`](../../00_07_Action_Plan_Tracker.md) — BIZ.2 (договір) · BIZ.18 (SLA) · BIZ.21 (страхування) · SEC.18 / SEC.23 (GDPR) · DR.1 (відновлення).

**Легенда фаз** — вимоги вмикають події, не календар: 🟢 до першої обробки даних сторонніх людей · 🟡 до підпису з організацією · ⚪ на запит конкретного покупця.

---

## 0. Bottom-line (перед деталями)

1. **Купувати й аудитувати зараз нічого.** Жодна атестація (SOC 2, ISO 27001, pentest) не потрібна, доки її не попросить покупець. Страховки відповідальності для пілота до першого виїзду теж не беремо, якщо її не вимагає сад (⚖️ 2027-01-02, [`01_03 §4`](../../01_03_Node_Rulings.md); [`eo_insurance_spec`](eo_insurance_spec.md) §2; BIZ.21).
2. **Найближчий гейт — не покупець, а дані людей на сервері.** Production не розгорнуто, staging-стек зупинено, користувачів немає. ⚠️ Закон вмикає перша обробка, і входу вона не чекає: журнал відвідувань пише адресу кожного, хто відкрив сторінку ([`ropa_art30 §2.9`](../legal/ropa_art30.md)), а з 2026-12-26 працює ще й вхідна пошта, якій деплой не потрібен (там само, §2.11); а оцінку впливу вимагає поєднання координат ділянки з постійним моніторингом — до першого деплою з реальними власниками ділянок із ЄС ([`dpia_art35`](../legal/dpia_art35.md) §1), і чи мають вони акаунт, не важить ([`gdpr_runbook`](../legal/gdpr_runbook.md) §4). Чи стосується це staging-стенда, який уже відкривали назовні, — питання юристові (SEC.18). «Перший деплой, де акаунт заводить не оператор» — наша подія, на якій до цього повертаються (⚖️ founder 2026-12-02, [`00_01 §4`](../../00_01_Vision_Mission_and_Roadmap.md)), а не межа, до якої закон мовчить.
3. **Сильна сторона — технічні контролі, і їх видно ззовні:** required CI-гейти, CodeQL, пошук секретів, SBOM і provenance збірок, публічні бейджі OpenSSF ([`06_07 §1`](../../06_07_CICD_and_Runbook_Index.md)). **Слабка — папір:** письмових політик, сертифіката страхування й заповненої анкети безпеки немає. Для цієї фази це нормально.
4. **На питання про історію компанії частково відповідає operational-vehicle** — наявна UA-компанія, резидент Дія.City ([`entity_structure`](../legal/entity_structure.md) §1.6). Щорічний висновок, якого вимагає цей режим, — про відповідність режиму, у спрощеній формі; стартапам на воєнний стан його відкладено, а весь період перевірять потім заднім числом ([`R1`](../research/R1_ua_legal.md), впевненість середня); аудиту фінансової звітності він не замінює, а які папери є насправді, не звірено. Чи лишиться компанія стороною договору — подання BIZ.20.

---

## 1. Research-блок A: що enterprise вимагає від SaaS/data-vendor ПЕРЕД підписанням

Зведення з практики перевірки постачальників 2025–26 (джерела внизу; вторинні, пофактно не звірені):

| Вимога | Роль у процесі | Hard-gate signing чи nice-to-have? (ринкова практика) |
|---|---|---|
| **Security-questionnaire** (SIG Lite ~150 питань / SIG Full 1000+ / CAIQ ~17 cloud-доменів / VSA / custom Excel) | Надсилається при onboarding, ДО підписання | 🔴 **Де-факто hard-gate** — це сам механізм DD; відповісти доведеться завжди. SOC 2/ISO «закриває більшість питань автоматично», але їх відсутність ≠ автоматичний fail — заповнений questionnaire + пояснені контролі проходить у mid-market і частині enterprise |
| **SOC 2 Type II** (US-покупці) / **ISO 27001** (EU/global) | Атестація/сертифікат контролів | 🟠 **Залежить від покупця**: у US-enterprise «many refuse to proceed until valid SOC 2»; у mid-market і early-adopter угодах — negotiable через questionnaire+roadmap. EU/global enterprise частіше вимагають ISO 27001. Для «critical vendor»-класифікації — практично hard |
| **DPA (Art.28)** — якщо vendor обробляє PII покупця | Юр-додаток до MSA | 🔴 **Hard-gate**, якщо PII є. ⚠️ Щодо акаунтів співробітників клієнта ми контролер, а не процесор ([`b2c_tos_privacy §D.1`](../legal/b2c_tos_privacy.md)); чи є в нас хоч один потік у ролі процесора — питання юристові (нога BIZ.2). Стандартний, дешевий — template-робота юриста |
| **Certificate of Insurance** (Cyber, E&O, GL) | Signing-exhibit | 🔴 **Hard-gate у більшості enterprise-MSA** («required before signing commercial contracts, issuing COI» — [`eo_insurance_spec`](eo_insurance_spec.md) §2); просять «by name», часто поруч із SOC2-запитом |
| **SLA** | Exhibit до MSA | 🔴 **Hard-gate** — enterprise не підписує без availability-зобов'язань і remedies |
| **Financial due-diligence** (audited financials, credit, business standing) | Оцінка виживання vendor'а | 🟠 Стандартний запит для critical vendors; для стартапів часто заміняється funding-історією/материнською компанією |
| **Business-continuity / DR-plan** | «Must exist AND be tested, not just documented» | 🟠 Питається в questionnaire завжди; «tested» (drill-докази) — вимога для critical-tier |
| **Penetration-test report** (summary) | Технічна перевірка | 🟡 **Nice-to-have → hard лише для high-risk/critical-tier vendors**; «for higher-risk vendors you may also review pen test results» |
| **Sub-processor list** | GDPR-прозорість | 🟠 Стандартний запит privacy-office покупця; hard, якщо покупець EU |
| **Incident-response plan** | Питання questionnaire | 🟡 Written-policy рівень; для critical vendors — показати документ |

**Що з цього випливає:** сам підпис тримає трійка «DPA + сертифікат страхування + SLA» — у нашому каркасі договору це Exhibit B, E та A ([`msa_skeleton`](../legal/msa_skeleton.md) §B.22). Атестації й pentest залежать від покупця, і перший договір зазвичай обходиться заповненою анкетою. Якщо продаватимемо вузол, а не сервіс, частина рядків може відпасти (SLA — перша); котрі саме, покаже перший покупець.

---

## 2. Research-блок B: GDPR full-compliance поверх Privacy Policy

Документи написано; кожен має власний дім, і тут — лише вимога, стан і куди йти. Спільне для всіх: написати було дешево, а **закрити** їх може тільки людина, здебільшого з юристом.

### 2.1 RoPA — Records of Processing Activities (Art.30)

Внутрішній реєстр обробок, який показують наглядовому органу на запит. Виняток «менш ніж 250 працівників» нас не рятує: він діє лише для несистематичної обробки, а сталі акаунти систематичні. **Стан:** написано — [`ropa_art30`](../legal/ropa_art30.md), виведено з коду модель за моделлю. Лишаються строки зберігання (⚖️, SEC.18). ⛔ Не перебудовувати його з політики приватності: джерело для Art.30 — код, і саме прохід по коду знайшов трьох процесорів, яких не було в реєстрі субпроцесорів.

### 2.2 DPIA — Data Protection Impact Assessment (Art.35) — **прямий мапінг на anchor-geo**

Оцінка впливу обовʼязкова ДО обробки з високим ризиком; EDPB WP248 дає девʼять критеріїв і поріг «2+». Точні координати дерев разом із межами ділянки й публічним кадастром дають власника землі, і наша обробка збирала **щонайменше три** критерії:

1. *location data* — координати дерев і геометрія ділянки;
2. *systematic monitoring* — виміри з дерев ідуть постійно;
3. *innovative use of technology* — датчики на деревах разом із блокчейном.

Самі лише сенсорні дані (один критерій) оцінки не вимагають — вимагає поєднання з місцем і моніторингом. **Стан:** чернетку написано самотужки, без зовнішнього аудиту (вартість = наш час), — [`dpia_art35`](../legal/dpia_art35.md). Обовʼязок вона **не закриває**: рівень залишкового ризику й висновок про Art.36 (§6 там) — за людиною, а огрублення координат (захід M1) у коді немає. Критерії переоцінено під код 2026-12-25: за нашим читанням усі три лишились, бо лишились потік вимірів і тривоги; чи рахується моніторингом стеження за деревами, а не людьми, — питання юристові ([`dpia_art35`](../legal/dpia_art35.md) §1).

### 2.3 Breach-notification 72h (Art.33/34)

Повідомити наглядовий орган не пізніше ніж за 72 години від виявлення витоку, якщо є ризик для людей; самих людей — без зволікань, якщо ризик високий. **Стан:** процедуру написано — [`gdpr_runbook`](../legal/gdpr_runbook.md); адреса, куди людина може повідомити, — `privacy@silkennet.com`. ⚠️ 72 години від цього не зупиняються: вони йдуть від миті, коли ми дізналися, зокрема з власних сповіщень.

### 2.4 DPO (Art.37)

Не потрібен: жодної з трьох підстав Art.37 немає ([`b2c_tos_privacy §B.13`](../legal/b2c_tos_privacy.md)). Найближча до нас — великомасштабний моніторинг людей, а ми міряємо дерева. Переглянути при великій базі в ЄС.

### 2.5 EU-representative (Art.27)

Представник у ЄС для компанії поза ЄС, якщо обробка не випадкова. Ринок 2025–26 — €600–2 400 на рік, є пропозиції від ≈ €19 на місяць. **Стан:** не призначено; чи обовʼязок застосовний — [`b2c_tos_privacy §B.12`](../legal/b2c_tos_privacy.md), як виконати — [`dpia_art35`](../legal/dpia_art35.md) захід M8, подія — перший деплой, де акаунт заводить не оператор (⚖️ founder 2026-12-02, [`00_01 §4`](../../00_01_Vision_Mission_and_Roadmap.md)).

### 2.6 Мапінг GDPR-стандартів на трекер-айтеми

| Пункт [`00_07`](../../00_07_Action_Plan_Tracker.md) | Статті | Що відкрите |
|---|---|---|
| **SEC.18** | Art.5(1)(c) і (e) · Ch. III · Art.27 · 30 · 33 · 35 · 36 | строки зберігання · підстава стирання журналу аудиту · журнали з адресами людей · залишковий ризик DPIA · представник у ЄС · огрублення координат; повний перелік — у пункті |
| **SEC.23** | Art.28 · Art.44+ | договори з процесорами: дії оператора потребують лише названі в [`b2c_tos_privacy §D.4`](../legal/b2c_tos_privacy.md); поіменний реєстр — §D.3 там само |

---

## 3. Research-блок C: SOC 2 / ISO 27001 для solo-startup

| Вісь | SOC 2 Type II | ISO 27001 |
|---|---|---|
| **Що це** | Звіт аудитора (CPA-фірма, критерії AICPA) про роботу контролів за 3–12 місяців | Сертифікат системи керування безпекою, трирічний цикл |
| **Хто вимагає** | Закупівлі великих компаній США | ЄС і світ, регульовані сектори, держзакупівлі |
| **Ціна для малої компанії (2025–26)** | $20–35 тис. за перший рік; сам аудит від ≈ $7–15 тис. | Від ≈ $7 тис. за аудити, типово $10–50 тис. разом |
| **Строк** | 3–12 місяців; Type I швидший | 4–9 місяців |

**Не зараз, жоден.** Доки покупець не вимагає атестації, йдуть дешевою драбиною: сторінка безпеки → анкета CAIQ із безкоштовним записом у CSA STAR Level 1 → SIG Lite під конкретного покупця → лист із планом атестації. Котрий із двох брати першим, вирішує географія першого покупця: США — SOC 2, ЄС — ISO 27001.

---

## 4. Phase-gated readiness-план: вимога × фаза × поточний стан × дім у трекері

| # | Вимога | Фаза | Де ми | Дім |
|---|---|---|---|---|
| 1 | Анкета безпеки (SIG Lite / CAIQ) | 🟡 | Не заповнено; матеріал для відповідей — [`06_07 §1`](../../06_07_CICD_and_Runbook_Index.md) | — |
| 2 | SOC 2 Type II | ⚪ | Не починали — §3 | — |
| 3 | ISO 27001 | ⚪ | Не починали — §3 | — |
| 4 | Письмові політики безпеки | 🟡 | Документів немає; писати з того, що справді працює ([`06_07 §1`](../../06_07_CICD_and_Runbook_Index.md), [`06_04 §5`](../../06_04_Secrets_Checklist.md)), не вигадувати | — |
| 5 | DPA для клієнта (Art.28) | 🟡 | Гачок у договорі є ([`msa_skeleton`](../legal/msa_skeleton.md) §B.10), додаток не складено; чи ми взагалі процесор для клієнта, відкрите: за [`b2c_tos_privacy §D.1`](../legal/b2c_tos_privacy.md) щодо акаунтів — контролер | BIZ.2 |
| 6 | Сертифікат страхування | 🟡 | Полісів немає; що саме просити — [`eo_insurance_spec`](eo_insurance_spec.md) | BIZ.21 |
| 7 | SLA | 🟡 | Шаблон є ([`sla_exhibit`](sla_exhibit.md)); числа — лише з перших живих вимірів | BIZ.18 |
| 8 | Фінансова перевірка | 🟡 | Відповідати має operational-vehicle; які папери в неї є, не звірено (§0 п. 4) | BIZ.20 |
| 9 | План відновлення, перевірений навчанням | 🟡 | Runbook-и й навчання — [`06_06 §5–§6`](../../06_06_Disaster_Recovery_and_Backup.md), прогнано частину; сторінки для клієнта немає. ⛔ Контрактних RTO/RPO не давати до повного циклу ([`sla_exhibit`](sla_exhibit.md) Додаток A) | DR.1 |
| 10 | Pentest | ⚪ | Немає; $5–25 тис., коли покупець вимагатиме | — |
| 11 | Публічний список субпроцесорів | 🟡 | Реєстр є — [`b2c_tos_privacy §D.3`](../legal/b2c_tos_privacy.md); не опубліковано. Публікувати спрощений: без колонок про стан DPA й певність — вони внутрішні | SEC.23 |
| 12 | RoPA | 🟢 | Написано — §2.1 | SEC.18 |
| 13 | DPIA | 🟢 | Чернетка є, обовʼязок не закрито — §2.2 | SEC.18 |
| 14 | Витік за 72 години | 🟢 | Процедура й адреса прийому є (2026-12-26) — §2.3 | SEC.18 |
| 15 | DPO | 🟢 | Не потрібен — §2.4 | — |
| 16 | Представник у ЄС | 🟢 | Не призначено — §2.5 | SEC.18 |
| 17 | Договори з процесорами | 🟢 | Кілька потребують дії оператора — [`b2c_tos_privacy §D.4`](../legal/b2c_tos_privacy.md) | SEC.23 |
| 18 | Процесор для персональних даних названий | 🟢 | Так: один хмарний провайдер, децентралізованого compute не будуємо (⚖️ 2026-08-29); його DPA чинна без окремої дії, лишається звірити, що акаунт під тими умовами | SEC.23 |
| 19 | Сторінка безпеки | 🟡 | Немає; показати є що — публічні бейджі OpenSSF ([`00_00`](../../00_00_SSOT_Index.md)), SBOM, `SECURITY.md` | — |
| 20 | D&O | ⚪ | Відкладено до ради директорів чи раунду — [`eo_insurance_spec`](eo_insurance_spec.md) §3.3 | BIZ.21 |
| 21 | Страхування вуглецевого проєкту | ⚪ | 🗄️ Без предмета, доки немає вуглецевого платника (BIZ.27) — [`eo_insurance_spec`](eo_insurance_spec.md) §3.4 | — |

---

## 5. Prioritized enterprise-readiness checklist

**До перших даних сторонніх людей (🟢)** — усе за людиною: залишковий ризик DPIA (13) → договори з процесорами (17) → журнали з адресами відвідувачів (SEC.18) → представник у ЄС (16) → строки зберігання (12).

**Коли організація сяде за договір (🟡):** страхування (6) — єдина помітна грошова позиція; діапазони по полісах — [`R6`](../research/R6_insurance_dpa.md) §1, майже все для США, український поліс не міряно (BIZ.21) → DPA-додаток (5) → анкета, сторінка безпеки й список субпроцесорів одним пакетом (1 · 19 · 11) → політики (4) → навчання з відновлення повним циклом (9) → числа SLA (7), якщо продаємо сервіс.

**На запит покупця (⚪):** SOC 2 або ISO 27001 (2 · 3) → pentest (10) → D&O (20).

---

## 6. Що з цього треба ЗАРАЗ (пряма відповідь)

Купувати — нічого, хіба поліс для пілота, якщо його вимагатиме сад (§0 п. 1). Писати — теж: документи GDPR є й звірені з кодом. Лишились людські ноги SEC.18 і SEC.23. Повертаються до них на першому деплої, де акаунт заводить не оператор; журнал відвідувань і реальні ділянки цієї події не чекають (§0 п. 2).

---

## Джерела (web, 2025-26)

**Vendor-onboarding / questionnaires:**
- [Bitsight — CAIQ vs SIG](https://www.bitsight.com/blog/caiq-vs-sig-top-questionnaires-vendor-risk-assessment) · [Workstreet — CAIQ vs SIG](https://www.workstreet.com/blog/caiq-vs-sig) · [Sparrowgenie — SIG questionnaire](https://www.sparrowgenie.com/blog/sig-questionnaire) (2025)
- [Steerlab — Security questionnaire questions](https://www.steerlab.ai/blog/security-questionnaire-questions-examples) · [DevBrows — VSQ Response Playbook 2026](https://www.devbrows.com/blog/vendor-security-questionnaire-response-playbook-2026)
- [Panorays — Vendor DD checklist](https://panorays.com/blog/why-vendor-due-diligence-checklists-are-critically-important/) · [Peony — 6-domain DD framework 2026](https://www.peony.ink/blog/vendor-due-diligence-checklist) · [Sprinto — Vendor DD checklist](https://sprinto.com/blog/vendor-due-diligence-checklist/) · [Mitratech — Vendor DD](https://mitratech.com/resource-hub/blog/vendor-due-diligence/) · [CT Acquisitions — DD framework 2026](https://ctacquisitions.com/vendor-due-diligence-checklist/)
- [Conveyor — "All your vendors have a SOC 2"](https://www.conveyor.com/blog/all-your-vendors-have-a-soc-2-now-what)

**SOC 2 / ISO 27001 економіка:**
- [Secureleap — SOC 2 cost 2026](https://www.secureleap.tech/blog/soc-2-certification-cost) · [StartupDefense — SOC 2 costs breakdown](https://www.startupdefense.io/soc-2-costs-for-startups-complete-breakdown-and-budget-guide) · [Sprinto — SOC 2 cost](https://sprinto.com/blog/soc-2-compliance-cost/) · [Drata — SOC 2 audit cost](https://drata.com/learn/soc-2/cost) · [Thoropass — SOC 2 audit cost](https://www.thoropass.com/blog/soc-2-audit-cost-a-guide)
- [Vanta — ISO 27001 cost](https://www.vanta.com/collection/iso-27001/iso-27001-certification-cost) · [Scrut — ISO 27001 cost 2025](https://www.scrut.io/hub/iso-27001/iso-27001-certification-cost) · [Secureleap — ISO 27001 for startups 2025](https://www.secureleap.tech/blog/the-real-cost-of-iso-27001-certification-for-startups-in-2025) · [Rhymetec — ISO 27001 cost 2025](https://rhymetec.com/iso-27001-certification-cost-breakdown-2025/)
- [Security Boulevard — SOC 2 vs ISO 27001: which do enterprise customers care about (2026)](https://securityboulevard.com/2026/06/soc-2-vs-iso-27001-which-certification-do-enterprise-customers-really-care-about/) · [Secureframe — SOC 2 vs ISO 27001](https://secureframe.com/blog/soc-2-vs-iso-27001) · [Cherry Bekaert — key differences](https://www.cbh.com/insights/articles/iso-27001-vs-soc-2-key-differences-and-when-you-need-each/)
- [Juan Idrovo — SOC 2 alternatives for small companies](https://juanidrovo.com/blog/soc-2-alternatives-small-companies/) · [ComplyJet — Trust center software 2026](https://www.complyjet.com/blog/best-trust-center-software) · [Workstreet — SOC 2 for startups 2026](https://www.workstreet.com/blog/soc-2-for-startups)

**GDPR:**
- RoPA: [GDPRLedger — Art.30 guide](https://www.gdprledger.com/guides/records-of-processing-activities) · [Legiscope — RoPA template](https://www.legiscope.com/blog/ropa-template-records-of-processing.html) · [DPO Consulting — Art.30](https://www.dpo-consulting.com/blog/gdpr-article-30-guide) · [DPC Ireland — RoPA guidance (PDF)](https://www.dataprotection.ie/sites/default/files/uploads/2023-04/Records%20of%20Processing%20Activities%20(RoPA)%20under%20Article%2030%20GDPR.pdf) · [LegalPolicyGen — RoPA guide 2026](https://legalpolicygen.com/blog/gdpr-article-30-ropa-guide-2026)
- DPIA: [IAPP — what is/isn't subject to DPIA](https://iapp.org/news/a/what-is-and-what-isnt-subject-to-a-dpia-under-gdpr-an-update) · [European Commission — when DPIA required](https://commission.europa.eu/law/law-topic/data-protection/information-business-and-organisations/obligations/when-data-protection-impact-assessment-dpia-required_en) · [T&F — DPIA in smart city / IoT 'high risk'](https://www.tandfonline.com/doi/full/10.1080/13600834.2020.1790092) · [RecordingLaw — DPIA 2026](https://www.recordinglaw.com/world-laws/world-data-privacy-laws/eu-data-privacy-laws/gdpr-dpia/)
- Art.27: [GDPR Local — Art.27 explained](https://gdprlocal.com/gdpr-art-27-requirements-explained/) · [EDPO — representative price](https://edpo.com/data-protection-representative-price/) · [DataRep — EU rep service](https://www.datarep.com/service/eu-gdpr-article-27-representative-service/) · [Cruxi — Art.27 cost calculator](https://cruxi.ai/pages/directories/gdpr-art27/gdpr-article-27-cost-calculator.html)

**Внутрішні (наш стан):** [`msa_skeleton`](../legal/msa_skeleton.md) · [`b2c_tos_privacy`](../legal/b2c_tos_privacy.md) · [`sla_exhibit`](sla_exhibit.md) · [`eo_insurance_spec`](eo_insurance_spec.md) · [`entity_structure`](../legal/entity_structure.md) · [`06_07`](../../06_07_CICD_and_Runbook_Index.md) · [`00_00`](../../00_00_SSOT_Index.md) (OpenSSF badges) · [`06_06`](../../06_06_Disaster_Recovery_and_Backup.md) (DR runbooks).

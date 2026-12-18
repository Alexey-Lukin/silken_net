#!/usr/bin/env ruby
# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

#
# scripts/guard_craft_index.rb — індекс §Guard-craft ГЕНЕРУЄТЬСЯ, не пишеться.
#
# ЧОМУ. `ssot-maintenance/SKILL.md` авто-інвокується майже щосесії, і більша
# його частина — пункти «як гейт не бачить власної поверхні». Вони потрібні при
# роботі з гейтом, а вантажаться завжди. Тіло переїхало в `guard-craft.md`
# (читається на вимогу); тут лишається ОДИН рядок на пункт — і цей рядок є
# НОСІЄМ: він мусить спинити читача в момент, коли той збирається порушити.
# ⚖️ Для `ssot-maintenance` (founder 2026-09-19) індекс виїхав і з SKILL.md — у
# companion `guard-craft-index.md`: він належить ПОДІЇ (будуєш гейт · масово
# видаляєш · звужуєш правило), а SKILL.md вантажиться з ДОМЕНОМ, тобто на кожній
# сесії доків і в стартовому ритуалі, за години до дії. У мить дії стріляють опис
# скіла й рядок подій `CLAUDE.md §2`. Ціна оголошена в шапці того файлу. Решта
# цілей лишає індекс у SKILL.md: їхні гочі стріляють усередині ДОМЕНУ.
#
# 🔴 ЧОМУ ГЕНЕРАЦІЯ, А НЕ РУКА. Рукописний індекс — це другий дім тих самих
# цих правил, тобто ще один дзеркальний шар у корпусі, який уже виміряв, чим це
# коштує. Клас документує сам файл, пункт #31: «validates each RECORD and never
# asks whether two records AGREE». Генератор робить розбіжність структурно
# неможливою, а `--check` ставить на це гейт.
#
# ФОРМА РЯДКА — ТІЛЬКИ ЛІД, і це змінено 2026-09-08 після виміру. Довго тут
# стояло `лід — Reflex`, бо ліди РАННЬОЇ когорти писались ЯРЛИКАМИ («Decorative»,
# «A noisy advisory»), і самого ліда для них не вистачало. Обовʼязок (3) нижче
# велів розширювати ліди в ДЖЕРЕЛІ — його виконали, і форма пережила свою
# підставу: на день зміни 149 лідів зі 150 у `guard-craft` стріляли самі, а
# рефлекс дублював у ЩОСЕСІЙНОМУ файлі те, що вже лежить у companion. Зріз
# рефлексів зняв ~50 kB з авто-шару (ssot −22 kB · backend −16 kB · frontend
# −6 kB · web3 −5 kB) при нулі втрати: 236 рефлексів лишились у джерелах.
# ⚠️ Разом із формою переїхала й ПІДЛОГА: `WORD_FLOOR` рахує тепер ЛІД САМ, а
# не пару. Доти ярликовий лід проходив, бо його підпирав рефлекс — тобто гейт
# мовчки дозволяв індексу рендерити ярлик. Полагодити терсий рядок можна ЛИШЕ
# в companion-файлі, тобто тиск іде в джерело, не в дзеркало.
#
# ── КОЛИ РОЗКОЛЮВАТИ, І ЩО ЦЕ КУПУЄ (виміряно на пʼятьох, 2026-08-22) ────────
# Критерій — НЕ розмір: секція мусить (1) займати понад половину файлу і
# (2) стріляти в ПІД-РЕЖИМІ, а не щосесії. Файл на 30 kB без домінантної
# секції розколу не потребує; файл на 18 kB, де 87% — одна гоча-стрічка,
# потребує. «Не потрібен» — валідний і частий вердикт.
#
# ЦІНА Й ВИГОДА. Індекс коштує 5–13% від тіла, яке заміняє — стиснення ≈10:1.
# Пʼять розколів зняли авто-шар із 1 039 663 B до 364 982 B (−65%), нуль втрати.
# Індекс усе одно РОСТЕ з кожним пунктом: механізм обмежує ТЕМП, не розмір.
#
# ОБОВʼЯЗКИ, кожен куплений кровʼю на одному з пʼяти:
#  1. Нуль-втрата ДОВОДИТЬСЯ: тіла порівняти дослівно проти `git show HEAD:`,
#     не проти поточного дерева — власна правка контамінує прилад.
#  2. Мутація: прибери пункт → `floor` мусить почервоніти; постав назад → зелено.
#     Випадок, що проходить в обидва боки, не тестує нічого.
#  3. Ліди. Рання когорта майже завжди писалась ЯРЛИКАМИ («Dynamic Tax»),
#     а індексний рядок є НОСІЄМ — тобто розширення лідів і Є робота, не
#     перенесення. Міра: web3 дав 14 ярликів із 23, backend 13 із 80.
#     Розширюй у ДЖЕРЕЛІ, звіряючи з тілом; ніколи в дзеркалі.
#  4. Порядок. Двічі з пʼяти пункти стояли фізично не за номером (17 між 14 і
#     15; 22 перед 21). Сортуй, але НЕ перенумеровуй — номер це адреса.
#  5. Свіп по тому, ХТО ОПИСУЄ ФОРМУ, а не хто на файл шле. Форму описують
#     чотири різні речі, і кожна гниє окремо: `description` у frontmatter
#     (його читає РОУТЕР — саме він мовчав тричі), `reference_*`-стаб у
#     памʼяті, що перелічує поверхні, плейбук, що цитує секцію по імені, і
#     пер-рефні винятки гейтів (`scripts/code_doc_section_refs.rb`) — виняток
#     мусить іти за своїм ПРЕДМЕТОМ, інакше благословляє наступний фантом.
#  6. Шапка companion оголошує ТРИГЕР («відкрий це, коли …») і, якщо є,
#     внутрішнє літерування (`13a` не є пунктом переліку).
#  7. ⛔ Гроші окремо: перш ніж різати money-скіл, доведи, що інваріанти,
#     потрібні БЕЗ відкривання чогось, стоять у `CLAUDE.md` — і ніколи не
#     фінансуй розкол пониженням одного з них униз.
#
# ⛔ ЧОГО РУШІЙ НЕ ВІЗЬМЕ, і це не баг: файл із ДВОМА незалежними
# послідовностями `1..N`. Розділювач ключує пункт номером, тож дві шкали
# в одному aux дають `duplicate item numbers`, і `--write` відмовляє.
# Виміряно на `04_06` 2026-08-22: Частина A йде 1..31, §B.2 веде власну
# 1..27 → 27 колізій. Обійти можна ЛИШЕ двома рядками TARGETS (по одному
# на шкалу) — перенумерація заборонена обовʼязком (4): номер це адреса,
# і на BP того доку стоїть 81 зовнішня цитата.
#
# Usage:
#   ruby scripts/guard_craft_index.rb --check   # exit 1, якщо індекс розійшовся
#   ruby scripts/guard_craft_index.rb --write   # перегенерувати блок у SKILL.md

require "yaml"

ROOT = File.expand_path("..", __dir__)

# 🔴 ONE engine, a TABLE of targets — not a copy per skill. The repo's own
# doctrine argues it (#13 «Closed for one caller is not closed for the CLASS»),
# and a second copy would be exactly the second-home defect this generator
# exists to make impossible. Adding a split = adding a row here.
#   floor: the item count on split day. It is a bulk-loss backstop, never a
#   per-number pin — see the ITEM_FLOOR note below.
TARGETS = [
  { name:  "ssot-maintenance",
    skill: File.join(ROOT, ".claude/skills/ssot-maintenance/guard-craft-index.md"),
    aux:   File.join(ROOT, ".claude/skills/ssot-maintenance/guard-craft.md"),
    floor: 42,
    open:  "<!-- GUARD-CRAFT-INDEX:AUTO — generated from guard-craft.md by " \
           "`ruby scripts/guard_craft_index.rb --write`; edit rules THERE, never here -->",
    close: "<!-- /GUARD-CRAFT-INDEX -->" },
  # Split 2026-08-22 (the second application of this engine). 80 items, 96% of
  # the pre-split file, loaded on EVERY backend session; 26 of the numbers carry
  # inbound citations from 13 files, `CLAUDE.md` among them — hence append-only.
  { name:  "backend",
    skill: File.join(ROOT, ".claude/skills/backend/SKILL.md"),
    aux:   File.join(ROOT, ".claude/skills/backend/gotchas.md"),
    floor: 80,
    open:  "<!-- BACKEND-GOTCHAS-INDEX:AUTO — generated from gotchas.md by " \
           "`ruby scripts/guard_craft_index.rb --write`; edit rules THERE, never here -->",
    close: "<!-- /BACKEND-GOTCHAS-INDEX -->" },
  # Third target, same day. 47 items but the heaviest file in the practice
  # (237 kB pre-split, 96% of it this one section). ⚠️ Unlike backend it carries
  # TWELVE unnumbered load-bearing paragraphs: the splitter appends each to the
  # PRECEDING item's chunk, so their bold spans join that item's lead/reflex
  # pool — every generated line for an item followed by one was eyeballed.
  { name:  "frontend",
    skill: File.join(ROOT, ".claude/skills/frontend/SKILL.md"),
    aux:   File.join(ROOT, ".claude/skills/frontend/gotchas.md"),
    floor: 47,
    open:  "<!-- FRONTEND-GOTCHAS-INDEX:AUTO — generated from gotchas.md by " \
           "`ruby scripts/guard_craft_index.rb --write`; edit rules THERE, never here -->",
    close: "<!-- /FRONTEND-GOTCHAS-INDEX -->" },
  # Fourth target, and the one that indicts the engine's own author: this skill is the
  # CURATOR of the memory corpus, and it declared «Keep this skill a thin pointer» on its
  # last line while 62% of its 65 kB was this one section — auto-invoked on every memory
  # session. Kurtz-form: both halves flawless, the contradiction only in their relation, so
  # no check of a single claim can see it. 17 items, cited as «пастка (N)» — a form carrying
  # no `#`, hence invisible to `skill_item_check`: here the floor is the ONLY guard.
  { name:  "memory-maintenance",
    skill: File.join(ROOT, ".claude/skills/memory-maintenance/SKILL.md"),
    aux:   File.join(ROOT, ".claude/skills/memory-maintenance/traps.md"),
    floor: 17,
    open:  "<!-- MEMORY-TRAPS-INDEX:AUTO — generated from traps.md by " \
           "`ruby scripts/guard_craft_index.rb --write`; edit rules THERE, never here -->",
    close: "<!-- /MEMORY-TRAPS-INDEX -->" },
  # Fifth target. 44 163 B of gotchas = 88% of a 50 kB skill, loaded on every web3
  # session. The MONEY path, so this split carries one obligation the others did not:
  # the invariants a reader must have WITHOUT opening anything (unit/direction,
  # minting guard-clauses, SLASH-1 positive-A) live inline in CLAUDE.md §5-§6 and were
  # verified there BEFORE the move — never fund a split by demoting one of those.
  # 14 of 23 leads were LABELS, a far higher share than the earlier splits: the early
  # cohort here was written as captions, so widening WAS the work, not the moving.
  { name:  "web3-pipeline",
    skill: File.join(ROOT, ".claude/skills/web3-pipeline/SKILL.md"),
    aux:   File.join(ROOT, ".claude/skills/web3-pipeline/gotchas.md"),
    floor: 23,
    open:  "<!-- WEB3-GOTCHAS-INDEX:AUTO — generated from gotchas.md by " \
           "`ruby scripts/guard_craft_index.rb --write`; edit rules THERE, never here -->",
    close: "<!-- /WEB3-GOTCHAS-INDEX -->" },
  # Sixth target, 2026-09-18. 23 items, 59 749 B = 58% of a 104 kB skill loaded on every CAD
  # session; the body was truncated after compaction, which is how the gallery rule it carried got
  # broken on 2026-09-10. Items carry suffixes (0a · 0b · 4a · 9b) and four sat out of order — the
  # move sorted them and never renumbered: the numbers are cited from the tracker, canon comments
  # and the memory corpus.
  { name:  "picogk",
    skill: File.join(ROOT, ".claude/skills/picogk/SKILL.md"),
    aux:   File.join(ROOT, ".claude/skills/picogk/gotchas.md"),
    floor: 23,
    open:  "<!-- PICOGK-GOTCHAS-INDEX:AUTO — generated from gotchas.md by " \
           "`ruby scripts/guard_craft_index.rb --write`; edit rules THERE, never here -->",
    close: "<!-- /PICOGK-GOTCHAS-INDEX -->" },
  # Seventh and eighth targets, 2026-09-18 — ONE skill, TWO scales, hence two rows (the header's
  # own prescription for a file with two independent sequences). §Critical Rules (0–10, cited from
  # the tracker and memory as «in-silico #9») and §When Modifying (25 bullets, UNNUMBERED before the
  # split, so the numbers were assigned on split day in the existing order — no citation could be
  # orphaned). Together 41.4 kB of a 58 kB skill; each citation must now name its section, which the
  # memory gate's AMBIG check enforces.
  { name:  "in-silico (Critical Rules)",
    skill: File.join(ROOT, ".claude/skills/in-silico/SKILL.md"),
    aux:   File.join(ROOT, ".claude/skills/in-silico/rules.md"),
    floor: 47,
    open:  "<!-- INSILICO-RULES-INDEX:AUTO — generated from rules.md by " \
           "`ruby scripts/guard_craft_index.rb --write`; edit rules THERE, never here -->",
    close: "<!-- /INSILICO-RULES-INDEX -->" },
  { name:  "in-silico (When Modifying)",
    skill: File.join(ROOT, ".claude/skills/in-silico/SKILL.md"),
    aux:   File.join(ROOT, ".claude/skills/in-silico/modifying.md"),
    floor: 25,
    open:  "<!-- INSILICO-MODIFYING-INDEX:AUTO — generated from modifying.md by " \
           "`ruby scripts/guard_craft_index.rb --write`; edit rules THERE, never here -->",
    close: "<!-- /INSILICO-MODIFYING-INDEX -->" },
  # Ninth and tenth targets, 2026-09-19 — ONE skill, TWO scales again. `deploy` was the heaviest
  # SKILL.md in the tree (142.6 kB) and no single section passed half of it: §Несучі інваріанти 43 %
  # and §Gotchas 46 %, 90 % together, loaded on every deploy session — the in-silico precedent, two
  # rows. The invariants were UNNUMBERED bullets, numbered on split day in the existing order; the
  # gotchas kept their numbers (`6a` included). Bare `deploy #N` is ambiguous from here on — the
  # memory gate's AMBIG check enforces naming the section.
  { name:  "deploy (Інваріанти)",
    skill: File.join(ROOT, ".claude/skills/deploy/SKILL.md"),
    aux:   File.join(ROOT, ".claude/skills/deploy/invariants.md"),
    floor: 28,
    open:  "<!-- DEPLOY-INVARIANTS-INDEX:AUTO — generated from invariants.md by " \
           "`ruby scripts/guard_craft_index.rb --write`; edit rules THERE, never here -->",
    close: "<!-- /DEPLOY-INVARIANTS-INDEX -->" },
  { name:  "deploy (Gotchas)",
    skill: File.join(ROOT, ".claude/skills/deploy/SKILL.md"),
    aux:   File.join(ROOT, ".claude/skills/deploy/gotchas.md"),
    floor: 29,
    open:  "<!-- DEPLOY-GOTCHAS-INDEX:AUTO — generated from gotchas.md by " \
           "`ruby scripts/guard_craft_index.rb --write`; edit rules THERE, never here -->",
    close: "<!-- /DEPLOY-GOTCHAS-INDEX -->" },
  # Eleventh target, 2026-09-19. §Hard-won gotchas was 50.7 kB = 73 % of a 70 kB skill — the
  # clean single-dominant case of the header's criterion. 45 UNNUMBERED bullets, numbered on split
  # day in the existing order, so no citation could be orphaned.
  { name:  "dependency-update",
    skill: File.join(ROOT, ".claude/skills/dependency-update/SKILL.md"),
    aux:   File.join(ROOT, ".claude/skills/dependency-update/gotchas.md"),
    floor: 46,
    open:  "<!-- DEPUPDATE-GOTCHAS-INDEX:AUTO — generated from gotchas.md by " \
           "`ruby scripts/guard_craft_index.rb --write`; edit rules THERE, never here -->",
    close: "<!-- /DEPUPDATE-GOTCHAS-INDEX -->" },
  # Split 2026-09-19 (DOC-T.111). The criterion held cleanly for both: §Gotchas was
  # 63.8 % of firmware and 92.2 % of telemetry-pipeline, and the numbers were already
  # cited from outside (CLAUDE.md «firmware-скіл #9» · «telemetry-pipeline #6»), so
  # the split kept them. Leads that were LABELS («Cold-TX deferral», «oracle_status
  # prefix») were widened in the source, per obligation 3.
  { name:  "firmware",
    skill: File.join(ROOT, ".claude/skills/firmware/SKILL.md"),
    aux:   File.join(ROOT, ".claude/skills/firmware/gotchas.md"),
    floor: 16,
    open:  "<!-- FIRMWARE-GOTCHAS-INDEX:AUTO — generated from gotchas.md by " \
           "`ruby scripts/guard_craft_index.rb --write`; edit rules THERE, never here -->",
    close: "<!-- /FIRMWARE-GOTCHAS-INDEX -->" },
  { name:  "telemetry-pipeline",
    skill: File.join(ROOT, ".claude/skills/telemetry-pipeline/SKILL.md"),
    aux:   File.join(ROOT, ".claude/skills/telemetry-pipeline/gotchas.md"),
    floor: 18,
    open:  "<!-- TELEMETRY-GOTCHAS-INDEX:AUTO — generated from gotchas.md by " \
           "`ruby scripts/guard_craft_index.rb --write`; edit rules THERE, never here -->",
    close: "<!-- /TELEMETRY-GOTCHAS-INDEX -->" },
  # 2026-10-09 (DOC-T.120) — ONE skill, TWO scales, the in-silico/deploy precedent. legal-business was
  # the heaviest AUTO-INVOKED artifact of the practice (80.5 kB, `memory_gate.sh --weight`) and the
  # skill of six section packages. §Межі чесності 30 % + §Доменні правила 23 % = 54 %; both were already
  # numbered and cited BY SECTION («Межі #14», «Доменні правила #6» — from RFQ headers and memory), so
  # the numbers stayed. The skill's form is deliberately INVERTED (honesty bounds FIRST): the §Межі
  # index stays the first section of the body — only the bodies moved.
  # floor 8 → 10 the same day: the two lessons of §«Хто на яке питання» (the tier lesson · the ІПК bound)
  # moved in as Доменні правила #9 · #10 when that section shed its STATE copies to their homes.
  { name:  "legal-business (Межі)",
    skill: File.join(ROOT, ".claude/skills/legal-business/SKILL.md"),
    aux:   File.join(ROOT, ".claude/skills/legal-business/bounds.md"),
    floor: 17,
    open:  "<!-- LEGAL-BOUNDS-INDEX:AUTO — generated from bounds.md by " \
           "`ruby scripts/guard_craft_index.rb --write`; edit rules THERE, never here -->",
    close: "<!-- /LEGAL-BOUNDS-INDEX -->" },
  { name:  "legal-business (Доменні правила)",
    skill: File.join(ROOT, ".claude/skills/legal-business/SKILL.md"),
    aux:   File.join(ROOT, ".claude/skills/legal-business/domain_rules.md"),
    floor: 10,
    open:  "<!-- LEGAL-DOMAIN-INDEX:AUTO — generated from domain_rules.md by " \
           "`ruby scripts/guard_craft_index.rb --write`; edit rules THERE, never here -->",
    close: "<!-- /LEGAL-DOMAIN-INDEX -->" },
  # 2026-10-08 (DOC-T.121) — the first target that is not a skill: the cementation PLAYBOOK grew
  # as an anthology (91.3 → 102.6 kB in two weeks), each session appending a dated paragraph. A
  # procedure, so a rule line must stand INSIDE the phase where it fires, not in one block at the
  # end — hence `section:`: ONE companion, ONE append-only scale across it, one index block per
  # `## <section>` of it. The adversary forms are a SECOND companion, not a section: they carry
  # their own scale, cited from memory as «форма (N)», and a brief consumes them whole.
  *{ "Шпаргалка" => 8, "Фаза 1" => 5, "Фаза 1 — пара" => 7, "Фаза 2" => 3, "Фаза 3" => 1,
     "Фаза 4" => 2, "Фаза 5" => 7, "Фаза 6" => 1, "Anti-patterns" => 14 }.map do |sec, floor|
    { name:    "item_cementation (#{sec})",
      skill:   File.join(ROOT, ".claude/prompts/item_cementation.md"),
      aux:     File.join(ROOT, ".claude/prompts/item_cementation_rules.md"),
      section: sec,
      floor:   floor,
      open:    "<!-- CEMENT-RULES-INDEX:#{sec}:AUTO — generated from item_cementation_rules.md by " \
               "`ruby scripts/guard_craft_index.rb --write`; edit rules THERE, never here -->",
      close:   "<!-- /CEMENT-RULES-INDEX:#{sec} -->" }
  end,
  { name:  "item_cementation (Адверсар)",
    skill: File.join(ROOT, ".claude/prompts/item_cementation.md"),
    aux:   File.join(ROOT, ".claude/prompts/item_cementation_adversary.md"),
    floor: 14,
    open:  "<!-- CEMENT-ADVERSARY-INDEX:AUTO — generated from item_cementation_adversary.md by " \
           "`ruby scripts/guard_craft_index.rb --write`; edit forms THERE, never here -->",
    close: "<!-- /CEMENT-ADVERSARY-INDEX -->" },
  # 2026-12-18 (DOC-T.133) — the tracker legend: bodies in a companion, one index block per paragraph of the
  # legend where its rules fire (the 10-08 form); ONE append-only scale across the companion.
  *{ "Мета" => 1, "WHO" => 3, "STAGE" => 3, "Заголовок" => 2, "Чекбокси" => 2, "Хроніка" => 1 }.map do |sec, floor|
    { name:    "00_07 legend (#{sec})",
      skill:   File.join(ROOT, "docs/00_07_Action_Plan_Tracker.md"),
      aux:     File.join(ROOT, ".claude/prompts/tracker_legend_rules.md"),
      section: sec,
      floor:   floor,
      open:    "<!-- LEGEND-INDEX:#{sec}:AUTO -->",
      close:   "<!-- /LEGEND-INDEX:#{sec} -->" }
  end
].freeze

# Curated constants — бамп кожної є ВИДИМОЮ правкою в git, як і решта порогів
# цього репо. ITEM_FLOOR тримає нумерацію append-only: зниклий номер валить
# гейт, бо на пункти вказують 65 цитат у 33 файлах, а `skill_item_check` ловить
# лише out-of-range, ніколи «номер існує й означає інше».
# (ITEM_FLOOR тепер живе в TARGETS[:floor] — по одному на скіл.)
# Нижче цього рядок індексу не може бути носієм — він стає ярликом. Міряємо
# СЛОВАМИ, не байтами: корпус двомовний, а кирилиця коштує 2 B/символ, тож
# байтовий поріг мовчки вимагав би від українських рядків бути коротшими.
WORD_FLOOR   = 8
LEAD_CEILING = 400   # B; виміряно 2026-09-08: медіана ліда 184 · p90 295 · max 364


def items(text)
  # Пункт = від маркера номера до наступного маркера номера (або кінця).
  text.split(/^(?=\d+[a-z]?[.)] )/).filter_map do |chunk|
    num = chunk[/\A(\d+[a-z]?)[.)] /, 1] or next nil
    # 🔴 Mask `**` INSIDE inline code spans before pairing (found 2026-08-22 while
    # reverse-engineering this file for a second split). A glob like `.claude/**`
    # is legal prose here, and its literal `**` was pairing as a bold delimiter —
    # shifting every subsequent pair in the chunk. Live cost, with --check GREEN:
    # item #1's true first reflex was invisible and its index line rendered as the
    # stump «— **, sharpened: …**». Masking (not stripping) keeps lead text intact.
    scan_src = chunk.gsub(/`[^`\n]*`/) { |m| m.gsub("**", "\u0000") }
    bolds = scan_src.scan(/\*\*(.+?)\*\*/m).flatten
                    .map { |s| s.gsub("\u0000", "**").gsub(/\s+/, " ").strip }
    lead = bolds.first.to_s.sub(/[.,;:]\z/, "")
    # 🔴 ПЕРШИЙ рефлекс — і це ВИМІРЯНО, а не вибрано за замовчуванням.
    # Проміжна редакція брала `.last`, боячись, що перший може бути ВІДКЛИКАНИЙ
    # (#36 справді прописує grep на заборонену форму й наприкінці сам себе
    # розвертає: та сама форма коректна на `status`-скані, тож такий гейт зламав
    # би money-recovery). Захист від НЕВИМІРЯНОЇ небезпеки поламав чотири
    # пункти: у цьому файлі пізніші рефлекси — не аменди, а ПІД-ФОРМИ іншого
    # раунду, тож #5/#23/#28/#29 діставали пару про щось інше, тобто індекс
    # виготовляв би «borrowed evidence» (#26) механічно, на етапі збірки.
    # Прямий вимір усіх пʼятьох мульти-рефлексних пунктів: `.first` збігається
    # з лідом у всіх, а #36 має рефлекс ОДИН — його відкликана порада живе в
    # прозі `(a)`, не в жирному `Reflex:`, тож селектор її не бачить у принципі.
    refs = bolds.select { |b| b =~ /\A(Reflex|Рефлекс)\b/ }
    # `Reflex, sharpened:` / `Рефлекс (звужено):` are live forms — a bare `:?` strip
    # left the connective behind, so the index carried «, sharpened: …» as its lead-in.
    # 🔴 The colon is MANDATORY, and that is a regression fixed the same day it
    # shipped. With `:?` optional the strip ate a fixed 24 chars whenever the
    # connective ran long — mid-word — and `frontend #1`, the most-cited item of
    # that skill, rendered as the stump «— **URABLE bucket in any of our…**».
    # Requiring the colon means a long form is left INTACT rather than truncated:
    # a lead-in that reads oddly is cheap, a mangled sentence is not.
    reflex = refs.first&.sub(/\A(Reflex|Рефлекс)\b[^:]{0,24}:\s*/, "")&.sub(/[.]\z/, "")
    { num:, lead:, reflex:, nrefs: refs.size }
  end
end

# Тіло розділу `## <name>` aux-файла (без заголовка), до наступного `## `; nil, якщо
# заголовка немає. Розділ дає ОДНОМУ компаньйонові кілька блоків індексу, кожен у тому
# місці процедури, де його правила спрацьовують (плейбук цементації, DOC-T.121).
def section_slice(text, name)
  lines = text.lines
  i = lines.index { _1.chomp == "## #{name}" } or return nil
  j = lines[(i + 1)..].index { _1.start_with?("## ") }
  lines[(i + 1)...(j ? i + 1 + j : lines.size)].join
end

def render(list, t)
  lines = list.map do |it|
    "#{it[:num]}. #{it[:lead]}"
  end
  [ t[:open], "", *lines, "", t[:close] ].join("\n")
end

ok = true
TARGETS.each do |t|
  unless File.exist?(t[:aux])
    warn "guard_craft_index ✗ — #{t[:name]}: aux file missing (#{t[:aux]}) — the index has no source"
    ok = false; next
  end
  aux_text = File.read(t[:aux])
  scope = t[:section] ? section_slice(aux_text, t[:section]) : aux_text
  unless scope
    warn "guard_craft_index ✗ — #{t[:name]}: section «## #{t[:section]}» not found in #{File.basename(t[:aux])}"
    ok = false; next
  end
  list  = items(scope)
  block = render(list, t)

  # ── guards ────────────────────────────────────────────────────────────────
  errs = []
  errs << "item count #{list.size} < floor #{t[:floor]} — a vanished number orphans its citations" if list.size < t[:floor]
  # Дублі — по ВСЬОМУ aux, не по розділу: номер є адресою в межах файла.
  dupes = items(aux_text).map { _1[:num] }.tally.select { |_, v| v > 1 }
  errs << "duplicate item numbers: #{dupes.keys.join(', ')}" if dupes.any?
  list.each do |it|
    # Порожній рефлекс = сам заголовок «Рефлекс:» стоїть УСЕРЕДИНІ жирного, а
    # речення — ЗА ним, тож носій не переїжджає в індекс узагалі. Втрата тиха
    # двічі: "" у Ruby truthy, тож render друкує порожній спан замість того щоб
    # пропустити рефлекс, а WORD_FLOOR нижче такий пункт не бачить — самого
    # ліда вистачає на поріг. Спіймано на #98 (seeds), де в індекс не доїхало
    # головне: «чи є в CI бодай один крок, що ЗАПУСКАЄ цей артефакт».
    if it[:reflex] == ""   # саме порожній РЯДОК; nil = рефлексу немає взагалі, і це законно
      errs << "item #{it[:num]}: bold Reflex span carries only its HEADER — the " \
              "reflex sentence sits OUTSIDE the `**…**`, so it never reaches the " \
              "index; widen the bold in #{File.basename(t[:aux])}"
    end
    next if it[:lead].to_s.split.size >= WORD_FLOOR
    errs << "item #{it[:num]} renders as a LABEL, not a carrier: «#{it[:lead]}» " \
            "(< #{WORD_FLOOR} words) — widen the bolded lead in #{File.basename(t[:aux])}, not here"
  end

# ⛔ СТЕЛЯ — відсутня симетрична половина, і її відсутність ВИМІРЯНО (2026-09-08):
# `WORD_FLOOR` штовхає рядок РОСТИ й не тримає його ніде, тож індекс дійшов до
# 53 kB при задекларованих у цій же шапці «5–13% від тіла» — 13.6%, за межею
# власної норми. Це `guard-craft` #150 у чистому вигляді: гейт, що ВИМАГАЄ
# запису, сам його роздуває, і стеля мусить жити в ТОМУ САМОМУ гейті.
# ⚠️ Судить РОЗМІР, ніколи ЗМІСТ — довгий лід не є гіршим лідом, він є лідом,
# що зʼїв бюджет сусідів у файлі, який вантажиться ЩОСЕСІЇ.
list.each do |it|
  next if it[:lead].to_s.bytesize <= LEAD_CEILING

  errs << "item #{it[:num]}: lead is #{it[:lead].to_s.bytesize} B, ceiling #{LEAD_CEILING} B — " \
          "the index loads EVERY session; move the detail into the body in " \
          "#{File.basename(t[:aux])} and keep the lead a carrier, not a paragraph"
end

  # ⚠️ ПІДЛОГА ЛОВИТЬ КОРОТКІСТЬ, НЕ АБСТРАКТНІСТЬ, і це названо, а не сховано:
  # пункт може мати 20 слів чистої логіки й однаково не спинити нікого (#22, #24
  # — кандидати саме такі). Механічної перевірки на «чи цей рядок стріляє» не
  # існує; підлога необхідна, але не достатня, і другий контур тут — читання.
  multi = list.select { it[:nrefs].to_i > 1 }
  unless multi.empty?
    warn "  ℹ️ #{t[:name]}: multi-Reflex items (index carries the FIRST — the one paired with the lead): " +
         multi.map { "##{_1[:num]}×#{_1[:nrefs]}" }.join(" ")
    warn "     Verify by reading whenever a NEW reflex is added to one of these: if a later"
    warn "     one ever SUPERSEDES the first rather than adding a sub-shape, the index would"
    warn "     keep carrying the withdrawn advice — measured today as not the case for any."
  end

  src = File.read(t[:skill])
  i = src.index(t[:open])
  j = src.index(t[:close])

  if ARGV.include?("--write")
    if errs.any?
      warn "guard_craft_index ✗ — refusing to write #{t[:name]}:\n  #{errs.join("\n  ")}"
      ok = false; next
    end
    unless i && j
      warn "guard_craft_index ✗ — #{t[:name]}: markers not found in #{File.basename(t[:skill])} — place them first"
      ok = false; next
    end
    File.write(t[:skill], src[0...i] + block + src[(j + t[:close].length)..])
    puts "wrote #{list.size} index lines (#{block.bytesize} B) into #{t[:name]}/#{File.basename(t[:skill])}"
    next
  end

  # --check (default)
  if errs.any?
    warn "guard_craft_index ✗ — #{t[:name]}: #{errs.size} problem(s):"
    errs.each { |e| warn "  · #{e}" }
    ok = false; next
  end
  unless i && j
    warn "guard_craft_index ✗ — #{t[:name]}: #{File.basename(t[:skill])} carries no index block (markers absent)"
    ok = false; next
  end
  if src[i..(j + t[:close].length - 1)] == block
    puts "guard_craft_index ✓ — #{t[:name]}: index matches #{File.basename(t[:aux])} (#{list.size} items, floor #{t[:floor]})"
  else
    warn "guard_craft_index ✗ — #{t[:name]}: index has DRIFTED from #{File.basename(t[:aux])}"
    warn "  Regenerate: ruby scripts/guard_craft_index.rb --write"
    warn "  (if you edited the index by hand, move the edit into #{File.basename(t[:aux])} — it is the source)"
    ok = false
  end
end

# 🔴 Пункт компаньйона з розділами, що лежить поза КОЖНИМ оголошеним розділом, не рендерить
# жоден блок — правило тихо випадає з процедури при зелених рядках вище (кожен судить СВІЙ
# розділ). Тож судиться покриття файла цілком: номери файла мінус номери всіх його розділів.
TARGETS.select { _1[:section] }.group_by { _1[:aux] }.each do |aux, rows|
  next unless File.exist?(aux)

  text = File.read(aux)
  covered = rows.flat_map { |r| (s = section_slice(text, r[:section])) ? items(s).map { _1[:num] } : [] }
  stray = items(text).map { _1[:num] } - covered
  next if stray.empty?

  warn "guard_craft_index ✗ — #{File.basename(aux)}: item(s) #{stray.join(', ')} sit outside every " \
       "declared section — no index block renders them; move each under its `## <section>`"
  ok = false
end

# 🔴 ДВІ СТЕЛІ ХАРНЕСУ, на яких носій мовчить сам (DOC-T.123; норма — `00_05 §2`, прилад —
# `scripts/skill_tier_probe.rb`). (1) Після компакції повертається лише ГОЛОВА тіла SKILL.md
# (документовано «5,000 tokens», виміряно ≈19.9 тис. символів, і лише для вже викликаних
# скілів): індекс, що закінчується за нею, після компакції не існує, а компаньйон, якого
# голова не називає, — теж. (2) Список скілів показує з `description` + `when_to_use` лише
# перші 1 535 символів: хвіст, де стоять приклади-тригери, до моделі не доходить. Зріз —
# константа ХАРНЕСУ, не наша; HEAD_CHARS узято з запасом під зміряним, і зміниться харнес —
# переміряй приладом, а не підганяй число. ⚠️ Стеля осей: вони бачать позицію, а не те, чи
# голова несе ПОТРІБНЕ, — прозові носії поза індексами судить читання.
HEAD_CHARS    = 19_500
LISTING_CHARS = 1_535
skill_body = ->(f) { File.read(f).sub(/\A---\n.*?\n---\n/m, "") }
TARGETS.each do |t|
  skill_dir = File.dirname(t[:skill])
  next unless skill_dir.include?("/.claude/skills/")

  if File.basename(t[:skill]) == "SKILL.md"
    body = skill_body.(t[:skill])
    j = body.index(t[:close])
    if j && j + t[:close].length > HEAD_CHARS
      warn "guard_craft_index ✗ — #{t[:name]}: the index block ends at body char #{j + t[:close].length}, past the " \
           "#{HEAD_CHARS} that survive compaction — move it up (`ruby scripts/skill_tier_probe.rb --reorder`)"
      ok = false
    end
    named = File.basename(t[:aux])
  else
    body = skill_body.(File.join(skill_dir, "SKILL.md")) # the index lives in a companion (ssot-maintenance)
    named = File.basename(t[:skill])
  end
  at = body.index(named)
  next if at && at <= HEAD_CHARS

  warn "guard_craft_index ✗ — #{t[:name]}: SKILL.md names #{named} #{at ? "first at body char #{at}" : "nowhere"} — " \
       "after compaction nothing in its head points at the companion"
  ok = false
end
Dir[File.join(ROOT, ".claude/skills/*/SKILL.md")].each do |f|
  fm = File.read(f)[/\A---\n(.*?)\n---/m, 1] or next
  y = YAML.safe_load(fm)
  n = "#{y["description"]}#{y["when_to_use"]}".length
  next if n <= LISTING_CHARS

  warn "guard_craft_index ✗ — #{y["name"]}: description + when_to_use = #{n} chars; the skill listing shows " \
       "#{LISTING_CHARS} and cuts the rest — put the use case, examples and «NOT this skill» first"
  ok = false
end
exit(ok ? 0 : 1)

#!/usr/bin/env ruby
# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

#
# scripts/docs_band.rb — ПОВНА локальна смуга `CI · Docs` (OPS.25).
#
# ЧОМУ ВОНА ІСНУЄ. `scripts/docs_check.rb` ганяє ДВА кроки джоби `docs_check`
# (`docs:check_refs` + `tracker:check`) за 0.3 с — і цього досить рівно доти,
# доки читач не прочитає його зелене як вердикт про СМУГУ. Саме так `main`
# ставав червоним тричі; вимір щоразу був чесний, просто міряв меншу множину,
# ніж читач вирішив. Клас-дім — памʼять `feedback_measurement_substitution`
# («цитуй гейт лише на класі, який він реально ловить»).
#
# ПЕРЕЛІК КРОКІВ НЕ ХАРДКОДИТЬСЯ — він читається з `.github/workflows/docs.yml`
# (`jobs.docs_check.steps[].run`). Список-за-прикладом протухає за побудовою
# (DOC-T.64), а сторож, що виводить множину з того самого джерела, яким її
# визначає CI, розійтися з нею не може.
#
# NOT-RUN ⊥ FAILED — класифікація ДО запуску, НЕ з exit-коду.
# Виміряно: 127 віддає лише відсутній БІНАРНИК; відсутній гем, невідповідний
# мажор Ruby, скрипт, що не парситься, `LoadError -- rake` — усі дають **1**,
# байт-у-байт як справжнє порушення. Тож придатність кожного кроку
# перевіряється пробою ФІЧІ, якої він потребує (резолв інтерпретатора →
# `ruby -c` над самим файлом → `bundle check` для bundle-залежних), а exit-код
# читається лише як PASS/FAIL. Це припис `ssot-maintenance` §Guard-craft #47:
# вартовий питає не «чи бінарник існує», а «чи він здатен виконати ЦЮ перевірку».
#
# ⛔ ОГОЛОШЕНІ СТЕЛІ (гейт без названої стелі перетворює зелене на «не перевірено»):
#   1. NOT-RUN детектується на МЕЖІ кроку, ніколи ВСЕРЕДИНІ. Крок, що стартував,
#      зробив половину перевірок і вмер, для смуги виглядає як FAIL — а якщо він
#      сам ковтає власну непридатність, то й як PASS. Це не лікується звідси:
#      ліхтар усередині кроку — обовʼязок самого кроку.
#   2. 🔴 `spdx_headers.rb` та інвентар `vendor/` перелічують файли через
#      `git ls-files`, тобто через ІНДЕКС. Новий, ще не `git add`-нутий файл для
#      них НЕВИДИМИЙ — і саме таким був інцидент 2026-08-09. Тому смуга ВИМАГАЄ,
#      щоб робоче дерево не мало untracked-файлів, які вони судять, і червоніє,
#      якщо має: інакше вона друкує зелене на дереві, яке покладе CI.
#   3. ✅ **[TEST.15] Знято 2026-08-13:** `bin/rspec`-крок БІЛЬШЕ не чіпає
#      локальний `coverage/` — `COVERAGE=0` тепер вимикає сам ЗАПИС (SimpleCov
#      не стартує), а не лише поріг. Доти ця стеля стояла тут як данність, і
#      разом із двома іншими домами того ж речення описувала дефект замість
#      лікувати його. Смуга сама це й стереже — див. перевірку відбитка нижче.
#   4. Смуга виконує довільні `run:`-рядки з `docs.yml`. На своїй гілці це те
#      саме, що набрати їх руками; на ЧУЖІЙ — ні. Не ганяй її на неперевіреному
#      діфі workflow.
#   5. Кроки біжать РАЗОМ (`JOBS` потоків), тож тримається це на властивості, якої смуга не міряє: жоден крок не пише в
#      робоче дерево (виняток — `spec/examples.txt` rspec-кроків: поза git і під замком rspec-core), самотести — у `mktemp` (того дня один писав і в справжній індекс, самотест bash-guard; переведено у
#      власне репо). Крок, що писатиме в дерево, дасть сусідові випадкове червоне; підозрюєш — `DOCS_BAND_JOBS=1`. CI
#      ганяє ті самі кроки по одному.
#
# Usage:
#   ruby scripts/docs_band.rb           # повна смуга (~2 хв; стільки йде найдовший крок)
#   ruby scripts/docs_band.rb --list    # лише перелік кроків + придатність
#   DOCS_BAND_JOBS=1 ruby scripts/docs_band.rb   # по одному, як у CI
#

require "etc"
require "yaml"
require "shellwords"
require_relative "spdx_headers"

ROOT = File.expand_path("..", __dir__)
WORKFLOW = File.join(ROOT, ".github", "workflows", "docs.yml")
JOB = "docs_check"

# ── перелік кроків із CI-джерела ─────────────────────────────────────────────
# ⚠️ Ключ `on:` у GitHub-YAML парситься як TrueClass (YAML 1.1 «Norway»), тож
# ніколи не адресуй тригери рядком "on" — тут ми читаємо лише `jobs`.
def band_steps
  doc = YAML.load_file(WORKFLOW, aliases: true)
  job = doc.dig("jobs", JOB) or abort("docs_band: у #{WORKFLOW} немає джоби `#{JOB}`")
  steps = job.fetch("steps").select { |s| s["run"] }
  abort("docs_band: джоба `#{JOB}` не має жодного run-кроку — парсер зламався") if steps.empty?
  steps
end

# ── придатність: проба ФІЧІ, не наявності ───────────────────────────────────
BUNDLE_CMDS = %w[bin/rails bin/rspec bundle].freeze

def bundle_ok?
  @bundle_ok = system("bundle", "check", out: File::NULL, err: File::NULL) if @bundle_ok.nil?
  @bundle_ok
end

# Повертає nil, якщо крок придатний; інакше — рядок-причину NOT-RUN.
def unfit_reason(cmd)
  # ENV-префікси (`COVERAGE=0 bin/rspec …`) не є командою.
  words = Shellwords.split(cmd.lines.first.to_s.strip)
  words.shift while words.first&.match?(/\A[A-Z_][A-Z0-9_]*=/)
  bin = words.first
  return "порожній крок" if bin.nil?

  exe = bin.include?("/") ? File.join(ROOT, bin) : bin
  if bin.include?("/")
    return "немає файлу #{bin}" unless File.exist?(exe)
  else
    return "бінарник `#{bin}` не резолвиться" unless system("command", "-v", bin, out: File::NULL, err: File::NULL) ||
                                                    system("sh", "-c", "command -v #{bin.shellescape}", out: File::NULL, err: File::NULL)
  end

  # ruby-скрипт: чи ЦЕЙ інтерпретатор його розбирає (той самий клас, що DOC-T.64:
  # «ruby є, але не той» — PATH на знятий gemset давав macOS 2.6).
  if bin == "ruby" && (script = words[1]) && File.exist?(File.join(ROOT, script))
    ok = system("ruby", "-c", File.join(ROOT, script), out: File::NULL, err: File::NULL)
    return "ruby не парсить #{script} (не той інтерпретатор?)" unless ok
  end

  return "bundle check провалився (гемів немає)" if BUNDLE_CMDS.include?(bin) && !bundle_ok?

  nil
end

# ── ліхтар дерева: untracked ламає spdx-крок мовчки (стеля 2) ───────────────
# Теки бере з карти самого SPDX-гейта — свій перелік відставав рівно на міграціях, — і додає ті,
# що їх читають решта кроків. Джерело чи маніфест пакета в теці, якої карта не знає, той гейт
# червонить теж, тож про них питають сам гейт. `-z`, бо інакше git друкує шлях із кирилицею в лапках.
IN_SCOPE = (SpdxHeaders::ALLOW.map(&:first) + %w[docs/ .claude/ .github/ vendor/]).freeze

def untracked_in_scope
  out = IO.popen([ "git", "-C", ROOT, "ls-files", "-z", "--others", "--exclude-standard" ], &:read)
  # git мовчки віддає порожньо при `dubious ownership` — порожній перелік тоді
  # означав би «untracked немає», тобто ліхтар світив би зелене на власній сліпоті.
  abort("docs_band: `git ls-files --others` провалився — ліхтар untracked сліпий") unless $?.success?

  out.split("\0").select do |f|
    f.start_with?(*IN_SCOPE) || SpdxHeaders.unclassified?(f) || SpdxHeaders::MANIFEST_LICENCE_RE.key?(File.basename(f))
  end
end

unknown = ARGV - [ "--list" ]
abort("docs_band: не знаю «#{unknown.join(' ')}» — є лише --list; повна смуга — без ключів") if unknown.any?

steps = band_steps
list_only = ARGV.include?("--list")

puts "смуга `CI · Docs` — #{steps.size} run-кроків із #{File.basename(WORKFLOW)} (джоба `#{JOB}`)"

untracked = untracked_in_scope
unless untracked.empty?
  warn "\n::error::docs_band: #{untracked.size} untracked-файл(ів) — кроки, що читають індекс (`spdx_headers`, інвентар `vendor/`), їх НЕ ПОБАЧАТЬ"
  untracked.first(10).each { |f| warn "  ? #{f}" }
  warn "  `git add` їх перед смугою, інакше вона зелена на дереві, яке покладе CI (стеля 2 в шапці)."
  warn "  ⚠️ Крім ТЕПЛОГО виходу фонового обчислення (кеш, який ще пишеться; in-silico §When Modifying #21) і ЧУЖОГО файла"
  warn "     сусідньої сесії (`git add` поклав би його у твій коміт) — їх не стейджать, а смуга йде в чистому worktree:"
  warn "     `git worktree add --detach <tmp> HEAD && git diff --binary HEAD -- <свої шляхи> | git -C <tmp> apply --index`"
  warn "     (сусідка в дереві — лише СВОЇ шляхи: повний `git diff HEAD` повіз би й її ханки; але СПІЛЬНИЙ файл із її ханками"
  warn "     так не відділити — спершу закоміть своє блобом від HEAD (00_08 §6) і жени на голому HEAD),"
  warn "     там `ruby scripts/docs_band.rb`, потім `git worktree remove --force <tmp>` (untracked туди не потрапляє за побудовою)."
  warn "     (`--index` — бо без нього НОВІ файли діфу лягають у worktree untracked, і ця сама відмова повторюється вже там.)"
  exit 1 unless list_only
end

# [TEST.15] НОСІЙ правила «смуга не торкається спільного звіту покриття».
# Правило мало ТРИ доми (шапка цього файлу · `rails_helper` · `04_06 §B.3`) і
# жодного інструмента: `COVERAGE=0` вимикав ГЕЙТ, а не ЗАПИС, тож rspec-крок
# смуги писав у той самий `coverage/.resultset.json`, що й повна сюїта. Симптом
# колізії (`0 failures` + `EXIT=2` + усі групи по 0.0 %) читається як «я зламав
# покриття», тому крав сесію чотири рази. Корінь знято в `spec/spec_helper.rb`
# (SimpleCov не стартує при `COVERAGE=0`); ця перевірка стереже, щоб він не
# повернувся мовчки — регресія тут не має ВЛАСНОГО симптому, вона лише робить
# НАСТУПНИЙ прогін сюїти хибно-червоним.
# ⊕ Дискримінатор (2026-09-02, після другого рецидиву «сюїта у фоні + смуга»):
# запис у ВІКНІ rspec-кроку смуги = регресія (exit 1); поза ним = сторонній
# писач — паралельна повна сюїта на цьому ж дереві, якій смуга не шкодить
# (`COVERAGE=0` не пише) — тож попередження, не вирок. Доти чужий запис
# читався як регресія TEST.15 і посилав шукати лік у `spec_helper`.
RESULTSET = File.join(__dir__, "..", "coverage", ".resultset.json")
coverage_fingerprint = -> { File.exist?(RESULTSET) ? [ File.size(RESULTSET), File.mtime(RESULTSET) ] : nil }
coverage_before = coverage_fingerprint.call
rspec_windows = []

if list_only
  steps.each_with_index do |s, i|
    cmd = s["run"].strip
    reason = unfit_reason(cmd)
    printf("%2d. %-64s %s\n", i + 1, (s["name"] || cmd.lines.first.strip)[0, 62], reason ? "NOT-RUN — #{reason}" : "готовий")
  end
  exit 0
end

JOBS = Integer(ENV.fetch("DOCS_BAND_JOBS", (Etc.nprocessors / 2).clamp(1, 6)))

# Черга — з кінця переліку: там найдовший самотест, і почавши з нього, смуга не чекає його наодинці. Рядок друкується,
# щойно крок закінчив, тож порядок рядків — порядок фінішу, а номер — місце в `docs.yml`.
queue = Queue.new
steps.each_with_index.to_a.reverse_each { |step| queue << step }
queue.close
results = Array.new(steps.size)
printing = Mutex.new
# rspec-кроки — по одному, з обережності: бази вони не торкаються (`spec_helper`, без Rails), спільний у них лише
# `spec/examples.txt`, і на нього rspec-core сам бере замок.
rspec_turn = Mutex.new
bundle_ok? # один раз до потоків

Array.new(JOBS) do
  Thread.new do
    while (step, i = queue.pop)
      cmd = step["run"].strip
      name = (step["name"] || cmd.lines.first.strip)[0, 62]
      if (reason = unfit_reason(cmd))
        results[i] = [ :not_run, name, reason ]
        printing.synchronize { printf("%2d. %-64s NOT-RUN\n    ↳ %s\n", i + 1, name, reason) }
        next
      end

      seconds = nil
      run = lambda do
        t0 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        wall0 = Time.now
        ok = system(cmd, chdir: ROOT, out: File::NULL, err: File::NULL)
        seconds = Process.clock_gettime(Process::CLOCK_MONOTONIC) - t0
        rspec_windows << (wall0..Time.now) if cmd.include?("rspec")
        ok
      end
      ok = cmd.include?("rspec") ? rspec_turn.synchronize(&run) : run.call
      results[i] = [ ok ? :pass : :fail, name, cmd ]
      printing.synchronize { printf("%2d. %-64s %-7s %6dms\n", i + 1, name, ok ? "PASS" : "FAIL", (seconds * 1000).round) }
    end
  end.tap { |worker| worker.report_on_exception = false }
end.each(&:join)

# [TEST.15] Звіт покриття мусить бути НЕЗАЙМАНИЙ після смуги.
# ⚠️ Стеля дискримінатора: last-write-wins — власна регресія у вікні rspec-кроку, перекрита
# пізнішим стороннім записом поза вікном, читається як «сторонній» (warning). Зате поява
# ФАЙЛУ там, де його не було (свіжий клон, `rm -rf coverage`), — теж запис, і судиться так само:
# `coverage_before == nil` не є пропуском. CI цю перевірку не ганяє (docs.yml не викликає
# смугу) — носій TEST.15 локальний за побудовою, і це записано в шапці.
coverage_after = coverage_fingerprint.call
written_at = coverage_after && File.mtime(RESULTSET)
resultset_changed = coverage_after && coverage_after != coverage_before
if resultset_changed && rspec_windows.none? { |w| w.cover?(written_at) }
  warn "\n::warning::docs_band: `coverage/.resultset.json` змінив СТОРОННІЙ процес (#{written_at.strftime('%H:%M:%S')},"
  warn "  поза вікнами rspec-кроків смуги) — паралельна повна сюїта на цьому ж дереві. Вердикт смуги"
  warn "  чинний, тій сюїті смуга не зашкодила (`COVERAGE=0` не пише); наступного разу — не поруч."
elsif resultset_changed
  warn "\n::error::docs_band: rspec-крок смуги ПЕРЕЗАПИСАВ `coverage/.resultset.json`"
  warn "  (або паралельна сюїта завершилась саме у вікні цього кроку — прожени смугу наодинці)."
  warn "  Це регресія TEST.15: `COVERAGE=0` мусить вимикати ЗАПИС, не лише поріг."
  warn "  Наслідок не тут, а в НАСТУПНОМУ прогоні повної сюїти — вона впаде з"
  warn "  `0 failures` + EXIT=2 і всіма групами по 0.0 %, і це читається як зламане"
  warn "  покриття, а не як колізія. Дім ліку — `spec/spec_helper.rb` (SimpleCov.start)."
  exit 1
end

failed  = results.select { |r| r[0] == :fail }
not_run = results.select { |r| r[0] == :not_run }

puts
if failed.empty? && not_run.empty?
  puts "✅ смуга зелена — #{results.size}/#{steps.size} кроків ВИКОНАЛИСЬ і пройшли"
  exit 0
end

# Порожній набір знахідок = «чисто» ЛИШЕ якщо кожна перевірка виконалась
# (§Guard-craft #47). Тому NOT-RUN червонить нарівні з FAIL.
failed.each  { |_, name, cmd| warn "::error::FAIL    #{name}\n          → #{cmd.lines.first.strip}" }
not_run.each { |_, name, why| warn "::error::NOT-RUN #{name}\n          → #{why} (перевірка НЕ бігла — це не «чисто»)" }
warn "\nсмуга ЧЕРВОНА: #{failed.size} впало · #{not_run.size} не бігло · #{results.count { |r| r[0] == :pass }} пройшло"
exit 1

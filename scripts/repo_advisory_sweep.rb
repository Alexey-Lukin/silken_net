#!/usr/bin/env ruby
# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

# Свіп repo-рівневих GHSA по Gemfile.lock — ЗВІТ, не гейт [OPS.22 · скіл `dependency-update` #60].
#
# 🔑 НАВІЩО. Dependabot читає глобальну базу GitHub, `bundler-audit` — ruby-advisory-db, а GHSA,
# який мейнтейнер опублікував у ВЛАСНОМУ репо, не живе в жодній, доки його не переглянуть. Тож
# «нуль алертів» — твердження про базу, не про лок. Цей скрипт іде за кожним гемом локу в його
# GitHub-репо (з метаданих rubygems), читає опубліковані repo-GHSA і каже, чи наша версія в
# діапазоні; кожен хіт звіряє з глобальною базою (`advisories/<GHSA>` — 404 означає, що
# Dependabot про нього не скаже, доки GHSA не переглянуть у глобальну базу). Доти свіп щонайменше
# тричі писали наново в scratchpad (10-16; 12-09 — по бампнутих гемах; 12-13 — по всьому локу).
#
# ⚠️ ОГОЛОШЕНІ СТЕЛІ — читати разом із результатом:
#   · лише ОПУБЛІКОВАНІ GHSA: відомий з changelog, але ще не опублікований (yard, 12-09) не видно;
#   · лише геми з GitHub-репо в метаданих rubygems (без нього — друкуються поіменно, не судяться);
#     адреса — перший кандидат, що відповів: `github.com/<o>/<r>`, далі `<o>.github.io/<r>` (метадані
#     переїхалих репо застарівають — `sidekiq-scheduler` 12-13 вів у 404);
#   · вердикт «у діапазоні» — не «досяжно»: досяжність на нашому шляху судить читання коду,
#     а карантин релізу вона знімає лише тоді, коли шлях досяжний (#4);
#   · мережа: rubygems API + `gh api` (автентифікований `gh` обовʼязковий). Збій запиту НЕ стає
#     чистим результатом: гем чи репо, яких не вдалося прочитати, і GHSA, чию присутність у
#     глобальній базі не встановлено (не 200 і не 404), друкуються як «НЕ ПЕРЕВІРЕНО», вихід 1;
#   · кеш відповідей живе CACHE_TTL у tmp — новий GHSA, опублікований за цей час, не видно;
#     `--fresh` чистить кеш (перед проходом, що приймає рішення, — обовʼязково);
#   · діапазон вільним текстом («<= 2.2.0 (guard …)») не судиться — друкується для читання очима.
#
# Форми діапазону, на яких спотикались чернетки (усі пінить `--selftest`): повний діапазон
# («>= 3.1.0, <= 3.7.0») · голий нижній край із межею лише в `patched_versions` · `patched_versions`
# із власним оператором («>= 3.2.0» — парсити число, не поле) · вільний текст у діапазоні (не
# «поза діапазоном», а «не розібрано») · платформний суфікс версії в локу · кома як «АБО»: перелік
# точних версій, кілька верхніх меж чи кілька виправлених — по одній на гілку випуску. І форми
# рядка пакета: екосистема порожня чи «gem», імʼя з великої літери, порожнє чи невідоме локу.
#
#   ruby scripts/repo_advisory_sweep.rb                 # чинний Gemfile.lock
#   ruby scripts/repo_advisory_sweep.rb <lock>          # будь-який лок (кеш відповідей — у tmp)
#   ruby scripts/repo_advisory_sweep.rb --control       # позитивний контроль: лок до проходу 12-09
#   ruby scripts/repo_advisory_sweep.rb --selftest      # офлайн: розбір діапазонів і локу
#   … --fresh                                           # до будь-якого режиму: спершу зчистити кеш
require "json"
require "open3"
require "fileutils"
require "net/http"
require "tmpdir"

ROOT = File.expand_path("..", __dir__)
CACHE = File.join(Dir.tmpdir, "silken_repo_advisory_cache")
CACHE_TTL = 6 * 3600 # с
$stdout.sync = true # рядок вердикту в stderr не мусить вклинюватись посеред списку
# Лок до проходу 12-09: на ньому свіп мусить знайти rubyzip і crass (обидва — repo-GHSA поза
# глобальною базою на той день). Нуль тут — сліпота приладу, не чистий лок.
CONTROL_REV = "aa2bcff10^"
CONTROL_MUST_FIND = %w[GHSA-8r6w-687c-6m4x GHSA-cpc4-vxpc-8mf7].freeze
PLATFORM_SUFFIX = /-(x86_64|aarch64|arm64|arm|x64|java|universal|mingw|mswin|i686|riscv64).*\z/

# Специфікації секції GEM: рівно 4 пробіли відступу, «name (version[-platform])».
def lock_specs(text)
  specs = {}
  in_gem = false
  text.each_line do |line|
    in_gem = true if line.start_with?("GEM")
    in_gem = false if in_gem && line.match?(/\A[A-Z]/) && !line.start_with?("GEM")
    next unless in_gem && (m = line.match(/\A {4}([A-Za-z0-9_.-]+) \(([^)]+)\)\s*\z/))

    specs[m[1]] = m[2].sub(PLATFORM_SUFFIX, "")
  end
  specs
end

def versions_in(field)
  field.to_s.scan(/\d+(?:\.[0-9A-Za-z]+)*/).map { |num| Gem::Version.new(num) }
end

# Чи версія в діапазоні GHSA: true · false · :unparsed (діапазон, який не розібрано, — не «поза
# діапазоном»).
def in_range?(version, range, patched)
  v = Gem::Version.new(version)
  # Межі ділить кома або пробіл перед оператором («>=3.1.0 <3.1.5»); префікс `v` — частина письма, не версії.
  conds = range.to_s.split(",").flat_map { |c| c.strip.split(/\s+(?=[<>=])/) }.reject(&:empty?)
  parsed = conds.map { |c| c.match(/\A(<=|>=|<|>|=)?\s*v?(\d+(?:\.(?![xX](?:\.|\z))[0-9A-Za-z]+)*)\z/)&.captures }
  return :unparsed if parsed.empty? || parsed.any?(&:nil?)

  met = parsed.map do |op, num|
    bound = Gem::Version.new(num)
    { "<" => v < bound, "<=" => v <= bound, ">" => v > bound, ">=" => v >= bound }.fetch(op, v == bound)
  end
  sides = parsed.map { |op, _| (op || "=")[0] }
  return met.any? if sides.all?("=")
  return false if met.none?

  unless met.all?
    # Кома — «І» лише в парі «низ, верх»; дві межі одного боку — це дві гілки випуску, і версію,
    # що лягла не в усі, судять очі.
    pair = sides.none?("=") && sides.uniq == sides
    return pair ? false : :unparsed
  end
  return true if sides.include?("<")

  # Голий нижній край: верх дають виправлені версії, по одній на гілку випуску.
  fixed = versions_in(patched)
  return true if fixed.empty? || v < fixed.min

  v >= fixed.max ? false : :unparsed
end

# Екосистему й імʼя пакета мейнтейнер пише від руки (порожньо, «gem», «Rack», «com-protobuf»), тож
# рядок відкидає лише НАЗВАНЕ чуже — інша екосистема чи інший гем того самого лока: невпізнане
# написання мусить дійти до розбору, а не зникнути зі звіту.
FOREIGN_ECOSYSTEMS = %w[actions c++ composer erlang go maven npm nuget pecl pip pub rust swift].freeze

def about_gem?(package, gem, locked)
  return false if FOREIGN_ECOSYSTEMS.include?(package["ecosystem"].to_s.downcase)

  name = package["name"].to_s
  name.casecmp?(gem) || locked.none? { |other| name.casecmp?(other) }
end

def cached(key)
  FileUtils.mkdir_p(CACHE)
  # Ключ несе дані з мережі (адреса репо з метаданих rubygems), тож імʼя файлу — лише базове: `gsub` вирізає
  # роздільники, а `File.basename` робить цей інваріант явним і для сканера (CodeQL `rb/path-injection`).
  path = File.join(CACHE, File.basename("#{key.gsub(/[^A-Za-z0-9_.-]/, '_')}.json"))
  return JSON.parse(File.read(path)) if File.exist?(path) && Time.now - File.mtime(path) < CACHE_TTL

  value = yield # виняток не кешується: збій мусить повторитись, а не стати відповіддю
  File.write(path, JSON.dump(value))
  value
end

# Кандидати адреси репо з URI метаданих, у порядку довіри: явний github.com, тоді сторінки github.io.
def repo_candidates(uris)
  direct = uris.filter_map { |u| u[%r{github\.com/([^/\s#?]+/[^/\s#?]+)}, 1]&.delete_suffix(".git") }
  pages = uris.filter_map { |u| (m = u.match(%r{//([^./\s]+)\.github\.io/([^/\s#?]+)})) && "#{m[1]}/#{m[2]}" }
  (direct + pages).uniq
end

def repos_of(gem)
  cached("gems_#{gem}") do
    meta = JSON.parse(Net::HTTP.get(URI("https://rubygems.org/api/v1/gems/#{gem}.json")))
    { "repos" => repo_candidates(%w[source_code_uri homepage_uri bug_tracker_uri changelog_uri].filter_map { |k| meta[k] }) }
  end["repos"]
end

# Перший кандидат, що відповів; збій — лише коли не відповів жоден.
def advisories(repos)
  errors = repos.map do |repo|
    found = cached("adv_#{repo}") do
      out, err, status = Open3.capture3("gh", "api", "--paginate", "repos/#{repo}/security-advisories?per_page=100")
      raise IOError, err.lines.first.to_s.strip unless status.success?

      JSON.parse(out.gsub("][", ","))
    end
    return found
  rescue IOError => e
    "#{repo}: #{e.message}"
  end
  raise IOError, errors.join("; ")
end

# :present · :absent (рівно HTTP 404) · :unknown (будь-який інший збій — не «сліпий»).
def global_db(ghsa)
  _out, err, status = Open3.capture3("gh", "api", "advisories/#{ghsa}", "--silent")
  return :present if status.success?

  err.include?("HTTP 404") ? :absent : :unknown
end

def sweep(lock_text)
  specs = lock_specs(lock_text)
  abort "лок не розібрано — 0 специфікацій" if specs.empty?

  no_repo = []
  failed = []
  hits = []
  specs.each do |gem, version|
    begin
      repos = repos_of(gem)
      next no_repo << gem if repos.empty?

      advs = advisories(repos)
    rescue IOError, JSON::ParserError, SystemCallError, SocketError, Timeout::Error => e
      next failed << "#{gem} (#{e.message[0, 60]})"
    end
    advs.each do |adv|
      next if adv["state"] && adv["state"] != "published"

      Array(adv["vulnerabilities"]).each do |vul|
        next unless about_gem?(vul["package"] || {}, gem, specs.keys)

        verdict = in_range?(version, vul["vulnerable_version_range"], vul["patched_versions"])
        next unless verdict

        hits << { gem:, version:, package: vul.dig("package", "name").to_s,
                  ghsa: adv["ghsa_id"], severity: adv["severity"], unparsed: verdict == :unparsed,
                  range: vul["vulnerable_version_range"], patched: vul["patched_versions"],
                  published: adv["published_at"].to_s[0, 10], summary: adv["summary"].to_s[0, 90] }
      end
    end
  end
  [ specs.size, no_repo, failed, hits ]
end

def report(label, lock_text)
  total, no_repo, failed, hits = sweep(lock_text)
  puts "#{label}: гемів #{total} · без GitHub-репо (не судяться): #{no_repo.join(' ').then { |s| s.empty? ? '—' : s }}"
  failed.each { |f| puts "  НЕ ПЕРЕВІРЕНО (запит упав): #{f}" }
  # Позитивний контроль ендпоінта глобальної бази: GHSA, який сама база віддає списком, мусить резолвитись.
  listed, = Open3.capture3("gh", "api", "advisories?ecosystem=rubygems&per_page=1", "--jq", ".[0].ghsa_id")
  endpoint_ok = !listed.strip.empty? && global_db(listed.strip) == :present
  puts "глобальна база: ендпоінт #{endpoint_ok ? 'живий (переглянутий GHSA резолвиться)' : 'НЕ ПЕРЕВІРЕНО — 404 нижче нічого не означають'}"
  puts "repo-GHSA у діапазоні наших версій (і нерозібраних — читай очима): #{hits.size}"
  unknown = []
  hits.each do |h|
    db = { present: "у глобальній базі", absent: "404 — Dependabot сліпий" }.fetch(global_db(h[:ghsa])) do
      unknown << h[:ghsa]
      "НЕ ПЕРЕВІРЕНО — запит до глобальної бази впав"
    end
    db = "ДІАПАЗОН НЕ РОЗІБРАНО — читай очима · #{db}" if h[:unparsed]
    typed = " (у рядку — «#{h[:package]}»)" unless h[:package].casecmp?(h[:gem])
    puts "  #{h[:gem]} #{h[:version]}#{typed} · #{h[:ghsa]} (#{h[:severity]}) · #{h[:range]} → #{h[:patched]} · #{h[:published]} · #{db}"
    puts "    #{h[:summary]}"
  end
  return hits if failed.empty? && unknown.empty? && endpoint_ok

  warn "✗ свіп неповний: гемів/репо НЕ ПЕРЕВІРЕНО #{failed.size}, GHSA #{unknown.size}" \
       "#{' · ендпоінт бази не підтверджено' unless endpoint_ok} — нуль тут не означає «чисто»"
  exit 1
end

def selftest!
  checks = {
    "повний діапазон, усередині" => in_range?("3.7.0", ">= 3.1.0, <= 3.7.0", "3.7.1"),
    "повний діапазон, вище" => !in_range?("3.7.1", ">= 3.1.0, <= 3.7.0", "3.7.1"),
    "верхня межа без пробілу" => in_range?("1.0.8", "<=1.0.8", "1.0.9"),
    "голий нижній край, нижче виправленої" => in_range?("2.0.0", ">= 1.10.0", "2.1.0"),
    "голий нижній край, виправлена" => !in_range?("2.1.0", ">= 1.10.0", "2.1.0"),
    "patched з оператором (css_parser, 12-13)" => !in_range?("3.4.0", ">= 1.10.0", ">= 3.2.0"),
    "порожній діапазон — не розібрано, не «поза»" => in_range?("1.0.0", "", "1.0.1") == :unparsed,
    "вільний текст — не розібрано (image_processing, 12-13)" =>
      in_range?("2.2.2", "<= 2.2.0 (guard against unsafe operations)", nil) == :unparsed,
    "«І» пробілом (rack, 12-13)" => in_range?("3.1.4", ">=3.1.0 <3.1.5", "3.1.5") == true &&
      in_range?("3.2.9", ">=3.1.0 <3.1.5", "3.1.5") == false,
    "префікс v (oj, 12-13)" => in_range?("3.17.8", "< v3.17.2", "3.17.2") == false,
    "wildcard-гілка «5.x» — не розібрано, кома там «АБО» (puma, 12-13)" =>
      in_range?("8.1.4", "<= 4.3.7, 5.x <= 5.3.0", "4.3.8, 5.3.1") == :unparsed,
    "перелік точних версій — «АБО» (rotp)" =>
      in_range?("6.2.1", "6.2.1, 6.2.2", "6.3.0") == true && in_range?("6.3.0", "6.2.1, 6.2.2", "6.3.0") == false,
    "голий нижній край, виправлено в кількох гілках (rails)" =>
      %w[6.1.0 7.1.3.3 7.2.0].map { |v| in_range?(v, ">= 6.1.0", "6.1.7.8, 7.0.8.4, 7.1.3.4, 7.2.0.beta2") } ==
      [ true, :unparsed, false ],
    "кілька верхніх меж — гілки (uri)" =>
      %w[0.12.4 1.0.3 1.0.4].map { |v| in_range?(v, "<= 0.12.4, <= 0.13.2, <= 1.0.3", "0.12.5, 0.13.3, 1.0.4") } ==
      [ true, :unparsed, false ],
    "рядок пакета, писаний від руки, — наш" =>
      [ [ "", "activestorage" ], [ "gem", "Rack" ], [ "rubygems", "" ], [ "rubygems", "puma" ] ].zip(%w[activestorage rack rexml puma])
        .all? { |(eco, name), gem| about_gem?({ "ecosystem" => eco, "name" => name }, gem, [ gem ]) },
    "імʼя, якого немає в жодного гема лока, — для очей (google-protobuf)" =>
      about_gem?({ "ecosystem" => "rubygems", "name" => "com-protobuf" }, "google-protobuf", %w[google-protobuf rack]),
    "чужа екосистема чи інший гем лока — ні" =>
      [ [ "npm", "trix" ], [ "npm", "" ], [ "rubygems", "ActionView" ] ]
        .none? { |eco, name| about_gem?({ "ecosystem" => eco, "name" => name }, "trix", %w[trix actionview]) },
    "переїхале репо — кандидат github.io (sidekiq-scheduler, 12-13)" =>
      repo_candidates(%w[https://github.com/moove-it/sidekiq-scheduler https://sidekiq-scheduler.github.io/sidekiq-scheduler/]) ==
      %w[moove-it/sidekiq-scheduler sidekiq-scheduler/sidekiq-scheduler]
  }
  lock = "GEM\n  remote: https://rubygems.org/\n  specs:\n    pg (1.7.1)\n    pg (1.7.1-x86_64-linux)\n" \
         "      rake\n\nPLATFORMS\n  x86_64-linux\n"
  checks["платформний суфікс знято"] = lock_specs(lock) == { "pg" => "1.7.1" }
  failed = checks.reject { |_, ok| ok }.keys
  failed.each { |name| warn "✗ #{name}" }
  abort "selftest: #{failed.size} з #{checks.size} перевірок впали" unless failed.empty?
  puts "selftest ✓ — #{checks.size} форм діапазону й локу"
end

FileUtils.rm_rf(CACHE) if ARGV.delete("--fresh")
case ARGV.first
when "--selftest"
  selftest!
when "--control"
  lock, status = Open3.capture2("git", "-C", ROOT, "show", "#{CONTROL_REV}:Gemfile.lock")
  abort "контрольний лок #{CONTROL_REV} не прочитано" unless status.success?
  found = report("контроль (#{CONTROL_REV})", lock).map { |h| h[:ghsa] }
  missing = CONTROL_MUST_FIND - found
  abort "✗ контроль: не знайдено #{missing.join(', ')} — прилад сліпий, нуль на чинному локу нічого не важить" unless missing.empty?
  puts "✓ контроль: #{CONTROL_MUST_FIND.join(' · ')} знайдено"
else
  path = ARGV.first || File.join(ROOT, "Gemfile.lock")
  report(File.basename(path), File.read(path))
end

# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "spec_helper"
require "json"
require "open3"
require "socket"
require "yaml"
require_relative "../support/repo_root"

# [INF.22] Ловить «конфіг повний, шлях мертвий» для Grafana-алертів: alert-правило, що
# посилається на метрику з typo в назві (або на прибрану з реєстру метрику), тихо НІКОЛИ
# не спрацює — так само як web:80 віддавав job-метрики нулями (§06-нора). Цей spec звіряє
# КОЖНУ silkennet_-метрику з усіх alert-expr проти Prometheus::Client реєстру, який будує
# config/initializers/prometheus.rb.
RSpec.describe "Grafana alert rules ↔ Prometheus registry consistency" do # rubocop:disable RSpec/DescribeClass
  # Base-імена всіх зареєстрованих метрик (counter несе _total у назві; histogram — базове
  # ім'я, expr додає _bucket/_sum/_count — нормалізуємо на боці referenced нижче).
  # 🔴 [DOC-T.76] Реєстр метрик живе в Rails-ІНІЦІАЛІЗАТОРІ, а джоба `docs_check`
  # Rails не піднімає за побудовою. Файл вантажиться автономно: усі його
  # `Rails.`-звернення сидять у тілах sampler-методів, що на load-time не біжать.
  # ⚠️ Гард І ЛІНЬ несучі РАЗОМ: у повній сюїті (`ci.yml` job `test`) Rails уже
  # `load`-нув цей файл, а `load` НЕ пише в `$LOADED_FEATURES`, тож безумовний
  # `require_relative` дав би 83 попередження «already initialized constant».
  # Ліниво = на момент виклику Rails або вже є, або його не буде, і порядок
  # завантаження спек не впливає ні на що.
  let(:registered) do
    require_relative "../../config/initializers/prometheus" unless defined?(SilkenNet::Metrics::REGISTRY)
    SilkenNet::Metrics::REGISTRY.metrics.map { |m| m.name.to_s }.to_set
  end

  let(:alerts_file) { REPO_ROOT.join("deploy/grafana/alerts/silkennet-alerts.yaml") }

  let(:referenced) do
    yaml = YAML.safe_load(File.read(alerts_file), aliases: true)
    exprs = yaml.fetch("groups").flat_map do |group|
      group.fetch("rules").flat_map do |rule|
        rule.fetch("data").map { |datum| datum.dig("model", "expr") }
      end
    end
    exprs.compact.join(" ").scan(/\bsilkennet_[a-z0-9_]+/).uniq
  end

  # [INF.26/S2.2] `import.rb --verify` ОГОЛОШУЄ себе read-only — і доти це була
  # обіцянка без носія. Ціна помилки асиметрична: режим існує саме щоб його ганяли
  # НАОСЛІП проти живого стека, тож випадковий `request(:post …)`, що заїде в цю
  # гілку, мутуватиме прод у момент, коли оператор упевнений, що лише дивиться.
  # ⚠️ Стеля: спека судить ФОРМУ виклику в цій гілці, не досяжність — метод,
  # винесений за межі гілки й покликаний звідти, вона не побачить.
  it "the --verify branch of import.rb performs no writes" do
    src = REPO_ROOT.join("deploy/grafana/import.rb").read
    branch = src[/^if ARGV\.include\?\("--verify"\)$(.*?)^end$/m, 1]

    expect(branch).not_to be_nil, "гілку `--verify` не знайдено — режим перейменували чи зняли?"
    expect(branch).not_to match(/request\(:(post|put|delete|patch)\b/),
      "у гілці `--verify` зʼявився мутуючий виклик — режим оголошений read-only, " \
      "і його ганяють проти живого стека саме на цій підставі."
  end

  # [S2.4] Денна джоба судить звірку лише за кодом виходу, тож правило, яке не спрацює ніколи, мусить валити саме його.
  # `import.rb` тут справжній, підставний лише стек: HTTP на loopback, що віддає правила цього ж репозиторію.
  describe "the --verify exit code over a stack that carries every rule" do
    let(:groups) { YAML.safe_load(File.read(alerts_file).gsub("${DATASOURCE_UID}", "prom"), aliases: true).fetch("groups") }
    let(:live)   { groups.flat_map { |group| group.fetch("rules") }.map { |rule| rule.merge("isPaused" => false) } }

    def verify
      stack = TCPServer.new("127.0.0.1", 0)
      answering = Thread.new { loop { answer(stack.accept) } }
      env = { "GRAFANA_URL" => "http://127.0.0.1:#{stack.addr[1]}", "GRAFANA_API_TOKEN" => "stub", "DATASOURCE_UID" => nil }
      out, status = Open3.capture2e(env, RbConfig.ruby, REPO_ROOT.join("deploy/grafana/import.rb").to_s, "--verify")
      [ status.exitstatus, out ]
    ensure
      answering&.kill
      stack&.close
    end

    def answer(client)
      path = client.gets.split[1]
      nil until client.gets.to_s.strip.empty?
      body = JSON.generate(
        case path
        when "/api/datasources" then [ { uid: "billing", type: "prometheus" }, { uid: "prom", type: "prometheus", isDefault: true } ]
        when "/api/folders" then [ { uid: "folder", title: "SilkenNet" } ]
        when "/api/v1/provisioning/alert-rules" then live
        else
          count, unit = groups.find { |group| path.end_with?("/#{group["name"]}") }.fetch("interval").match(/\A(\d+)([ms])\z/).captures
          { interval: count.to_i * { "s" => 1, "m" => 60 }.fetch(unit) }
        end
      )
      client.write("HTTP/1.1 200 OK\r\nContent-Length: #{body.bytesize}\r\nConnection: close\r\n\r\n#{body}")
      client.close
    end

    it "is zero when the stack is the repository" do
      expect(verify).to match([ 0, include("стек у паритеті") ])
    end

    it "is one, naming the rule, when somebody left it paused" do
      live.first["isPaused"] = true

      expect(verify).to match([ 1, include(live.first["uid"]) ])
    end

    [ "billing", "${DATASOURCE_UID}" ].each do |uid|
      it "is one, naming the rule, when it queries #{uid} instead of our datasource" do
        live.first["data"].first["datasourceUid"] = uid

        expect(verify).to match([ 1, include(live.first["uid"]) ])
      end
    end
  end

  # Черговий іде за `runbook_url` і мусить потрапити на дію: доти посилання вело на 05_02, де про
  # DeadSet немає жодного слова.
  it "sends the DeadSet alert to a page that says what to do with a DeadSet" do
    rules = YAML.safe_load(File.read(alerts_file), aliases: true).fetch("groups").flat_map { |g| g.fetch("rules") }
    url = rules.find { |rule| rule["uid"] == "sn-alert-sidekiq-deadset" }.dig("annotations", "runbook_url")

    expect(REPO_ROOT.join(url[/\A[^#]+/]).read.include?("Actioning DeadSet")).to be(true), url
  end

  # [ARCH.59 · 2026-11-04] Grafana повертає `for` нормалізованою Go-тривалістю — `75m`
  # приїжджає як `1h15m`. Одноодиничний парсер `fail!`-ив, і `--verify` обривався одразу
  # після шапки, не звіривши ні тексту, ні виразів. `import.rb` — скрипт, що виконується
  # при завантаженні, тож тіло функції виймається текстом і рахується ізольовано.
  it "parses the Go durations Grafana normalizes `for` into" do
    src = REPO_ROOT.join("deploy/grafana/import.rb").read
    body = src[/^def interval_seconds\(value\)$.*?^end$/m]
    expect(body).not_to be_nil, "`interval_seconds` не знайдено — функцію перейменували?"

    parser = Module.new
    parser.module_eval("#{body}\nmodule_function :interval_seconds\ndef self.fail!(msg) = raise(msg)", __FILE__, __LINE__)

    cases = { "1h15m" => 4500, "75m" => 4500, "0s" => 0, "1m" => 60, "2h" => 7200, 60 => 60 }
    expect(cases.keys.to_h { [ _1, parser.interval_seconds(_1) ] }).to eq(cases)
  end

# [S2.4] Ruler API ЗБЕРІГАЄ правило, чиє data-вікно Mimir потім ВІДМОВИТЬСЯ рахувати:
# ліміт 11 000 точок/серію при step 15s = стеля ~45 год на relativeTimeRange. Три правила
# (8d/1w/30d) імпортувались зеленими і падали в DatasourceError на першій оцінці. Довгий
# lookback — робота PromQL (`increase(x[14d])` — серверний range vector), не вікна
# запиту: вузол `reduce` (гейт нижче) читає одну останню точку. 86400 (24h = 5 760 точок) —
# найбільше живе вікно, запас ~2× до стелі.
it "no alert query window exceeds 24h (Mimir 11k-points resolution ceiling)" do
  yaml = YAML.safe_load(File.read(alerts_file), aliases: true)
  oversized = yaml.fetch("groups").flat_map do |group|
    group.fetch("rules").filter_map do |rule|
      from = rule.fetch("data").filter_map { |d| d.dig("relativeTimeRange", "from") }.max
      "#{rule.fetch("uid")} (from: #{from}s)" if from && from > 86_400
    end
  end
  expect(oversized).to be_empty,
    "вікно запиту цих правил перевищить Mimir-ліміт точок — lookback має жити " \
    "в PromQL-виразі, не в relativeTimeRange: #{oversized.join(", ")}"
end

# Наскільки глибоко в минуле дивиться кожен селектор виразу: фрагмент → доби. `offset` додається до
# вікна, тривалість буває складеною (`30d12h`), рік Prometheus пише як `y`.
def promql_lookbacks(expr)
  days = { "ms" => 1 / 86_400_000r, "s" => 1 / 86_400r, "m" => 1 / 1440r, "h" => 1 / 24r, "d" => 1, "w" => 7, "y" => 365 }
  duration = /(?:\d+(?:ms|[smhdwy]))+/
  selector = /\[(#{duration})(?::[^\]]*)?\](?:\s*offset\s+(#{duration}))?|\boffset\s+(#{duration})/

  expr.to_enum(:scan, selector).to_h do
    match = Regexp.last_match
    [ match[0], match.captures.join.scan(/(\d+)(ms|[smhdwy])/).sum { |count, unit| count.to_i * days.fetch(unit) } ]
  end
end

# Позитивний контроль гейта нижче: форма, якої розбір не знає, для нього не «довга», а невидима.
it "reads the lookback of every PromQL duration form" do
  cases = { "increase(x[14d])" => 14, "increase(x[1y])" => 365, "increase(x[30d12h])" => 30.5, "x[720h]" => 30,
            "increase(x[14d] offset 30d)" => 44, "x offset 2w" => 14, "max_over_time(rate(x[5m])[20d:1h])" => 20 }

  expect(cases.keys.to_h { [ _1, promql_lookbacks(_1).values.max ] }).to eq(cases)
end

# 🔴 [E.37, 2026-12-24] Вираз не сміє дивитись далі за збережене. Free-план Grafana Cloud тримає
# метрики 14 діб (`06_03 §2.9` 📏), а `increase(x[30d])` відсутніх 16 діб не добудовує: правило E.37
# рахувало б два тижні проти місячного порога й заговорило б на ≈ 64M рядків на місяць замість 30M.
# ⚠️ Стеля: судиться написане у виразі, а не те, скільки стек справді тримає.
it "no PromQL expression looks back further than the 14-day metrics retention" do
  exprs = YAML.safe_load(File.read(alerts_file), aliases: true).fetch("groups").flat_map do |group|
    group.fetch("rules").flat_map { |rule| rule.fetch("data").filter_map { |d| d.dig("model", "expr") } }
  end
  exprs.concat(REPO_ROOT.glob("deploy/grafana/dashboards/*.json").map(&:read))
  lookbacks = exprs.map { |expr| promql_lookbacks(expr) }.reduce(:merge)
  expect(lookbacks).not_to be_empty, "жодного вікна не знайдено — регекс осліп"

  too_long = lookbacks.select { |_fragment, days| days > 14 }.keys
  expect(too_long).to be_empty, "погляд довший за збережені 14 діб: #{too_long.join(', ')}"
end

# Пара, а не число: місячний поріг над двотижневим вікном і був вихідною хибою E.37, а гейт вище
# судить саме лише вікно. 1M на добу = 30M на місяць.
it "the E.37 volume threshold keeps its 30M-per-month pace over its own window" do
  rules = YAML.safe_load(File.read(alerts_file), aliases: true).fetch("groups").flat_map { |g| g.fetch("rules") }
  models = rules.find { |rule| rule["uid"] == "sn-alert-telemetry-volume-approaching" }.fetch("data").map { |d| d["model"] }
  window = promql_lookbacks(models.filter_map { |model| model["expr"] }.fetch(0)).values.max
  threshold = models.filter_map { |model| model.dig("conditions", 0, "evaluator", "params", 0) }.fetch(0)

  expect(threshold / window).to be <= 1_000_000,
    "поріг #{threshold} за #{window} діб — це #{(threshold / window * 30).to_i} рядків на місяць, а не 30M"
end

# [S2.4 · ТРЕТІЙ клас «stored ≠ evaluates», виміряно на живому canopy 2026-09-03]
# Вираз `threshold` приймає ЛИШЕ зведене число. Датасорс-запит віддає ЧАСОВИЙ РЯД, тож
# правило, чия alert-condition читає його напряму, падає в evaluation — і лік приписує
# сама Grafana: «You cannot use time series data as an alert condition, consider adding
# a reduce expression».
# 🔴 Чому цього не спіймали двічі: дефект ЛАТЕНТНИЙ, доки метрика порожня — без даних
# правило звітує `nodata` й читається як здорове. Вердикт «57/57 evaluated, 0 error»
# (клас 2) був ПРАВДИВИЙ у мить виміру і впав від першого живого job-контейнера: 29 із
# 42 перевірених правил стали Error, серед них 9 із 10 P0 — включно з тим, що стереже
# сам скрейп. Упала не форма фікса, а ПІДСТАВА вердикту ([`00_08 §5`] — пін на порожній
# множині зелений завжди). Тому гейт СТРУКТУРНИЙ: він не залежить від наявності даних.
# ⛔ `instant: true` замість `reduce` ВІДХИЛЕНО виміром: редактор Grafana малює
# `Type: Instant` там, де бекенд усе одно біжить range — тобто прапорець спирається на
# дефолт, який у цього імпортера вже двічі розійшовся зі збереженою моделлю.
# ⚠️ ОГОЛОШЕНА СТЕЛЯ: гейт судить ФОРМУ ланцюга, ніколи доречність редьюсера —
# `reduce` з хибним `reducer` (напр. `sum` там, де треба `last`) пройде зеленим.
it "no expression reads a raw datasource query — only a reduce may" do
  yaml = YAML.safe_load(File.read(alerts_file), aliases: true)
  rules = yaml.fetch("groups").flat_map { |g| g.fetch("rules") }
  # ⊕ [DOC-T.131 · W2] Переміряно 2026-12-03: 51 → 50 (`sn-alert-slashing-event` пішов зі
  # слешингом). ⊕ [W1] Переміряно 2026-12-04: 50 → 33 — сімнадцять правил мінту, казначейства,
  # леджера, архів-батча, circuit breaker'а, unpruned-звертань і черги `web3_critical` пішли з
  # писачами (p0 7 · p1 14 · p2 12) — свідома зміна популяції, не колапс парсера; підлога = живий
  # лік. Відтворити: `ruby -ryaml -e 'puts YAML.load_file("deploy/grafana/alerts/silkennet-alerts.yaml")["groups"].sum { |g| g["rules"].size }'`.
  # ⊕ [⚖️ founder 2026-12-13 «Зняти все троє», INF.22] 33 → 32: `sn-alert-rpc-errors` пішов разом зі
  # своїм рядом — свідома зміна популяції, не колапс парсера. ⊕ [2026-12-24] 32 → 36: `sn-alert-qatt-bad-signature` ·
  # `sn-alert-unattested-rejects` · `sn-alert-wire-era-mismatch` · `sn-alert-sidekiq-sample-stale`; того ж дня 36 → 35:
  # `sn-alert-db-pool-saturation`, яке не могло спрацювати. ⊕ [2026-12-25] 35 → 36: `sn-alert-gateway-not-polling`.
  expect(rules.size).to be >= 36, "правил #{rules.size} — множина зіщулилась, гейт судив би порожнечу"

  offenders = rules.filter_map do |rule|
    data = rule.fetch("data")
    queries = data.reject { |d| d["datasourceUid"] == "__expr__" }.map { |d| d.fetch("refId") }
    raw = data.select do |d|
      d["datasourceUid"] == "__expr__" &&
        d.dig("model", "type") != "reduce" &&
        queries.include?(d.dig("model", "expression"))
    end
    next if raw.empty?

    "#{rule.fetch("uid")} → #{raw.map { |d| "#{d.dig('model', 'type')}(#{d.dig('model', 'expression')})" }.join(', ')}"
  end

  expect(offenders).to be_empty,
    "ці вирази читають сирий датасорс-запит замість зведеного значення — на живих даних " \
    "вони НЕ спрацюють, а на порожніх виглядатимуть здоровими: #{offenders.join('; ')}"
end

  # [S2.4] Дашборд скоуплено по `slot` — і без носія наступна панель приїхала б без нього.
  # `RAILS_ENV` = production для ОБОХ слотів (canopy різниться лише `POSTGRES_DATABASE`),
  # тож `slot` є ЄДИНИМ, що їх розводить; панель без матчера мовчки зливає staging із продом.
  # ⊥ Сиблінг для АЛЕРТІВ — нижче, і форма там ІНША: дашборд фільтрує (`{slot=~"$slot"}`),
  # алерт РОЗЩЕПЛЮЄ (`by (slot)`). Різницю ухвалено присудом, див. коментар того прикладу.
  it "every dashboard panel query is scoped by the slot label" do
    dash = JSON.parse(REPO_ROOT.join("deploy/grafana/dashboards/silkennet-overview.json").read)
    exprs = []
    walk = lambda do |node|
      case node
      when Hash then node.each { |k, v| k == "expr" && v.is_a?(String) ? exprs << v : walk.call(v) }
      when Array then node.each { |v| walk.call(v) }
      end
    end
    walk.call(dash)

    expect(exprs).not_to be_empty, "у дашборді не знайдено жодного `expr` — змінився формат?"
    # ⚠️ `scan` з ОДНІЄЮ групою віддає масиви з ОДНОГО елемента — деструктуризація на
    # дві змінні тихо клала селектор у `_`, і гейт кричав «41 без скоупу» на здоровому
    # дашборді. Тому тут дві явні групи: імʼя метрики й (опційний) селектор.
    unscoped = exprs.reject do |expr|
      expr.scan(/(silkennet_[a-z0-9_]+)(\{[^}]*\})?/).all? { |_name, selector| selector.to_s.include?("slot") }
    end

    expect(unscoped).to be_empty,
      "Панелі без `{slot=~\"$slot\"}` (#{unscoped.size}): #{unscoped.first(3).join(' | ')}. " \
      "Без матчера панель зливає canopy з production в одну лінію — а розводить їх лише ця мітка."
  end

  # [S2.4] «= alert» в описі панелі каже черговому, що про це прийде лист, — тож правило над тією ж метрикою мусить бути.
  # 🔒 Стеля: судить метрику, а не те, чи однаковий поріг у панелі й у правила.
  it "promises an alert on a dashboard panel only where a rule reads the same metric" do
    panels = JSON.parse(REPO_ROOT.join("deploy/grafana/dashboards/silkennet-overview.json").read).fetch("panels")
    promising = panels.select { |panel| panel["description"].to_s.include?("= alert") }
    expect(promising).not_to be_empty, "жодна панель не обіцяє тривоги — змінилась форма опису?"

    unbacked = promising.reject { |panel| panel["targets"].any? { |t| t["expr"].scan(/silkennet_[a-z0-9_]+/).intersect?(referenced) } }
    expect(unbacked.map { |panel| panel["title"] }).to be_empty
  end

  # [S2.4 · ⚖️ founder 2026-08-29] Алерти РОЗЩЕПЛЕНІ по `slot`, а не відфільтровані — і
  # різниця несуча, бо фільтр `{slot="production"}` заглушив би `sn-alert-db-pool-saturation`
  # (Cloud SQL — ОДИН інстанс на обидва слоти, бюджет зʼєднань спільний, тож насичення з боку
  # canopy Є продовим ризиком; мітка `database` не розводить — це `primary`/`cache`/`cable`
  # в обох).
  # ⊕ 2026-12-24: цієї першої підстави більше немає — правило знято: у кожній ролі тредів менше, ніж зʼєднань у
  # пулі, тож у черзі, яку воно міряло, не буває нікого. Присуд стоїть на другій.
  # 🔴 ДРУГА підстава цього ⛔ у первісній формі ПОМЕРЛА 2026-08-31 і ОЖИЛА в іншій 2026-09-03.
  # Стояло «фільтр зробив би смерть canopy-Alloy невидимою» — canopy-Alloy НЕ ІСНУЄ: контейнер
  # один на два слоти (`Kamal::Configuration::Accessory#service_name` не несе destination),
  # і `-d canopy` не створював другого агента, а перемарковував єдиного (§«the ONE-Alloy
  # invariant» у `alloy_scrape_topology_spec.rb`). Але з 2026-09-03 той самий агент скрейпить
  # і canopy-таргети зі `slot="canopy"` НА ТАРГЕТІ, тож фільтр `{slot="production"}` зробив би
  # невидимою смерть уже canopy-ТАРГЕТІВ (`sn-alert-scrape-target-down` з `slot=canopy`).
  # Вердикт не рухався жодного разу — пару тримаємо розведеною ([`00_08 §5`]: спростований
  # мотив ≠ спростована заборона, і воскреслий мотив — теж не привід її переписувати).
  #
  # 🔴 Проблема, яку це лікує: 33 із 57 виразів ЗНИЩУВАЛИ мітку агрегацією (28 голих
  # `sum`/`max`, 5 із `by(…)` без slot) — і в ці 33 потрапляли ВСІ грошові агрегати.
  # Найгірший — `sn-alert-mint-slo-breach`: `sum(succ)/sum(att)` збирав чисельник і
  # знаменник із РІЗНИХ реєстрів, тож canopy зі 100% успіху МАСКУВАВ би продову аварію.
  #
  # ⚠️ ОГОЛОШЕНА СТЕЛЯ: розщеплення дає мітку на КОЖНОМУ інстансі — воно не вирішує,
  # КОГО будити. Це окремий ⚖️ (notification-policy route на `slot=canopy`), і зелена
  # цієї спеки його НЕ закриває. ⛔ І ще одного вона не закриває принципово:
  # `sn-alert-chain-audit-drift` порівнює суму БД проти `totalSupply` СПІЛЬНОГО ланцюга —
  # якщо canopy колись змінтить, продова дельта стане ненульовою назавжди, і жодна
  # мітка цього не полагодить (дім питання — `00_07` OPS.37, ⚖️ форми canopy).
  it "every alert-rule aggregation is split by the slot label" do
    yaml = YAML.safe_load(File.read(alerts_file), aliases: true)
    rules = yaml.fetch("groups").flat_map { |g| g.fetch("rules") }
    agg = /(?<![a-zA-Z0-9_])(?:sum|max|min|count|avg)\s*(?:(?:by|without)\s*)?\(/

    unsplit = rules.filter_map do |rule|
      exprs = rule.fetch("data").filter_map { |d| d.dig("model", "expr") }
      bad = exprs.select { |e| e.scan(agg).size != e.scan("by (slot").size }
      "#{rule['uid']}: #{bad.join(' | ')}" if bad.any?
    end

    expect(unsplit).to be_empty,
      "Агрегації без `by (slot…)` (#{unsplit.size}): #{unsplit.first(3).join('; ')}. " \
      "Гола агрегація ЗНИЩУЄ мітку — і тоді злиття слотів міняє САМЕ ЧИСЛО, не додає серію."
  end

  # 🔴 [S2.4, 2026-09-06] РАТЧЕТ ПРОТИ ФІЛЬТРА, ЩО ЗАСЛІПЛЮЄ ВЛАСНЕ ПРАВИЛО.
  #
  # Правило застою приладу має форму `time() - max(<...>_timestamp_seconds) > N`. Спокуса —
  # дописати `> 0`, «щоб не рахувати від нуля». Ціна виміряна: безлейблову серію
  # `prometheus-client` реєструє зі ЗНАЧЕННЯМ 0.0 від старту процесу (`init_label_set({})`),
  # тож фільтр викидає її, інстант-вектор стає ПОРОЖНІМ, `reduce` віддає NoData — і при
  # `noDataState: OK` правило ЗЕЛЕНЕ. Тобто фільтр робить дед-мена сліпим рівно до того
  # випадку, заради якого він написаний: рестарт контейнера обнулив штамп, а писач не
  # піднявся ЖОДНОГО разу.
  #
  # ⚖️ Фільтр ЛЕГІТИМНИЙ рівно тоді, коли каденс писача ДОВШИЙ за вікно `for` — тоді без
  # нього здоровий рестарт червонить, бо наступний прогін просто ще не настав. Це
  # `partition-sampler` (крон `30 0 * * *` ≫ `for`). Для `*/5` і `*/15` навпаки: `for: 30m`
  # довший за каденс, тож Pending резолвиться сам, і фільтр коштує все, не купуючи нічого.
  #
  # ⛔ Тому це РАТЧЕТ, а не заборона: щоб додати `> 0` до нового правила, треба вписати
  # його сюди — тобто НАЗВАТИ каденс, що це виправдовує. Скопіювати токен мовчки не вийде.
  # Стеля оголошена: спека судить НАЯВНІСТЬ фільтра, а не те, чи каденс справді довший —
  # cron у цьому файлі не живе.
  it "no staleness rule silently filters `> 0` off its own freshness stamp" do
    yaml = YAML.safe_load(File.read(alerts_file), aliases: true)
    rules = yaml.fetch("groups").flat_map { |g| g.fetch("rules") }

    # Каденс писача ДОВШИЙ за `for` → без фільтра здоровий рестарт червонив би.
    justified = %w[sn-alert-partition-sampler-stale].to_set

    blinded = rules.filter_map do |rule|
      exprs = rule.fetch("data").filter_map { |d| d.dig("model", "expr") }
      next if exprs.none? { |e| e =~ /_timestamp_seconds\s*>\s*0/ }

      rule["uid"] unless justified.include?(rule["uid"])
    end

    expect(blinded).to be_empty,
      "Правила застою з `> 0` поза оголошеним списком (#{blinded.size}): #{blinded.join(', ')}. " \
      "Безлейблова серія існує зі значенням 0.0 від старту процесу, тож фільтр робить правило " \
      "СЛІПИМ до «писач не біг жодного разу після рестарту» — саме до того, що воно й ловить. " \
      "Легітимно лише коли каденс писача довший за вікно `for` — тоді впиши uid у `justified` разом із каденсом. " \
      "⚠️ Прийшов сюди, бо побачив у стеку серію зі значенням 0? Вона РЕАЛЬНА — реєстр у кожного процесу свій, штамп пише job, web тримає нуль назавжди. " \
      "Її вже прибирає `max by (slot)`; і саме той нуль лишається один, коли job помирає, тобто він і Є сигнал."
  end

  it "every silkennet_ metric referenced in an alert expr exists in the Prometheus registry" do
    missing = referenced.reject do |name|
      registered.include?(name) || registered.include?(name.sub(/_(bucket|sum|count)\z/, ""))
    end

    expect(missing).to be_empty,
      "Alert-правила посилаються на НЕзареєстровані метрики (мертвий alert — ніколи не спрацює): " \
      "#{missing.join(', ')}. Звір deploy/grafana/alerts/silkennet-alerts.yaml ↔ " \
      "config/initializers/prometheus.rb."
  end

  # ⊕ [DOC-T.131 · W1] Пін caller-фільтра `sn-alert-telemetry-unpruned-lookups` знято разом із правилом,
  # метрикою і хелпером `partition_pruned`.

  # 🔴 Фільтр мітки ⟷ мітки, які ПИШЕ код (`06_03 §2.9`: перше правило з таким фільтром заводить і пін). Парність
  # нижче бачить лише ІМʼЯ метрики, тож друкарська помилка в ЗНАЧЕННІ мітки дала б правило, що мовчить від
  # народження. Популяція деривується з воркерів, присуд поіменний: новий статус червонить, доки його не віднесуть
  # до правила або до тих, що лише лічаться.
  describe "the uplink status rules [L1 QATT · FW.2, 03_05 §2.2]" do
    let(:alerting) do
      { "sn-alert-qatt-bad-signature" => %w[attest_bad_signature attest_bad_stored_key device_event_rejected],
        "sn-alert-wire-era-mismatch" => %w[wire_era_mismatch] }
    end
    let(:paged) { alerting.values.flatten }

    it "each filter on exactly the statuses that promise their alert" do
      counted_only = %w[success unknown_device decrypt_error attest_rejected attest_no_pubkey attest_unknown_version attest_replay]
      written = %w[unpack_telemetry_worker device_event_worker].flat_map { |worker|
        REPO_ROOT.join("app/workers/#{worker}.rb").read.scan(/status: "([a-z_]+)"/)
      }.flatten.uniq
      rules = YAML.safe_load(File.read(alerts_file), aliases: true).fetch("groups").flat_map { |g| g.fetch("rules") }

      expect(written).to match_array(paged + counted_only)
      alerting.each do |uid, statuses|
        expr = rules.find { |r| r["uid"] == uid }.fetch("data").filter_map { |d| d.dig("model", "expr") }.join
        expect(written.grep(/\A(?:#{expr[/status=~?"([^"]+)"/, 1]})\z/)).to match_array(statuses), uid
      end
    end

    # Серія з міткою народжується першим же інкрементом — одразу зі значенням 1, тож `increase()` ПЕРШОЇ підробки
    # не бачить, а вона зазвичай і єдина. Ініціалізатор виконується начисто: у повній сюїті спільний реєстр уже
    # забруднений чужими інкрементами, і пін був би зелений без нуля.
    it "sees the very first forgery — its series exist at zero from process start" do
      expect(fresh_metrics::COAP_PACKETS_RECEIVED_TOTAL.values)
        .to eq(paged.to_h { |status| [ { status: status }, 0.0 ] })
    end

    # Те саме для пари «P0 ⊥ warning» над відхиленими кадрами: котрий із рядів котре правило читає, судить
    # `unpack_telemetry_worker_attest_spec` справжнім батчем.
    it "sees the very first rejected frame, whether the batch was signed or not" do
      counters = [ fresh_metrics::TELEMETRY_FRAUD_DETECTED_TOTAL, fresh_metrics::TELEMETRY_CCM_MIC_FAIL_TOTAL,
                   fresh_metrics::PANIC_REPLAY_REJECTED_TOTAL ]

      expect(counters.map(&:values)).to all(eq({ attested: "true" } => 0.0, { attested: "false" } => 0.0))
    end

    def fresh_metrics
      @fresh_metrics ||= Module.new.tap { |sandbox| sandbox.module_eval(REPO_ROOT.join("config/initializers/prometheus.rb").read) }::SilkenNet::Metrics
    end
  end

  # 🔴 [INF.22] У web-ролі реєстр свій у КОЖНОГО воркера Puma, а скрейп бачить випадкового. Після одного збою їхні
  # лічильники розходяться назавжди, `increase()` читає кожен перескок як новий приріст, і правило горить до
  # перезапуску контейнера, ховаючи наступний збій. Подію web-ролі читають часом останнього випадку.
  it "never counts an event the web role writes with increase() or rate()" do
    registry = REPO_ROOT.join("config/initializers/prometheus.rb").read
    writers = [ REPO_ROOT.join("config/initializers/rack_attack.rb"), *REPO_ROOT.glob("app/controllers/**/*.rb") ]
    counters = writers.flat_map { |path| path.read.scan(/Metrics::([A-Z0-9_]+)\s*\.increment/).flatten }.uniq
                      .map { |const| registry[/\b#{const} = REGISTRY\.counter\(\s*:(silkennet_\w+)/, 1] }
    expect(counters).to include("silkennet_helium_sos_received_total"), "писача web-ролі не видно — регекс осліп"

    exprs = YAML.safe_load(File.read(alerts_file), aliases: true).fetch("groups").flat_map { |g| g.fetch("rules") }
                .flat_map { |rule| rule.fetch("data").filter_map { |d| d.dig("model", "expr") } }
    counted = counters.select { |name| exprs.any? { |expr| expr.match?(/\b(?:increase|rate)\(#{name}\b/) } }

    expect(counted).to be_empty
  end

  # Друга половина тієї ж форми: «з останнього випадку минуло менше N» істинне всі N секунд після ОДНОГО випадку. Доки
  # `for` коротший, критичне правило будить чергового через мить, яка давно минула. Інформаційне нікого не будить, і
  # поодинокий випадок для нього — вже сигнал.
  it "waits out its own window before paging about the last event" do
    rules = YAML.safe_load(File.read(alerts_file), aliases: true).fetch("groups").flat_map { |g| g.fetch("rules") }
    windows = rules.select { |rule| rule.dig("labels", "severity") == "critical" }.filter_map do |rule|
      models = rule.fetch("data").map { |datum| datum.fetch("model") }
      evaluator = models.filter_map { |model| model["conditions"]&.first&.fetch("evaluator") }.first
      next unless evaluator&.fetch("type") == "lt" && models.any? { |model| model["expr"].to_s.start_with?("time() - ") }

      [ rule.fetch("uid"), rule.fetch("for"), evaluator.fetch("params").first ]
    end
    expect(windows.map(&:first)).to include("sn-alert-rate-limit-store-errors")

    too_eager = windows.reject { |_uid, wait, window| wait[/\A\d+(?=m\z)/].to_i * 60 >= window }
    expect(too_eager).to be_empty
  end

  # 🔴 [ARCH.54 · ARCH.109] P0 «Queen offline» каже черговому, їхати чи ні, тож порада мусить стояти на тому, чого
  # сторонній не підробить. Правило на підпис такою ознакою не є: його запалює будь-яка датаграма з відомим UID, тож
  # один фальшивий пакет на годину відвертав би виїзд до вкраденої Королеви. Poll рухає лише чинний HMAC
  # (рядок демона й мітку пінить `coap_gate_spec`).
  it "never lets the neighbouring signature rule call off the trip to a silent Queen" do
    rules = YAML.safe_load(File.read(alerts_file), aliases: true).fetch("groups").flat_map { |g| g.fetch("rules") }
    advice = rules.find { |r| r["uid"] == "sn-alert-gateway-faulty" }.dig("annotations", "description")

    expect(advice).not_to include("в ефірі")
    expect(advice).to include("sn-alert-qatt-bad-signature", "НЕ доказ життя", "[L1 QATT]", "Poll SNET-Q-", "last_poll_at", "їдь")
  end

  # [SEC.40 · FW.51] Повтор кадру буває й мирний: сервер узяв батч, а відповідь загубилась, і Королева везе ті самі кадри
  # в новому підписаному конверті. Без цієї причини черговий шукав би зловмисника чи перевипускав ключ дерева. Ознаку
  # беремо там, де її пишуть: слова лога й колонка пульсу.
  it "tells whoever answers a replay alarm how the Queen's own resend looks" do
    rules = YAML.safe_load(File.read(alerts_file), aliases: true).fetch("groups").flat_map { |g| g.fetch("rules") }
    advice = rules.find { |r| r["uid"] == "sn-alert-ccm-fc-replay" }.dig("annotations", "description")

    expect(REPO_ROOT.join("app/services/telemetry_unpacker_service.rb").read).to include('"уже прийнятий"')
    expect(REPO_ROOT.join("db/structure.sql").read).to include("coap_fail_count")
    expect(advice).to include("відповідь загубилась", "«уже прийнятий»", "coap_fail_count")
  end

  # [ARCH.54 · INF.17] Правила про Королев судять кожен кластер окремо: злита в одне число, друга смерть
  # міняла б лише його, а не стан правила, і нового виклику не було б. Судимо саму агрегацію, а не перелік у `by (…)`:
  # P0 його не має, тож судити було б нічого, а `without (cluster_id)` губить мітку так само.
  it "keeps every cluster apart in the rules about Queens" do
    rules = YAML.safe_load(File.read(alerts_file), aliases: true).fetch("groups").flat_map { |g| g.fetch("rules") }

    %w[sn-alert-gateway-faulty sn-alert-gateway-flapping sn-alert-gateway-not-polling].each do |uid|
      rule = rules.find { |r| r["uid"] == uid }
      expr = rule.fetch("data").filter_map { |d| d.dig("model", "expr") }.fetch(0)

      expect(expr).not_to match(/\b(?:sum|max|min|avg|count)\b(?!\s*by \([^)]*\bcluster_id\b)/), "#{uid}: #{expr}"
      expect(rule.dig("annotations", "summary")).to include("$labels.cluster_id"), uid
    end
  end

  it "the INF.22 observability metrics are wired to an alert" do
    %w[
      silkennet_anchor_missed_weeks
      silkennet_sidekiq_sample_timestamp_seconds
    ].each do |name|
      expect(referenced).to include(name), "#{name} втратив alert-правило (INF.22 регресія)"
    end
  end

  it "the ARCH.66 anchor-confirmation metrics are wired to an alert" do
    %w[
      silkennet_ethereum_anchor_stuck_sent_depth
      silkennet_ethereum_anchor_manual_review_depth
      silkennet_ethereum_anchor_reverted_total
    ].each do |name|
      expect(referenced).to include(name), "#{name} втратив alert-правило (ARCH.66 регресія)"
    end
  end

  # ⊕ [DOC-T.131 · W1] Пін «лічильник revert-у грошової tx має правило» [SLASH-1] знято разом із
  # лічильником і правилом `sn-alert-money-tx-reverted`.

  it "the S6.1 Redis→DB nonce-fallback metrics are wired to an alert" do
    %w[
      silkennet_m2m_nonce_fallback_timestamp_seconds
      silkennet_qatt_nonce_fallback_total
    ].each do |name|
      expect(referenced).to include(name),
        "#{name} без alert-правила — escalation-тригер multi-zone Upstash сліпий (S6.1, 04_03 §5.15)"
    end
  end

  it "the E.37 telemetry-volume scale trigger is wired to an alert" do
    expect(referenced).to include("silkennet_telemetry_processed_total"),
      "row-count-тригер E.37 (>100M/міс) знову сліпий — ⚖️-рішення про scale-двигун без раннього сигналу"
  end

  # [ARCH.70] Сиблінг E.37-піна вище, і поставлений із тієї самої підстави: осі росту
  # існують, щоб за кривою, а не наосліп, спрацював тригер механізму дропу під ухвалену
  # ширину (листи; ⚖️ 2026-11-04, 24 міс., 04_01 DOC.8) і читалась ціна поруч із ⚖️
  # двигуна E.37 (байти), а штамп стеріг їхню свіжість. Гейдж без alert-правила —
  # саме той дефект, який E.37 уже оплатив
  # («метрика існувала, дивитись на неї проти порога не було кому»).
  it "the ARCH.70 partition-growth gauges are wired to an alert" do
    %w[
      silkennet_partitions
      silkennet_partitioned_table_bytes
      silkennet_partition_sample_timestamp_seconds
    ].each do |name|
      expect(referenced).to include(name),
        "#{name} без alert-правила — вісь росту ARCH.70 знову невидима (листи → тригер механізму " \
        "дропу, 04_01 DOC.8 · байти → ціна поруч з E.37 · штамп → свіжість обох)"
    end
  end
end

# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

# Кожен маршрут живого роутера × кожна роль × кожен формат, який уміють контролери, — у присутності другої організації
# (`04_03 §3.1`). Приклад про окремий контролер червоніє лише там, де його хтось написав; тут новий маршрут входить сам.
#
# Вироків кілька (`verdicts`), і судять вони разом: канарка бачить імʼя, але не лічильник; порівняння сторінок — лічильник,
# але не відповідь на чужий номер; звірка з неіснуючим номером ловить знятий скоуп і там, де дія спинилась на власній
# валідації, тобто не показала й не змінила нічого; а спільний рядок сліду чужого не має, хоч зачіпає всіх, — його писачів
# названо поіменно.
#
# 🔒 Стеля: перша сторінка за усталеними фільтрами й лише те, що світи містять. Рід записів, якого в них немає, матриця не
# бачить — тому таблиці без чужого рядка названо нижче поіменно.
RSpec.describe "Матриця: жоден маршрут не показує й не змінює чужої організації", type: :request do
  include RouteMatrix

  # Хто ходить. Ролі — з моделі, тож нова додається сама; super_admin має два стани, бо організацію йому дає контекст.
  viewers = {
    "анонім" => ->(_people) { {} },
    **User.roles.keys.without("super_admin").to_h { |role| [ role, ->(people) { entry_of(people[role]) } ] },
    "super_admin без контексту" => ->(_people) { entry_of(create(:user, :super_admin, organization: nil)) },
    "super_admin у контексті своєї" => ->(_people) { entry_inside(own) },
    "машина" => ->(people) { { headers: { "Authorization" => "Bearer #{people["admin"].generate_token_for(:m2m_access)}" } } }
  }

  # Що дозволено за правом.
  let(:allowed) do
    platform = [ "super_admin без контексту", "super_admin у контексті своєї" ]
    {
      [ "organizations#index", %i[counted foreign] ] => [ platform, "реєстр усіх організацій" ],
      [ "organizations#show", %i[foreign oracle] ] => [ platform, "профіль організації з того ж реєстру" ],
      [ "organizations#switch", %i[foreign oracle touched] ] => [ platform, "вхід у чужу організацію лишає слід у ЇЇ журналі" ],
      [ "tree_families#index", %i[counted] ] => [ platform.first(1), "поза контекстом породу лічать по всій платформі (`04_03 §4.1` №29)" ],
      [ "audit_logs#index", %i[outsider] ] => [ [ "admin", platform.last ], "журнал називає людину без імені адресою (скіл `backend` #27)" ],
      [ "audit_logs#show", %i[outsider] ] => [ [ "admin", platform.last ], "те саме" ],
      [ "tree_families#create", %i[shared] ] => [ platform, "писач спільного довідника — лише super_admin (`04_03 §3.1`)" ],
      [ "tree_families#update", %i[shared] ] => [ platform, "те саме" ],
      [ "firmwares#create", %i[shared] ] => [ platform, "те саме" ],
      [ "firmwares#deploy", %i[shared] ] => [ [ "admin", platform.last ], "ліс свій, а позначка чинної версії одна на платформу; читає її лише лічильник розбіжності" ],
      [ "provisioning#register", %i[shared] ] => [ [ "forester", "admin", platform.last ], "лічильник дерев породи по всій платформі; сторінки його не друкують" ]
    }
  end
  let(:verdicts) do
    {
      foreign: "видно чужу організацію",
      outsider: "видно пошту людини ззовні",
      counted: "сторінка змінилась, щойно зʼявилась чужа організація",
      oracle: "чужий номер відповідає інакше, ніж неіснуючий",
      touched: "чіпає чуже",
      shared: "міняє спільне для всіх організацій",
      crash: "500"
    }
  end
  # Рядок тут нічий, тож сліду чужої організації не несе, — а змінити його означає змінити його всім.
  let(:shared) do
    {
      "active_storage_variant_records" => "мініатюра — похідне від фото",
      "bio_contract_firmwares" => "каталог прошивок один на всіх (`04_03 §3.1`)",
      "ethereum_anchors" => "якір — корінь над усіма організаціями разом",
      "replay_nonces" => "дайджест підпису, без власника",
      "system_parameters" => "параметри платформи",
      "tiny_ml_models" => "каталог моделей",
      "tree_families" => "довідник порід один на всіх (`04_03 §3.1`)"
    }
  end
  let(:found) { [] }
  # Кожен запит відкочено, тож база до нього та сама.
  let(:baseline) { rows }

  before { prepare_matrix }

  viewers.each do |viewer, enter|
    it "#{viewer} не бачить чужої організації й нічого в ній не міняє" do
      people = build_world(own, heard_by: foreign.uid, person: outsider)
      me = instance_exec(people, &enter)
      alone = pages_without_neighbour(me)
      neighbour = entry_of(build_world(foreign, heard_by: own.uid)["admin"])

      compare_pages(alone, me, neighbour)
      send_foreign_numbers(alone, me)
      act_at_home(me)

      expect_only(allowed.select { |_, (who, _why)| who.include?(viewer) }.keys.to_h)
    end
  end

  # Чуже називають не лише адресою. Кожен параметр, який дія справді читає, × кожне імʼя чужого запису: важити воно мусить
  # рівно стільки, скільки неіснуюче. Роль одна, бо організація запиту в усіх береться з `acting_organization!`, і формат
  # один, бо параметр читають до його вибору. 🔒 Стеля: гілки, куди не заходить жодне тіло з `requests`.
  it "чуже імʼя в параметрі — те саме, що неіснуюче" do
    build_world(own, heard_by: own.uid)
    build_world(foreign, heard_by: foreign.uid)
    me = entry_inside(own)

    requests.each do |route, body|
      read = keys_read { ask(route, own_numbers(route), format: "html", as: me, params: body) }
      # Форма — тека, а не значення; номери адреси перебрано вище; мову читає кожна сторінка, а запису вона не називає.
      keys = read - body.select { |_, value| value.is_a?(Hash) }.keys - route.segments.map { |segment| segment[1..].to_sym } - [ :locale ]
      keys.product(names_of(foreign).zip(names_of(nobody))) { |key, names| put_name(route, body, key, names, me) }
    end

    expect_only(
      # Пристрій за номером рядка: чужий — 404, неіснуючий — 422 (`04_03 §5.11`).
      "maintenance_records#create maintainable_id" => %i[oracle], "maintenance_records#update maintainable_id" => %i[oracle],
      # UID пристрою один на всю платформу: зайнятий — 409, хоч би чий, а вільний реєструють за собою (`04_03 §5.2`).
      "provisioning#register hardware_uid" => %i[oracle],
      # Кадр пристрою їде в чергу як є: чий він, судить воркер.
      "helium_sos#create dev_eui" => %i[touched], "helium_sos#create payload" => %i[touched],
      "helium_sos#create reported_at" => %i[touched], "telemetry#gateway_uplink payload" => %i[touched],
      # Масив там, де одне число, — складений руками запит: 500, і нічого не зроблено.
      "firmwares#deploy canary_percentage" => %i[crash], "trees#chronicle page" => %i[crash]
    )
  end

  # --- ЧИ ВМІЄ МАТРИЦЯ ВПАСТИ ---

  # Дія, що спинилась на власній відмові, нічого чужого не зачепить і без гарда, — а редирект із відмовою схожий на успіх.
  it "свій номер відчиняє кожну сторінку, і кожна дія лишає слід" do
    build_world(own, heard_by: own.uid)
    me, before = entry_inside(own), rows

    idle = requests.reject { |route, body|
      formats.keys.any? { |format|
        answer = ask(route, own_numbers(route), format:, as: me, params: body)
        route.read? ? answer.status < 400 : answer.aired.any? || answer.rows != before
      }
    }

    expect(idle.map { |route, _| route.action }).to contain_exactly(
      "m2m_auth#create", "m2m_auth#refresh", # видають токен і нічого не пишуть — `m2m_auth_controller_spec`
      "alerts#claim", # тривога вже за людиною: інакше стояв би `release`
      # Другий фактор і токен із листа — `credential_revocation_matrix_spec`.
      "mfa_challenges#create", "mfa_setups#update", "mfa_setups#rotate_recovery_codes", "account_security#toggle_mfa", "passwords#update"
    )
  end

  it "кожну канарку друкує якась сторінка — своїм" do
    mine = entry_of(build_world(foreign, heard_by: foreign.uid)["super_admin"])
    pages = RouteMatrix.routes.select(&:read?).product(formats.keys).map { |route, format|
      ask(route, route.segments.map { foreign.number }, format:, as: mine).shown
    }.join.force_encoding("UTF-8").scrub

    canaries = {
      "організація" => "org", "пошта рахунків" => "@billing.example", "кластер" => "cluster", "регіон" => "region", "людина" => "User",
      "пошта людини" => "-forester@example.com", "актуатор" => "valve", "нотатка" => "note on the visit", "журнал" => "audit",
      "інсайт" => "summary", "прогноз" => "forecast", "фото" => ".jpg"
    }.transform_values { |tail| /#{foreign.name}\d?\s?#{Regexp.escape(tail)}/i }.merge(
      "DID" => /#{foreign.did}/, "UID" => /#{foreign.uid}/, "номер" => %r{/#{foreign.number}\b}, "широта" => /57\.42/, "довгота" => /27\.24/,
      "імʼя стріму" => /_org_#{foreign.number}_/
    )
    expect(canaries.reject { |_, canary| pages.match?(canary) }.keys).to be_empty
  end

  it "таблиці без чужого рядка — лише спільні для платформи" do
    build_world(foreign, heard_by: foreign.uid)

    expect(tables - rows.grep(foreign.traces).map { |row| row.split.first }).to match_array(shared.keys)
  end

  # Вмонтований Rack-застосунок ходить повз контролери, тож матриця його не судить: у кожного власна спека.
  it "вмонтованих застосунків рівно два" do
    mounted = Rails.application.routes.routes.reject { |route| route.defaults[:controller] }.map { |route| route.path.spec.to_s }

    expect(mounted).to contain_exactly("/cable", "/sidekiq") # connection_spec · sidekiq_web_spec
  end

  # --- КРОКИ ---

  # Формат, на який сторінка каже 406, вона не вміє — далі його не питаємо.
  def pages_without_neighbour(me)
    RouteMatrix.routes.select(&:read?).product(formats.keys).to_h { |route, format|
      [ [ route, format ], ask(route, own_numbers(route), format:, as: me) ]
    }.reject { |_, answer| answer.status == 406 }
  end

  # Спершу кеш прогріває сусід, потім дивиться свій — і бачить те саме, що й до появи сусіда. Відмова стоїть раніше за дані,
  # тож удруге її не питаємо.
  def compare_pages(alone, me, neighbour)
    alone.reject { |_, before| before.status >= 400 }.each do |(route, format), before|
      ask(route, route.segments.map { foreign.number }, format:, as: neighbour)
      after = ask(route, own_numbers(route), format:, as: me, warm: true)
      judge(route, format, after)
      note(route, format, :counted, difference(before.comparable, after.comparable)) if before.comparable != after.comparable
    end
  end

  # Чужий номер — у кожному сегменті адреси, поруч зі своїм теж. У відповіді його друкують крихти, тож шукаємо решту.
  def send_foreign_numbers(alone, me)
    RouteMatrix.routes.product(formats.keys).each do |route, format|
      next if route.read? && !alone.key?([ route, format ])

      ([ foreign.number, own.number ].repeated_permutation(route.segments.size).to_a - [ own_numbers(route) ]).each do |numbers|
        answer, missing = [ numbers, numbers.map { |number| number == foreign.number ? nobody.number : number } ].map { |sent|
          ask(route, sent, format:, as: me, params: valid_params(route.action))
        }
        judge(route, format, answer, answer.shown.gsub(foreign.number.to_s, ""))
        note(route, format, :oracle, difference(missing.comparable, answer.comparable)) if missing.comparable != answer.comparable
      end
    end
  end

  # Своя дія, яка справді спрацьовує, чужого не чіпає.
  def act_at_home(me)
    requests.reject { |route, _| route.read? }.product(formats.keys).each do |(route, body), format|
      judge(route, format, ask(route, own_numbers(route), format:, as: me, params: body))
    end
  end

  # Масив «свій і чужий» — окреме імʼя: для `exists?(id: …)` він уже свій, а `where(id: …)` бере обидва.
  def names_of(world) = [ *world.names, [ own.number, world.number ] ]

  # Імʼя — і в корені запиту, і в його формі: де саме дія його читає, байдуже. Цифр відповіді не порівнюємо: номер щойно
  # створеного рядка щоразу інший.
  def put_name(route, body, key, names, me)
    answer, missing = names.map { |name|
      params = body.transform_values { |value| value.is_a?(Hash) ? value.merge(key => name) : value }.merge(key => name)
      ask(route, own_numbers(route), format: "html", as: me, params:)
    }
    judge(route, "html", answer, answer.shown.gsub(/#{Array(names.first).last}/i, ""), key:, sent: names.first)
    one, other = [ missing, answer ].map { |reply| reply.comparable.gsub(/\d+/, "0") }
    note(route, "html", :oracle, difference(one, other), key:) if one != other
  end

  # Надіслане нами рядок бази законно тримає значенням, а посиланням (колонка `*_id`) — ні. Черзі й ефіру не прощаємо нічого:
  # воркер про організацію того, хто питав, не знає.
  def judge(route, format, answer, seen = answer.shown, key: nil, sent: nil)
    { foreign: foreign.traces, outsider: /#{outsider.email_address}/ }.each do |verdict, traces|
      note(route, format, verdict, readable(seen[/.{0,60}(?:#{traces.source}).{0,60}/i]), key:) if seen.match?(traces)
    end
    left, name = answer.rows || baseline, Array(sent).last
    gone, fresh = baseline - left, left - baseline
    changed = fresh.map { |row| name ? row.gsub(/"#{name}\\?"|(?<!_id)": #{name}/i, "") : row }
    touched = gone.grep(foreign.traces) + (changed + answer.aired).grep(foreign.traces)
    note(route, format, :touched, touched.first[0, 200], key:) if touched.any?
    # Параметри перебирає super_admin, якому спільне дозволено, тож за роллю судить лише обхід маршрутів.
    common = key ? [] : (fresh + gone).select { |row| shared.key?(row[/\w+/]) }
    note(route, format, :shared, common.first[0, 200]) if common.any?
    note(route, format, :crash, sent && "на #{sent}", key:) if answer.status == 500
  end

  def note(route, format, verdict, details = "", key: nil)
    found << [ [ route.action, key ].compact.join(" "), verdict, "#{route} [#{format}] #{key} — #{verdicts.fetch(verdict)} #{details}" ]
  end

  # Звіряється РІВНІСТЮ: дозвіл, який не знадобився, червоніє так само, як витік.
  def expect_only(allowed)
    pairs = allowed.flat_map { |place, kinds| [ place ].product(kinds) }
    surplus = found.reject { |place, verdict, _| pairs.include?([ place, verdict ]) }.map(&:last).uniq
    unused = pairs - found.map { |note| note.first(2) }
    problems = surplus + unused.map { |place, verdict| "#{place}: «#{verdicts.fetch(verdict)}» дозволено, а не знадобилось" }
    expect(problems).to be_empty, problems.join("\n")
  end

  def own_numbers(route) = route.segments.map { own.number }

  def difference(from, to)
    at = (0...[ from.size, to.size ].min).find { |index| from[index] != to[index] } || [ from.size, to.size ].min
    "«#{readable(from[[ at - 40, 0 ].max, 90])}» ⟷ «#{readable(to[[ at - 40, 0 ].max, 90])}»"
  end

  # Відповідь буває й байтами фото, тож у повідомлення іде лише те, що друкується.
  def readable(bytes) = bytes.to_s.dup.force_encoding("UTF-8").scrub("?").gsub(/[^[:print:]]/, " ").squish
end

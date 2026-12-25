# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

# Кожен маршрут живого роутера × кожна роль × кожен формат, який уміють контролери, — у присутності другої організації
# (`04_03 §3.1`). Приклад про окремий контролер червоніє лише там, де його хтось написав; тут новий маршрут входить сам.
#
# Вироків кілька (`VERDICTS`), і судять вони разом: канарка бачить імʼя, але не лічильник; порівняння сторінок — лічильник,
# але не відповідь на чужий номер; а звірка з неіснуючим номером ловить знятий скоуп і там, де дія спинилась на власній
# валідації, тобто не показала й не змінила нічого.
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

  # Що видно за правом. Звіряється РІВНІСТЮ: дозвіл, який не знадобився, червоніє так само, як витік.
  let(:allowed) do
    platform = [ "super_admin без контексту", "super_admin у контексті своєї" ]
    {
      [ "organizations#index", %i[counted foreign] ] => [ platform, "реєстр усіх організацій" ],
      [ "organizations#show", %i[foreign oracle] ] => [ platform, "профіль організації з того ж реєстру" ],
      [ "organizations#switch", %i[foreign oracle touched] ] => [ platform, "вхід у чужу організацію лишає слід у ЇЇ журналі" ],
      [ "tree_families#index", %i[counted] ] => [ platform.first(1), "поза контекстом породу лічать по всій платформі (`04_03 §4.1` №29)" ],
      [ "audit_logs#index", %i[outsider] ] => [ [ "admin", platform.last ], "журнал називає людину без імені адресою (скіл `backend` #27)" ],
      [ "audit_logs#show", %i[outsider] ] => [ [ "admin", platform.last ], "те саме" ]
    }
  end
  let(:verdicts) do
    {
      foreign: "видно чужу організацію",
      outsider: "видно пошту людини ззовні",
      counted: "сторінка змінилась, щойно зʼявилась чужа організація",
      oracle: "чужий номер відповідає інакше, ніж неіснуючий",
      touched: "чіпає чуже",
      crash: "500"
    }
  end
  let(:found) { Hash.new { |hash, action| hash[action] = [] } }
  let(:untouched) { rows.grep(foreign.traces) }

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

      expected = allowed.select { |_, (who, _why)| who.include?(viewer) }.keys.to_h
      expect(found.transform_values { |notes| notes.map(&:first).uniq.sort }).to eq(expected), <<~MSG
        #{viewer} — поза дозволеним:
        #{found.flat_map { |action, notes| notes.reject { |verdict, _| expected[action]&.include?(verdict) }.map(&:last) }.uniq.join("\n")}
        Дозволено, а не знадобилось: #{expected.reject { |action, kinds| (kinds - found[action].map(&:first)).empty? }.keys.join(", ")}
      MSG
    end
  end

  # --- ЧИ ВМІЄ МАТРИЦЯ ВПАСТИ ---

  it "свій номер відчиняє кожен маршрут, і кожна дія спрацьовує" do
    build_world(own, heard_by: own.uid)
    me = entry_inside(own)

    shut = RouteMatrix.routes.filter_map { |route|
      statuses = formats.keys.map { |format| ask(route, own_numbers(route), format:, as: me, params: valid_params(route.action)).status }
      "#{route}: #{statuses.join(", ")}" if statuses.all? { |status| status >= 400 }
    }

    # Токен машини видає лише підпис Ed25519 — `m2m_auth_controller_spec`.
    expect(shut).to contain_exactly(start_with("POST /api/v1/auth/m2m_token:"))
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
    shared = {
      "active_storage_variant_records" => "мініатюра — похідне від фото",
      "bio_contract_firmwares" => "каталог прошивок один на всіх (`04_03 §3.1`)",
      "ethereum_anchors" => "якір — корінь над усіма організаціями разом",
      "replay_nonces" => "дайджест підпису, без власника",
      "system_parameters" => "параметри платформи",
      "tiny_ml_models" => "каталог моделей",
      "tree_families" => "довідник порід один на всіх (`04_03 §3.1`)"
    }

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
      note(route, format, :counted, difference(before, after)) if before.comparable != after.comparable
    end
  end

  # Чужий номер — у кожному сегменті адреси, поруч зі своїм теж. У відповіді його друкують крихти, тож шукаємо решту.
  def send_foreign_numbers(alone, me)
    RouteMatrix.routes.product(formats.keys).each do |route, format|
      next if route.read? && !alone.key?([ route, format ])

      ([ foreign.number, own.number ].repeated_permutation(route.segments.size).to_a - [ own_numbers(route) ]).each do |numbers|
        answer, missing = [ numbers, numbers.map { |number| number == foreign.number ? nobody : number } ].map { |sent|
          ask(route, sent, format:, as: me, params: valid_params(route.action))
        }
        judge(route, format, answer, answer.shown.gsub(foreign.number.to_s, ""))
        note(route, format, :oracle, difference(missing, answer)) if missing.comparable != answer.comparable
      end
    end
  end

  # Своя дія, яка справді спрацьовує, чужого не чіпає.
  def act_at_home(me)
    RouteMatrix.routes.reject(&:read?).product(formats.keys).each do |route, format|
      judge(route, format, ask(route, own_numbers(route), format:, as: me, params: valid_params(route.action)))
    end
  end

  def judge(route, format, answer, seen = answer.shown)
    { foreign: foreign.traces, outsider: /#{outsider.email_address}/ }.each do |verdict, traces|
      note(route, format, verdict, readable(seen[/.{0,60}(?:#{traces.source}).{0,60}/i])) if seen.match?(traces)
    end
    touched = answer.touched(foreign)
    note(route, format, :touched, (touched - untouched).first.to_s[0, 200]) if touched != untouched
    note(route, format, :crash) if answer.status == 500
  end

  def note(route, format, verdict, details = "")
    found[route.action] << [ verdict, "#{route} [#{format}] — #{verdicts.fetch(verdict)} #{details}" ]
  end

  def own_numbers(route) = route.segments.map { own.number }

  def difference(one, other)
    from, to = one.comparable, other.comparable
    at = (0...[ from.size, to.size ].min).find { |index| from[index] != to[index] } || [ from.size, to.size ].min
    "«#{readable(from[[ at - 40, 0 ].max, 90])}» ⟷ «#{readable(to[[ at - 40, 0 ].max, 90])}»"
  end

  # Відповідь буває й байтами фото, тож у повідомлення іде лише те, що друкується.
  def readable(bytes) = bytes.to_s.dup.force_encoding("UTF-8").scrub("?").gsub(/[^[:print:]]/, " ").squish
end

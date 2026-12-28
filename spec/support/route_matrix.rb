# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

# Машина матриць `spec/security`: маршрути — з живого роутера, рядки — з двох організацій, зведених одним будівником.
# Перший запис кожного роду має в організації ТОЙ САМИЙ номер, тож маршрут дістає чужий запис без мапи «маршрут → модель»,
# яка відставала б від дерева.
module RouteMatrix
  Route = Data.define(:verb, :path, :action) do
    def read? = verb == "GET"
    def segments = path.scan(/[:*]\w+/)
    def fill(numbers) = segments.zip(numbers).reduce(path) { |filled, (segment, number)| filled.sub(segment, number.to_s) }
    def to_s = "#{verb} #{path}"
  end

  # За чим організацію впізнають у відповіді, черзі чи рядку бази: номер — у посиланнях і зовнішніх ключах, імʼя — в назвах,
  # пошті й нотатках, DID і UID, координати — перші знаки, бо решту сторінки округлюють. ⛔ Голого hex серед слідів немає:
  # випадковий HMAC чи номер запиту колись із ним збігся б.
  # Кластерів і вимірів у двох організацій різна кількість і різні числа: однакові світи ховали б спільний ключ кешу.
  World = Data.define(:number, :name, :hex, :latitude, :longitude, :clusters, :voltage_mv, :health) do
    def traces
      place = Regexp.union([ latitude, longitude ].map { |degrees| degrees.to_s[0, 5] }).source
      /#{number / 10}\d|#{name}|SNET-(?:Q-)?#{hex}|#{place}/i
    end

    def did(copy = 0) = "SNET-#{hex}#{copy}"
    def uid(copy = 0) = "SNET-Q-#{hex}#{copy}"

    # Чим клієнт може назвати запис організації.
    def names = [ number.to_s, did, uid ]
  end

  # `shown` — усе, що дістав глядач; `comparable` — те саме без законно випадкового; `rows` — уся база одразу після запиту;
  # `aired` — джоби й ефір, які він поставив. Транзакцію, яку зірвала база, вже не прочитати: `rows` тоді `nil`, а про відмову
  # каже статус.
  Answer = Data.define(:status, :shown, :comparable, :rows, :aired)

  # Номери — в межах `int4`: ним тримають замок ланцюга журналу (`AuditLog.lock_chain!`).
  OWN     = World.new(number: 1_410_000_001, name: "Homewood", hex: "A1B2C3D", latitude: 49.424242, longitude: 32.062424,
                      clusters: 1, voltage_mv: 3111, health: 0.77)
  FOREIGN = World.new(number: 1_730_000_001, name: "Farwood", hex: "F0E1D2C", latitude: 57.424242, longitude: 27.242424,
                      clusters: 2, voltage_mv: 3666, health: 0.33)
  # Те саме, чого немає ні в кого.
  NOBODY  = OWN.with(number: 1_990_000_001, name: "Nowhere", hex: "E0F1C2D")

  PASSWORD = "password12345"

  # Новий `format.csv` матриця попросить сама.
  FORMATS = Dir[Rails.root.join("app/controllers/**/*.rb")]
            .flat_map { |file| File.read(file).scan(/\bformat\.(\w+)/) }.flatten.uniq.without("any")
            .index_with { |name| Mime[name].to_s }.freeze

  # `PUT` — дзеркало `PATCH` від `resources`: той самий шлях і екшен.
  def self.routes
    @routes ||= Rails.application.routes.routes.select { |route| route.defaults[:controller] }.flat_map { |route|
      path = route.path.spec.to_s.delete_suffix("(.:format)")
      action = "#{route.defaults[:controller].delete_prefix("api/v1/")}##{route.defaults[:action]}"
      (route.verb.presence || "GET|POST").split("|").map { |verb| Route.new(verb:, path:, action:) }
    }.uniq { |route| [ route.path, route.action, route.read? ] }
  end

  # У блоках RSpec константи модуля не видно — лише методи.
  def own = OWN
  def foreign = FOREIGN
  def nobody = NOBODY
  def formats = FORMATS

  # Людина з платформи, яка діяла в організації глядача. Імені в профілі немає, тож видати її може лише пошта.
  attr_reader :outsider

  # --- СВІТИ ---

  # Спільне для всіх організацій (порода, прошивка) і людина з платформи.
  def build_platform
    @family = create(:tree_family, id: OWN.number)
    @firmware = create(:bio_contract_firmware, id: OWN.number)
    @outsider = create(:user, :super_admin, organization: nil, first_name: nil, last_name: nil, email_address: "outsider@platform.example")
  end

  # Організація з усіма родами записів. Останній кадр її дерева приніс `heard_by`, а на її рядках діяла `person`: радіо
  # меж організацій не знає, а super_admin їх законно переходить, — саме цими двома стежками чуже опиняється у своєму.
  def build_world(world, heard_by:, person: nil)
    organization = create(:organization, id: world.number, name: "#{world.name} org", billing_email: "#{world.name}@billing.example")
    # Перший номер має лісник: записи й журнал ведуть від нього, тож фільтр за людиною мусить когось знайти.
    people = User.roles.keys.partition { |role| role == "forester" }.flatten.each_with_index.to_h { |role, index|
      [ role, create(:user, id: world.number + index, role:, organization:, first_name: world.name,
                            email_address: "#{world.name}-#{role}@example.com") ]
    }
    person ||= people["forester"]
    world.clusters.times { |copy| build_cluster(world, copy, organization:, people:, person:, heard_by:) }
    create(:audit_log, id: world.number, organization:, user: person, auditable: organization, metadata: { note: "#{world.name} audit" })
    create(:session, id: world.number, user: people["subscriber"])
    people
  end

  # Кластер із шлюзом, деревом і всім, що на них висить.
  def build_cluster(world, copy, organization:, people:, person:, heard_by:)
    id, name, place = world.number + (copy * 5), "#{world.name}#{copy}", { latitude: world.latitude, longitude: world.longitude }
    corner = [ world.longitude, world.latitude ]
    ring = [ corner, [ corner[0] + 0.0001, corner[1] ], [ corner[0] + 0.0001, corner[1] + 0.0001 ], corner ]
    cluster = create(:cluster, id:, organization:, name: "#{name} cluster", region: "#{name} region", health_index: world.health,
                               geojson_polygon: { type: "Polygon", coordinates: [ ring ] })
    tree = create(:tree, id:, cluster:, tree_family: @family, did: world.did(copy), last_seen_at: 1.minute.ago,
                         latest_voltage_mv: world.voltage_mv, latest_stress_index: 0.4, **place)
    gateway = create(:gateway, id:, cluster:, uid: world.uid(copy), latest_voltage_mv: world.voltage_mv, pending_firmware_id: @firmware.id, **place)
    [ tree, gateway ].each { |device| HardwareKeyService.provision(device) }
    CcmReplayWindow.admit!(device_uid: tree.did, key_epoch: 0, frame_counter: 1)
    create(:telemetry_log, id:, tree:, fc: 1, queen_uid: heard_by)
    create(:gateway_telemetry_log, id:, gateway:)
    QattEnvelope.record!(envelope: name, gateway:, public_key_hex: "ab" * 32, received_at: Time.current)
    create(:provisioning_session, id:, operator: people["admin"], supervisor: people["super_admin"], device_uid: tree.did)

    fire = create(:ews_alert, :fire, id:, cluster:, tree:, assignee: person, assigned_at: 1.hour.ago)
    create(:ews_alert, id: id + 1, cluster:, tree: nil, alert_type: :queen_offline, severity: :critical, message_key: "queen_offline",
                       message_params: { uid: gateway.uid, last_seen_at: 1.hour.ago.iso8601 })
    actuator = create(:actuator, id:, gateway:, name: "#{name} valve")
    create(:actuator_command, id:, actuator:, user: person, status: :confirmed)
    record = create(:maintenance_record, id:, maintainable: tree, user: person, ews_alert: fire, notes: "#{name} note on the visit",
                                         performed_at: 1.day.ago, **place)
    record.photos.attach(io: file_fixture("test_photo.jpg").open, filename: "#{name}.jpg", content_type: "image/jpeg")
    record.photos_attachments.update_all(id:)
    record.update_columns(updated_at: 1.day.ago)
    create(:ai_insight, id:, analyzable: tree, stress_index: 0.4, summary: "#{name} summary")
    create(:ai_insight, id: id + 1, analyzable: cluster, insight_type: :drought_probability, target_date: Date.current + 2,
                        probability_score: 66, summary: "#{name} forecast")
  end

  # Тіло, з яким дія справді спрацьовує: без нього вона спинилась би на власній валідації, і «чуже незмінне» нічого б не
  # доводило.
  def valid_params(action)
    {
      "account_security#change_password" => { current_password: PASSWORD, new_password: "another-long-one", new_password_confirmation: "another-long-one" },
      "account_security#erase_account" => { current_password: PASSWORD },
      "actuators#execute" => { action_payload: "OPEN", duration_seconds: 60 },
      "firmwares#create" => { firmware: { version: "9.9.9", bytecode_payload: "AABB", target_hardware_type: "Tree", wire_era: "ecb" } },
      "helium_sos#create" => { dev_eui: "AABBCCDDEEFF0011", payload: "AAAA" },
      "locales#update" => { locale: "lt" },
      "maintenance_records#attest" => { content_version: 1.day.ago.utc.iso8601(6) },
      "maintenance_records#create" => { maintenance_record: { maintainable_type: "Tree", maintainable_id: OWN.number, action_type: "inspection",
                                                              performed_at: 1.hour.ago.iso8601, notes: "routine visit" } },
      "maintenance_records#update" => { maintenance_record: { notes: "routine visit, corrected" } },
      "passwords#create" => { email: "#{OWN.name}-forester@example.com" },
      "provisioning#register" => { provisioning: { device_type: "tree", hardware_uid: "0123456789ABCDEF01234567", cluster_id: OWN.number,
                                                   family_id: OWN.number, latitude: OWN.latitude, longitude: OWN.longitude } },
      "sessions#create" => { email: "#{OWN.name}-forester@example.com", password: PASSWORD },
      "settings#update" => { organization: { name: "renamed" } },
      "telemetry#gateway_uplink" => { payload: "AAAA" },
      "tree_families#create" => { tree_family: { name: "new family" } },
      "tree_families#update" => { tree_family: { name: "renamed family" } }
    }.fetch(action, {})
  end

  # Кожна дія кожною своєю гілкою. Гілка за типом пристрою читає той самий ключ інакше, а пара «тип і номер» діє лише разом —
  # самим тілом вище туди не зайти.
  def requests
    branches = {
      "maintenance_records#index" => { maintainable_type: "Tree", maintainable_id: OWN.number },
      "maintenance_records#new" => { maintainable_type: "Gateway", maintainable_id: OWN.number },
      "provisioning#register" => { provisioning: { device_type: "gateway", hardware_uid: "SNET-Q-0A1B2C3D", cluster_id: OWN.number,
                                                   latitude: OWN.latitude, longitude: OWN.longitude } }
    }
    RouteMatrix.routes.flat_map { |route| [ valid_params(route.action), *branches.values_at(route.action).compact ].map { |body| [ route, body ] } }
  end

  # --- ЗАПИТ ---

  # Сотні сторінок — обхід, а не N+1 однієї; помилки малюються як у production, без сторінки налагодження.
  def prepare_matrix
    Prosopite.finish
    allow(Rails.application).to receive(:env_config).and_wrap_original do |env_config|
      env_config.call.merge("action_dispatch.show_detailed_exceptions" => false)
    end
    freeze_time
    build_platform
  end

  def entry_of(user)
    reset!
    sign_in_via_form(user, password: PASSWORD)
    { cookie: cookies[session_cookie] }
  end

  # super_admin, що перемкнувся в організацію: контекст несе cookie, а не рядок людини.
  def entry_inside(world)
    entry_of(create(:user, :super_admin, organization: nil))
    post "/organizations/#{world.number}/switch"
    { cookie: cookies[session_cookie] }
  end

  def ask(route, numbers, format:, as: {}, params: {}, warm: false)
    aside(as:, warm:) do
      process(route.verb.downcase.to_sym, route.fill(numbers), params:, headers: { "Accept" => FORMATS.fetch(format), **as.fetch(:headers, {}) })
      torn = ActiveRecord::Base.connection.raw_connection.transaction_status == PG::PQTRANS_INERROR
      Answer.new(status: response.status, shown:, comparable:, rows: (rows unless torn), aired:)
    end
  end

  # Чистий браузер, холодний кеш (крім `warm:`) і власна точка збереження. `joinable: false` лишає колбеки коміту живими, а
  # відкат робить порядок запитів неважливим: вихід чи нова мова не дістаються наступному.
  def aside(as: {}, warm: false)
    reset!
    cookies[session_cookie] = as[:cookie] if as[:cookie]
    Rails.cache.clear unless warm
    forget_side_effects
    result = nil
    ActiveRecord::Base.transaction(requires_new: true, joinable: false) do
      result = yield
      raise ActiveRecord::Rollback
    end
    result
  end

  # Уся база рядками тексту: слід шукають у рядку цілком, без різниці, у якій він колонці.
  def rows
    ActiveRecord::Base.connection.select_values(tables.map { |table| "SELECT '#{table} ' || to_jsonb(t)::text AS row FROM #{table} t" }.join(" UNION ALL ") + " ORDER BY row")
  end

  # Партиції — частини своїх таблиць, `spatial_ref_sys` наповнює PostGIS.
  def tables
    @tables ||= ActiveRecord::Base.connection.select_values(<<~SQL.squish) - %w[schema_migrations ar_internal_metadata spatial_ref_sys]
      SELECT relname FROM pg_class WHERE relkind IN ('r', 'p') AND NOT relispartition AND relnamespace = 'public'::regnamespace ORDER BY relname
    SQL
  end

  # Які параметри дія справді читає, каже сам застосунок, — тож новий ключ входить у матрицю без нас.
  def keys_read
    keys = []
    traces = %i[[] permit expect fetch dig slice].map { |reader|
      TracePoint.new(:call) { |call| keys << call.parameters.map { |_, name| call.binding.local_variable_get(name) } }
                .tap { |trace| trace.enable(target: ActionController::Parameters.instance_method(reader)) }
    }
    yield
    keys.to_s.scan(/\w+/).uniq.map(&:to_sym)
  ensure
    traces.each(&:disable)
  end

  private

  def session_cookie = Rails.application.config.session_options[:key]

  def aired
    (Sidekiq::Job.jobs + ActiveJob::Base.queue_adapter.enqueued_jobs + ActionCable.server.pubsub.send(:channels_data).to_a).map(&:to_s)
  end

  def forget_side_effects
    Sidekiq::Job.clear_all
    ActiveJob::Base.queue_adapter.enqueued_jobs.clear
    ActionCable.server.pubsub.clear
  end

  # Сесія теж: flash, який побачить наступна сторінка, лежить у шифрованій cookie.
  def shown
    raw = [ response.body, response.headers.to_h, request.session.to_hash ].map { it.to_s.b }.join("\n")
    opened = unwrap(raw)
    [ raw, opened, unwrap(opened) ].join("\n")
  end

  # Підписане імʼя стріму — ключ до подій організації, а лежить воно в base64 (для запису — двічі).
  def unwrap(text) = text.scan(%r{[A-Za-z0-9+/]{16,}}).map { it.unpack1("m") }.join("\n")

  # Без nonce політики, одноразового ключа форми й імені, яке ми самі поклали в запит (його друкують крихти й форми).
  def comparable
    [ response.status, response.location, response.body ].map { it.to_s.b }.join("\n")
      .gsub(/(?:nonce|content)="[A-Za-z0-9+\/]{22}=="/, "").gsub(/\h{8}(?:-\h{4}){3}-\h{12}/, "UUID")
      .gsub(/#{(FOREIGN.names + NOBODY.names).join("|")}/i, "N")
  end
end

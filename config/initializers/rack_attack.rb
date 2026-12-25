# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

# = Rack::Attack — Enterprise DDoS / Brute-Force / Bot-Scanner Shield
#
# Protects the SilkenNet platform against:
#   • Volumetric DDoS (global throttle per IP, per session once signed in)
#   • Telemetry endpoint spam (burst-tolerant per-gateway throttle)
#   • Credential stuffing / vulnerability scanning (Fail2Ban on 404s and refused attempts)
#
# Cache store: RedisCacheStore in dev+prod, MemoryStore in test.
# Redis is REQUIRED, not incidental. Puma runs clustered (WEB_CONCURRENCY=2-4
# forked workers, even at replica count:1), so both the per-IP throttle counters
# AND the fail2ban 401/404 `increment` must be shared + ATOMIC across processes.
# An in-process MemoryStore would fragment both — throttle limits inflate ×N and
# the fail2ban threshold is never reached (scanners never banned); SolidCache's
# increment is not atomic either. Redis is the only correct store here.
#
# 🔴 ONE LOGICAL DATABASE, separated by a key namespace [INF.22]. This block used
# to rewrite the URL path to `/2`, on the assumption that numbered Redis
# databases keep the rate-limit counters away from Sidekiq (/0) and Kredis (/1).
# Upstash exposes exactly one: `SELECT 2` answers `ERR Only 0th database is
# supported!` (measured against our own instance 2026-08-30). The isolation was
# never going to exist in production; the namespace below is what replaces it.
#
# 🔴 AND THE FAILURE MODE IS WHY THIS MATTERS MORE THAN THE ADDRESS. Measured the
# same day: with the `/2` URL, `write`/`read`/`increment` all returned **nil with
# no exception** — `RedisCacheStore`'s failsafe swallows every `Redis::BaseError`.
# That is correct for a cache and wrong for a security counter: a nil read is
# indistinguishable from "this IP has no strikes", so a broken store does not
# degrade the shield, it silently REMOVES it — throttles never count, scanners
# are never banned, and the log stays empty. Hence `error_handler:` below: this
# store is not allowed to fail quietly. ⛔ Do not drop it to keep the block tidy.
#
# 🔴 DECLARED CEILING — REVOKED 2026-08-30, and the reason is worth keeping, because
# the ceiling was not stale, it was WRONG FROM BIRTH. It read: "Upstash is NOT
# same-region, so every throttle check pays a cross-region RTT… a same-region Redis
# sidecar is the real fix and is real infrastructure — gated on first public traffic."
# That verdict was written about a database that did not exist yet. Upstash offers GCP
# `europe-west1` (Belgium) — the same region as our Cloud SQL — so same-region cost one
# choice in a dropdown, not a sidecar and not infrastructure. `silkennet-canopy` lives
# there (verified 2026-09-01); the PRODUCTION instance does not exist yet — it is pending
# on the Upstash Free tier (one instance per account) and MUST be created in
# `europe-west1` too, because the region is chosen at creation and never again.
# ⚠️ This binds terraform: Cloud SQL must STAY in `europe-west1`
# (`terraform/variables.tf` default), or the property is lost without anything reddening.
#
# What survives from that block, because it was measured and is still true: an
# in-process store (MemoryStore / SolidCache) is not a cheaper version of this —
# it is INCORRECT for the reason above, and refusing it traded nothing.

# ---------------------------------------------------------------------------
# 1. CACHE STORE — distributed counters across all application nodes
# ---------------------------------------------------------------------------

# Named on purpose rather than inlined below: the production branch of this file
# never executes under RSpec (test uses MemoryStore), so an inline lambda would be
# unreachable by any behavioural pin — and "no pin" is exactly how the silent
# failure it exists to announce survived in the first place. Extracting it lets
# `spec/initializers/rack_attack_store_spec.rb` CALL it.
#
# 🔴 Власний обробник ЗАМІНЮЄ дефолт `RedisCacheStore`, а не доповнює його: дефолт логує й віддає помилку
# в `Rails.error`, звідки вона йде в Sentry; цей логує й рухає метрику правила
# `sn-alert-rate-limit-store-errors`. Тож, крім того правила, про сховище не скаже ніхто [INF.22].
# ⚠️ `.call` стоїть усередині `rescue` самого сховища, тож кинуте звідси виходить назовні: за мертвого
# Redis кожен запит дістав би 500. Аргументи названо строго — на мажорному бампі ActiveSupport звір їх.
RACK_ATTACK_STORE_ERROR_HANDLER = lambda { |method:, returning:, exception:|
  SilkenNet::Metrics::RATE_LIMIT_STORE_ERROR_TIMESTAMP.set(Time.current.to_i)
  Rails.logger.error(
    "[rack_attack] cache store #{method} failed — RATE LIMITING IS NOT ENFORCED " \
    "while this persists (returned #{returning.inspect}): " \
    "#{exception.class}: #{exception.message}"
  )
}

# 🔴 Redis, що мовчить, гірший за мертвий: відмова приходить одразу, а кожна з чотирьох операцій лімітера чекала б
# повний строк, ще до застосунку. Тож строк короткий, а після трьох невдач запобіжник пропускає сховище й пробує
# знову за кілька секунд. ⛔ Повтор (дефолт гема) не вимикай: сокет, закритий сервером у простої, став би помилкою
# сховища, тобто хибною тривогою «ліміт не діє».
RACK_ATTACK_STORE_OPTIONS = {
  namespace: "rack-attack",
  expires_in: 10.minutes,
  connect_timeout: 0.2,
  read_timeout: 0.2,
  write_timeout: 0.2,
  circuit_breaker: { error_threshold: 3, error_timeout: 5 },
  # Give the silence a voice. Without this the store's failsafe returns nil and
  # nothing anywhere records that the shield stopped counting.
  error_handler: RACK_ATTACK_STORE_ERROR_HANDLER
}.freeze

if Rails.env.test?
  # Use in-memory store for tests — no Redis dependency required.
  Rack::Attack.cache.store = ActiveSupport::Cache::MemoryStore.new
else
  Rack::Attack.cache.store = ActiveSupport::Cache::RedisCacheStore.new(
    # `RACK_ATTACK_REDIS_URL` is the lever for pointing the counters at a
    # SEPARATE Redis instance — the only real isolation from memory pressure.
    # ⚠️ It is NOT wired end-to-end yet: the var is absent from `config/deploy.yml`
    # and from both deploy workflows, so using it costs those two surfaces plus a
    # secret — not "no code change", as this comment claimed. Unset (today), the
    # counters share the one database with Sidekiq and Kredis, kept apart by the
    # namespace above.
    url: ENV.fetch("RACK_ATTACK_REDIS_URL") { ENV.fetch("REDIS_URL", "redis://localhost:6379/0") },
    **RACK_ATTACK_STORE_OPTIONS
  )
end

# ---------------------------------------------------------------------------
# 2. SAFELIST — never throttle/ban trusted traffic
#
# ⚠️ `request.ip` is the visitor only on the path through Cloudflare, and only while
# kamal-proxy forwards X-Forwarded-For (`proxy.forward_headers` in config/deploy.yml).
# Any request sent straight to the anchor's public IP — a plain one, nothing forged —
# carries the anchor's PRIVATE address, and the second rule below exempts it from every
# throttle and ban. The cure is the firewall (`allow_web`, terraform/vpc.tf: Cloudflare
# only), not this file. ⛔ Do not copy the hop count that guards `/metrics` (PrometheusCollector): in the
# TLS-fallback without Cloudflare every visitor looks like that, and one shared
# 300 / 5 min bucket would take the site down.
# ---------------------------------------------------------------------------
Rack::Attack.safelist("allow-localhost") do |request|
  ip = request.ip
  ip == "127.0.0.1" || ip == "::1"
end

Rack::Attack.safelist("allow-private-networks") do |request|
  ip = IPAddr.new(request.ip)

  # RFC 1918 + RFC 4193 private ranges
  [
    IPAddr.new("10.0.0.0/8"),
    IPAddr.new("172.16.0.0/12"),
    IPAddr.new("192.168.0.0/16"),
    IPAddr.new("fc00::/7")
  ].any? { |range| range.include?(ip) }
rescue IPAddr::Error # не лише `InvalidAddressError`: де замість адреси сміття, Rack віддає nil, а на ньому клас інший
  false
end

class Rack::Attack::Request
  # Лічать мережу, а не повну адресу: одна /64 — один клієнт, хоч би скільки адрес у ній він перебрав.
  def network
    SilkenNet::ClientNetwork.of(ip)
  end

  # Хто ввійшов, того рахуємо за сесією, а не за адресою, яку він ділить з усією конторою. `session_id` новий на
  # кожному вході, `ps` — на кожній зміні пароля, тож відкликана копія cookie чужого ліміту не їсть; дайджест — бо
  # ключ осідає в Redis. Cookie зашифрована, тож чужого ключа собі не вигадати. Сесію вже розібрано вище в стеку.
  def signed_in_key
    Digest::SHA256.hexdigest("#{session["session_id"]}:#{session["ps"]}") if session["ps"]
  end

  def client_key
    signed_in_key || network
  end
end

# ---------------------------------------------------------------------------
# 3. GLOBAL THROTTLE — 300 requests per 5 minutes per IP, 3000 per signed-in session
#
# 🔴 Нова тривога змушує перечитати сторінку кожну вкладку, на яку дивляться (`EwsAlert#broadcast_org_refresh`; до трьох
# разів за 15 с — `application.js`), тож у пожежу спільний ліміт адреси вичерпав би сам сервер. І стеля сесії тому вища:
# вікна одного браузера — одна сесія, і перечитують вони разом.
# ---------------------------------------------------------------------------
Rack::Attack.throttle("req/ip", limit: 300, period: 5.minutes) do |request|
  request.network unless request.signed_in_key || request.path.start_with?("/assets", "/up")
end

Rack::Attack.throttle("req/session", limit: 3000, period: 5.minutes, &:signed_in_key)

# ---------------------------------------------------------------------------
# 4. TELEMETRY INGESTION THROTTLE — protect high-value IoT endpoints
#
# Scanned endpoints (from config/routes.rb & controllers):
#   GET  /trees/:id/telemetry           → TelemetryController#tree_history
#   GET  /gateways/:id/telemetry        → TelemetryController#gateway_history
#   GET  /telemetry/live                → TelemetryController#live
#   POST /provisioning/register         → ProvisioningController#register
#   POST /api/v1/gateways/:id/telemetry → TelemetryController#gateway_uplink
#
# ⚠️ [ARCH.77] Це ЄДИНЕ правило, крізь яке поділ дерева проходить усередині —
# але лише на ОДНОМУ зі своїх шляхів: `gateways/:id/telemetry` живе в обох
# контурах (GET-читання на корені, POST-uplink під `/api/v1`), решта три —
# одноконтурні. Саме через ту одну пару потрібна опційна префікс-група, а не
# два правила: дискримінатор спільний (UID/IP), тож окреме правило дало б тій
# самій поверхні другі 60 запитів на хвилину — тихе подвоєння стелі. Для трьох
# інших шляхів жодного подвоєння не існує; група накриває їхні `/api/v1`-форми
# як мертві дзеркала (404 → лише fail2ban-шум від сканерів).
#
# 🔴 [SEC.29] `[^/]+`, а не `\d+`: роутер приймає будь-який `:id`, а база зводить його
# до числа, тож `/trees/1-x/telemetry` віддавав те саме дерево повз ліміт.
#
# Allows bursts (60 req/min) but blocks sustained spamming.
# Discriminator: Gateway UID (from "X-Gateway-UID" header), signed-in session or IP.
# ---------------------------------------------------------------------------
TELEMETRY_PATH_PATTERN = %r{\A(?:/api/v1)?/((?:trees|gateways)/[^/]+/telemetry|telemetry/live|provisioning/register)}

Rack::Attack.throttle("telemetry/uid", limit: 60, period: 1.minute) do |request|
  if request.path.match?(TELEMETRY_PATH_PATTERN)
    request.env["HTTP_X_GATEWAY_UID"].presence || request.client_key
  end
end

# ---------------------------------------------------------------------------
# 5. LOGIN / AUTH THROTTLE — protect sessions & passwords endpoints
# ---------------------------------------------------------------------------
# [SEC.29] Дієслова — обидва, і це не «про всяк випадок»: `reset_password`
# зареєстровано як **PATCH** (`routes.rb`), тож умова `post?` мовчки виводила
# з-під ліміту єдиний крок ланцюга, що реально МІНЯЄ пароль. Сусідній
# `account_security`-throttle цю вісь уже знав (`%w[PATCH DELETE]`) — розходження
# сиділо в межах одного файла. Over-inclusive тут безпечне: зайве дієслово на
# живому шляху лише рахує запит, якого роутер однаково не прийме.
# `(\.|\z)`, а не `\z`: роутер приймає ті самі шляхи й із суфіксом формату, тож
# `PATCH /reset_password.json` ішов повз ліміт.
Rack::Attack.throttle("logins/ip", limit: 10, period: 1.minute) do |request|
  if request.path.match?(%r{\A/(login|forgot_password|reset_password)(\.|\z)}) &&
     (request.post? || request.patch?)
    request.network
  end
end

# ---------------------------------------------------------------------------
# 5c. ACCOUNT SECURITY THROTTLE [SEC.16] — step-up brute-force guard:
# підбір current_password на password-change / MFA-toggle / erase / ротації
# recovery-кодів. Ключ — сесія: із краденою cookie адресу міняли б щозапиту.
#
# 🔴 [SEC.29] «Усе, крім читання», а не список дієслів: список `PATCH`+`DELETE`
# не виріс разом із `POST …/mfa_recovery_codes`, і перебір пароля через ротацію
# рахував лише загальний ліміт. Повноту стереже
# `spec/security/path_literal_route_consistency_spec.rb`.
# ---------------------------------------------------------------------------
Rack::Attack.throttle("account_security/session", limit: 10, period: 1.minute) do |request|
  request.client_key if request.path.start_with?("/account_security") && !request.get? && !request.head?
end

# ---------------------------------------------------------------------------
# 5a. M2M AUTH THROTTLE — prevent DID enumeration & Ed25519 DoS
# ---------------------------------------------------------------------------
# [SEC.29] Префікс, а не `==`: `/auth/m2m_token/refresh` — окремий POST-маршрут
# ТІЄЇ САМОЇ Ed25519/DID-поверхні, тобто рівно те, від чого правило й ставили
# («DID enumeration & Ed25519 DoS»), — а точне порівняння його не бачило. Клас
# сусідній до дієслівного: там правило дивилось не на те дієслово, тут — не на
# весь шлях, який саме́ ж і декларує захищати.
Rack::Attack.throttle("m2m_auth/ip", limit: 15, period: 1.minute) do |request|
  if request.path.start_with?("/api/v1/auth/m2m_token") && request.post?
    request.network
  end
end

# ---------------------------------------------------------------------------
# 5b'. HELIUM SOS THROTTLE — [ARCH.34 L3] webhook Helium Console.
# Легітимний трафік = поодинокі SOS-ретрансміти аварійної Королеви (частки
# кадру/хв на шлюз); 30/хв на IP душить flood ще до HMAC-перевірки. Префікс, а не
# `==`, — той самий суфікс формату, що й у `logins/ip`.
# ---------------------------------------------------------------------------
Rack::Attack.throttle("helium_sos/ip", limit: 30, period: 1.minute) do |request|
  if request.path.start_with?("/api/v1/telemetry/helium") && request.post?
    request.network
  end
end

# ---------------------------------------------------------------------------
# 6. FAIL2BAN — ban clients that collect too many 404s and refused attempts (401)
#
# Rack::Attack blocklists run *before* the response, so we cannot inspect
# the HTTP status directly. Instead we use a two-phase approach:
#
#   Phase A (after_response): A Rails middleware callback increments a
#           per-client failure counter in the cache on a 404 or a refused attempt.
#   Phase B (blocklist):      On the *next* request from that client, the
#           blocklist checks the counter and bans the client if the threshold
#           is exceeded.
#
# Thresholds: 15 failures within 5 minutes → 30-minute ban.
#
# 🔴 Хто ввійшов, той відповідає лише за себе: бан мережі забирав би дашборд у диспетчера через чужі мертві шляхи
# за тим самим NAT.
# ---------------------------------------------------------------------------
FAIL2BAN_CACHE_PREFIX = "rack::attack:fail2ban:"
FAIL2BAN_MAXRETRY     = 15
FAIL2BAN_FINDTIME     = 5.minutes.to_i
FAIL2BAN_BANTIME      = 30.minutes.to_i

Rack::Attack.blocklist("fail2ban/scanners") do |request|
  ban_key   = "#{FAIL2BAN_CACHE_PREFIX}ban:#{request.client_key}"
  count_key = "#{FAIL2BAN_CACHE_PREFIX}count:#{request.client_key}"
  store     = Rack::Attack.cache.store

  # Already banned?
  if store.read(ban_key)
    true
  else
    count = store.read(count_key).to_i
    if count >= FAIL2BAN_MAXRETRY
      # Ban the client for the configured bantime
      store.write(ban_key, true, expires_in: FAIL2BAN_BANTIME)
      true
    else
      false
    end
  end
end

# Phase A: After each response, track failures per client.
module RackAttackFailCounter
  class Middleware
    def initialize(app)
      @app = app
    end

    def call(env)
      status, headers, body = @app.call(env)
      request = Rack::Attack::Request.new(env)

      if status == 404 || (status == 401 && attempt?(request))
        count_key = "#{FAIL2BAN_CACHE_PREFIX}count:#{request.client_key}"
        store = Rack::Attack.cache.store

        # Atomic increment — avoids race conditions under concurrent requests.
        store.increment(count_key, 1, expires_in: FAIL2BAN_FINDTIME)
      end

      [ status, headers, body ]
    end

    private

    # 🔴 Захищена сторінка віддає людині без сесії форму входу з тим самим 401. Лічити такий показ —
    # банити всю контору за одним NAT, щойно пʼятнадцятеро відкриють сайт. Спроба — це токен або запис.
    def attempt?(request)
      request.get_header("HTTP_AUTHORIZATION").present? || !(request.get? || request.head?)
    end
  end
end

Rails.application.config.middleware.insert_after Rack::Attack, RackAttackFailCounter::Middleware

# ---------------------------------------------------------------------------
# 7. REFUSAL — a ready string, no rendering: the limit stands exactly where CPU is dearest
#
# 🔴 Браузерові — сторінка, решті — JSON. На не-HTML відповідь Turbo перезавантажує вкладку цілком, і замість списку
# тривог на екрані лишився б голий JSON: без скрипта й сокета він уже не оновиться. Сторінка вертається сама. Текст —
# усіма мовами застосунку одразу: чий це екран, край не знає. Іконка своя, бо без неї браузер іде по /favicon.ico, а
# той 404 годує бан.
# ---------------------------------------------------------------------------
RACK_ATTACK_REFUSAL = lambda do |request, status:, error:, notice:, retry_after:|
  html = request.get_header("HTTP_ACCEPT").to_s.include?("text/html")
  say = ->(locale) { I18n.t(notice, scope: "errors.edge", locale: locale, minutes: FAIL2BAN_BANTIME / 60) }
  body = html ? <<~HTML : JSON.generate({ error: error })
    <!doctype html>
    <html lang="en">
      <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <meta name="color-scheme" content="light dark">
        <meta http-equiv="refresh" content="#{retry_after}">
        <link rel="icon" href="/icon.png">
        <title>Silken Net // #{status}</title>
      </head>
      <body>
        #{I18n.available_locales.map { |locale| %(<p lang="#{locale}">#{say.(locale)}</p>) }.join}
      </body>
    </html>
  HTML

  headers = {
    "content-type" => "#{html ? "text/html" : "application/json"}; charset=utf-8",
    "retry-after" => retry_after.to_s
  }

  [ status, headers, [ body ] ]
end

Rack::Attack.throttled_responder = lambda do |request|
  window = request.env.fetch("rack.attack.match_data")

  RACK_ATTACK_REFUSAL.call(
    request,
    status: 429,
    error: "Rate limit exceeded",
    notice: :throttled,
    retry_after: window[:period] - window[:epoch_time] % window[:period] # до кінця вікна, а не на ціле вікно
  )
end

# Вкладка натрапляє на бан будь-якої миті, а не на його початку, тож перепитує щохвилини; читання бану не подовжує.
Rack::Attack.blocklisted_responder = lambda do |request|
  RACK_ATTACK_REFUSAL.call(request, status: 403, error: "Forbidden", notice: :banned, retry_after: 1.minute.to_i)
end

# ---------------------------------------------------------------------------
# 8. OBSERVABILITY — log every throttle/block/ban to Rails.logger
# ---------------------------------------------------------------------------
ActiveSupport::Notifications.subscribe("throttle.rack_attack") do |_name, _start, _finish, _id, payload|
  request = payload[:request]
  Rails.logger.warn(
    "[Rack::Attack] Throttled #{request.ip} on #{request.request_method} #{request.path} " \
    "(matched: #{request.env['rack.attack.matched']})"
  )
end

ActiveSupport::Notifications.subscribe("blocklist.rack_attack") do |_name, _start, _finish, _id, payload|
  request = payload[:request]
  Rails.logger.warn(
    "[Rack::Attack] Blocked #{request.ip} on #{request.request_method} #{request.path} " \
    "(matched: #{request.env['rack.attack.matched']})"
  )
end

ActiveSupport::Notifications.subscribe("track.rack_attack") do |_name, _start, _finish, _id, payload|
  request = payload[:request]
  Rails.logger.info(
    "[Rack::Attack] Tracked #{request.ip} on #{request.request_method} #{request.path} " \
    "(matched: #{request.env['rack.attack.matched']})"
  )
end

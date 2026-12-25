# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

class AuditLog < ApplicationRecord
  # --- КОНСТАНТИ ---
  # Namespace для pg_advisory_xact_lock — ізолює chain locks від інших advisory locks
  CHAIN_LOCK_NS = 827_549_841
  # Генезис-хеш для першого запису в ланцюзі організації
  GENESIS_HASH = "GENESIS"

  # Скільки порваних рядків ланцюга називає звіт; решта — числом.
  BROKEN_ROWS_LIMIT = 20

  # --- ЗВ'ЯЗКИ ---
  belongs_to :user
  # [ARCH.57] nil = ГЛОБАЛЬНИЙ системний ланцюг (org-less привілейовані дії:
  # SystemParameter-зміни). Кожен ланцюг ізольований per organization_id;
  # NULL-група — окремий ланцюг з advisory-lock ключем 0 (org.id ≥ 1, колізії нема).
  belongs_to :organization, optional: true
  belongs_to :auditable, polymorphic: true, optional: true

  # --- ВАЛІДАЦІЇ ---
  validates :action, presence: true
  # ⚠️ [SEC.18] Стелі довжини на `ip_address` НЕМАЄ свідомо: колонка несе шифротекст
  # (≈64 символи вже для IPv4), і колишні 45 відкидали б КОЖЕН запечатаний рядок на
  # першому ж повторному `save` (валідація бачить уже шифротекст).

  # --- КОЛБЕКИ ---
  # Замок ланцюга — ПЕРШИМ, ще до печатки: народжуючи ключ, вона пише рядок людини (`lock_chain!`).
  before_create { self.class.lock_chain!(organization_id) }
  # [SEC.25 Ф2] Мітку «виконавець прийшов ззовні» синхронний рядок ставить собі сам, ПЕРЕД хешем: шляхові
  # через чергу її кладе `Auditable#with_acting_context`, бо у воркері `Current` порожній.
  before_create :mark_acting_context
  # ⚖️ [SEC.18 форма B — crypto-shredding, founder 2026-11-04] ip/ua шифруються ключем
  # СУБʼЄКТА (актора `user_id` — це його запит і його адреса) ДО хешу: ланцюг хешує
  # ШИФРОТЕКСТ, тож знищення ключа (`Gdpr::AnonymizeUserService`) стирає дані, не
  # зсунувши жодного байта payload. Порядок оголошення несучий — печатка ПЕРЕД хешем.
  # Рядка «без субʼєкта», для якого ip/ua треба було б просто не писати, не існує:
  # `user_id` — NOT NULL + FK + обовʼязковий `belongs_to`, тож відкритого тексту
  # шлях запису не має взагалі (без ключа запис падає, а не пише як є).
  before_create :seal_subject_pii
  # Immutable Integrity Chain: кожен запис містить SHA-256 хеш
  # попереднього запису + payload, утворюючи локальний блокчейн per organization
  before_create :compute_chain_hash

  # [ARCH.57] Append-only: мутація бізнес-полів тихо ламає hash-ланцюг
  # (verify_chain_integrity), тож програмного шляху зміни не існує. Мутабельний лише
  # механічний `updated_at`. delete_all/update_all обходять колбеки — org-каскад
  # закрито restrict_with_error. [DOC-T.131 · W5] Архівні колонки (`ipfs_cid`,
  # `archive_requested_at`) писала лише нога Filecoin, знята зрізом W5; самі колонки
  # знято міграцією `RemoveW5VendorColumns`.
  MUTABLE_COLUMNS = %w[updated_at].freeze

  before_update :forbid_business_field_mutation!
  before_destroy { raise ActiveRecord::ReadOnlyRecord, "AuditLog append-only [ARCH.57]" }

  # --- СКОУПИ ---
  scope :recent, -> { order(created_at: :desc) }
  scope :by_action, ->(action) { where(action: action) if action.present? }
  scope :by_user, ->(user_id) { where(user_id: user_id) if user_id.present? }
  scope :for_period, ->(from, to) { where(created_at: from..to) if from.present? && to.present? }

  # [ARCH.122, ⚖️ founder 2026-10-24] Голови ВСІХ ланцюгів, по одній на `organization_id`
  # (NULL — системний), одним `DISTINCT ON`. Голова — за ТИМ САМИМ визначенням, що в обох
  # писачів нижче: останній за `id` у межах організації, не глобально останній за часом.
  # Порядок (NULL першим, далі за id організації) — частина контракту кореня якоря.
  def self.chain_heads
    select("DISTINCT ON (organization_id) organization_id, chain_hash")
      .reorder(Arel.sql("organization_id ASC NULLS FIRST, id DESC"))
      .map { |row| [ row.organization_id, row.chain_hash ] }
  end

  # ---------------------------------------------------------------------------
  # Hot-Path: асинхронний запис через Sidekiq (не блокує основну дію користувача)
  # ---------------------------------------------------------------------------
  def self.record_async!(attrs)
    AuditLogWorker.perform_async(attrs.deep_stringify_keys)
  end

  # Імʼя людини, про яку рядок, — таким, яким його сміє бачити організація журналу: перенесеної людини профіль їй уже
  # 404, і номер не каже, хто пішов. У сам рядок імені не кладемо: він незмінний, а стирання мусить діяти [SEC.18].
  def target_person_name
    auditable&.name_for(organization_id) if auditable_type == "User"
  end

  # Замок одного ланцюга до кінця транзакції: хеш рядка спирається на попередній, тож писачі одного ланцюга йдуть по
  # черзі, а різних — не чекають одне одного. Системний ланцюг (`nil`) має ключ 0.
  # 🔴 Береться ПЕРШИМ, до змін у рядку організації чи людини: INSERT журналу просить обидва по зовнішніх ключах, і хто
  # тримав би їх, чекаючи на замок, стояв би навхрест із тим, хто вже пише під ним, — Postgres обриває одного з двох.
  def self.lock_chain!(organization_id)
    Prosopite.pause if defined?(Prosopite) # повторюється на кожен рядок навмисно, як і в `compute_chain_hash`
    connection.execute("SELECT pg_advisory_xact_lock(#{CHAIN_LOCK_NS}, #{organization_id.to_i})")
  ensure
    Prosopite.resume if defined?(Prosopite)
  end

  # ---------------------------------------------------------------------------
  # Hot-Path: масовий запис через insert_all (один INSERT замість N)
  # Chain hashes обчислюються послідовно per organization перед вставкою.
  # ---------------------------------------------------------------------------
  def self.bulk_record!(entries)
    return if entries.blank?

    now = Time.current
    rows = entries.map do |entry|
      entry.reverse_merge(created_at: now, updated_at: now, metadata: {}).stringify_keys
    end

    transaction do
      rows_by_org = rows.group_by { |r| r["organization_id"] }
      rows_by_org.each_key { |org_id| lock_chain!(org_id) }

      # [SEC.18] Та сама печатка, що `before_create :seal_subject_pii`, і так само ДО
      # хешу — `insert_all` колбеків не кличе, тож без цього рядка bulk писав би ip/ua
      # відкритим текстом у ланцюг, який уже не переписати.
      users = User.where(id: rows.pluck("user_id").uniq).index_by(&:id)
      rows.each { |row| seal_pii!(row, users.fetch(row["user_id"])) }

      rows_by_org.each do |org_id, org_rows|
        previous_hash = where(organization_id: org_id)
                          .order(id: :desc)
                          .pick(:chain_hash) || GENESIS_HASH

        org_rows.each do |row|
          payload = chain_payload_from_row(row)
          row["chain_hash"] = Digest::SHA256.hexdigest("#{previous_hash}|#{payload}")
          previous_hash = row["chain_hash"]
        end
      end

      insert_all(rows)
    end
  end

  # ---------------------------------------------------------------------------
  # Integrity Verification: перевіряє цілісність ланцюга per organization
  # Повертає { valid: true, verified_count: N } або { valid: false, broken_at: ID }
  # ---------------------------------------------------------------------------
  def self.verify_chain_integrity(organization_id)
    logs = where(organization_id: organization_id)
             .where.not(chain_hash: nil)
             .order(:id)

    previous_hash = GENESIS_HASH
    count = 0

    logs.find_each do |log|
      expected = Digest::SHA256.hexdigest("#{previous_hash}|#{log.chain_payload}")
      if expected != log.chain_hash
        return { valid: false, broken_at: log.id, expected: expected, actual: log.chain_hash }
      end

      previous_hash = log.chain_hash
      count += 1
    end

    { valid: true, verified_count: count }
  end

  # [ARCH.66] Порвані ланцюги — ПЕРЕЛІКОМ рядків, а не першим збоєм: журнал append-only, полагодити рядок
  # нічим, і звіт, що спиняється на ньому, про кожен наступний мовчав би. Три ознаки: хеш рядка не
  # сходиться з попереднім збереженим · хешу немає зовсім · голови, яку вже запечатав якір, у журналі
  # немає (так видно хвіст, переписаний РАЗОМ із хешами, — сам собі він не суперечить).
  # ⛔ Стеля: так само переписаних рядків, яких не запечатав жоден якір, не видно нікому.
  def self.broken_chains(sealed_heads: [])
    torn = distinct.pluck(:organization_id).index_with { |org| torn_rows(org) }.reject { |_org, ids| ids.empty? }
    known = where(chain_hash: sealed_heads.map(&:last)).pluck(:organization_id, :chain_hash).to_set
    lost = sealed_heads.reject { |head| known.include?(head) }.group_by(&:first).transform_values(&:size)

    (torn.keys | lost.keys).map do |org|
      { organization_id: org, rows: torn.fetch(org, []).first(BROKEN_ROWS_LIMIT),
        rows_total: torn.fetch(org, []).size, lost_heads: lost.fetch(org, 0) }
    end
  end

  def self.torn_rows(organization_id)
    previous_hash = GENESIS_HASH
    where(organization_id: organization_id).find_each.with_object([]) do |log, torn|
      torn << log.id if log.chain_hash != Digest::SHA256.hexdigest("#{previous_hash}|#{log.chain_payload}")
      previous_hash = log.chain_hash || GENESIS_HASH # дзеркало писача: після рядка без хешу він рахує від нуля
    end
  end
  private_class_method :torn_rows

  # Канонічний payload для chain hash — детермінований рядок з бізнес-полів.
  # [ARCH.57] created_at/ip_address/user_agent У ЛАНЦЮЗІ: без них timestamp/actor-tamper
  # через update_all (повз append-only колбек) був невидимий для verify_chain_integrity.
  # [SEC.18] ip/ua тут — сирі колонки, тобто ШИФРОТЕКСТ: саме тому знищений ключ
  # субʼєкта верифікації не ламає. ⛔ Не підставляти сюди `readable_*`.
  def chain_payload
    self.class.chain_payload_from_row(
      "organization_id" => organization_id,
      "user_id" => user_id,
      "action" => action,
      "auditable_type" => auditable_type,
      "auditable_id" => auditable_id,
      "metadata" => metadata,
      "created_at" => created_at,
      "ip_address" => ip_address,
      "user_agent" => user_agent
    )
  end

  # --- ПРИВАТНІ МЕТОДИ ---

  def self.chain_payload_from_row(row)
    # Сортуємо ключі metadata для детермінованого хешу — на КОЖНОМУ рівні: JSONB переставляє й вкладені,
    # і рядок із ними після читання дав би інший хеш, тобто вічне «порвано». Пласкі хеші не змінились.
    meta = row["metadata"]
    meta_str = meta.is_a?(Hash) ? deep_sorted(meta).to_json : meta.to_s

    [
      row["organization_id"],
      row["user_id"],
      row["action"],
      row["auditable_type"],
      row["auditable_id"],
      meta_str,
      canonical_timestamp(row["created_at"]),
      row["ip_address"].to_s,
      row["user_agent"].to_s
    ].join("|")
  end

  # ⚠️ Стеля: Float від 1e15 і −0.0 JSONB переписує інакше, тож рядок із ним читався б порваним вічно; писачі Float не кладуть.
  def self.deep_sorted(value)
    case value
    when Hash then value.sort_by { |key, _| key.to_s }.to_h.transform_values { |nested| deep_sorted(nested) }
    when Array then value.map { |nested| deep_sorted(nested) }
    else value
    end
  end
  private_class_method :deep_sorted

  # [ARCH.57] Канонічна форма timestamp'а для хешу: UTC + мікросекунди (iso8601(6)
  # ТРІМИТЬ ns → µs — та сама операція, що PG timestamp(6)-серіалізація, тож значення
  # до insert і після reload дають ідентичний рядок незалежно від таймзони процесу).
  # ⚠️ Стеля String-гілки: рядок МУСИТЬ нести явний offset (iso8601) — naive-рядок
  # Time.zone.parse інтерпретує в поточній зоні → хибний tamper при не-UTC Time.zone.
  def self.canonical_timestamp(value)
    return "" if value.blank?

    time = value.acts_like?(:time) ? value : Time.zone.parse(value.to_s)
    time.utc.iso8601(6)
  end

  # [SEC.18] Колонки, що несуть персональне актора і тому печатаються його ключем.
  PII_COLUMNS = %w[ip_address user_agent].freeze

  # AES-256-GCM через `MessageEncryptor` — stdlib Rails, не власна обгортка OpenSSL;
  # AEAD, тож підмінений шифротекст не розшифровується криво, а відмовляє. Шифр
  # заданий ЯВНО, щоб формат рядка не залежав від `use_authenticated_message_encryption`;
  # серіалізатор JSON — Marshal на читанні рядка з бази не вантажимо.
  def self.pii_encryptor(key)
    ActiveSupport::MessageEncryptor.new(Base64.strict_decode64(key), cipher: "aes-256-gcm", serializer: JSON)
  end

  # Мутує ip/ua в `row` (Hash зі string-ключами) на шифротекст ключем `user`.
  # Порожній рядок ключа НЕ народжує: субʼєкт без ip/ua-сліду ключа не має.
  # 🔴 `force_encoding` + `scrub` несучі: Rack віддає заголовки як ASCII-8BIT, а JSON
  # (json 3.x) кидає на БУДЬ-ЯКОМУ не-ASCII байті такого рядка — навіть валідному UTF-8,
  # тож UA з кирилицею валив би перемикання організації й purge фото в 500.
  def self.seal_pii!(row, user)
    present = PII_COLUMNS.select { |col| row[col].present? }
    return if present.empty?

    box = pii_encryptor(user.audit_pii_key!)
    present.each { |col| row[col] = box.encrypt_and_sign(row[col].dup.force_encoding(Encoding::UTF_8).scrub) }
  end

  # [SEC.18] ЄДИНИЙ легальний вихід ip/ua назовні (`AuditLogBlueprint :show`, DSAR):
  # сира колонка несе шифротекст і як є не віддається.
  def readable_ip_address = unseal(ip_address)
  def readable_user_agent = unseal(user_agent)

  private

  # `nil` = стерто. Відмова розшифрування — теж стерто, а не 500: так читаються
  # (а) рядки під ключем, знищеним анонімізацією, якщо субʼєкт потім дістав новий;
  # (б) рядки, записані відкритим текстом ДО печатки (2026-11-04) — вони живуть лише
  # на слотах, що існували до неї; production-бази тоді ще не було.
  def unseal(ciphertext)
    return if ciphertext.blank?

    key = user.audit_pii_key
    return if key.blank?

    self.class.pii_encryptor(key).decrypt_and_verify(ciphertext)
  rescue ActiveSupport::MessageEncryptor::InvalidMessage
    nil
  end

  # ⛔ [SEC.36] Лише на рядок ТІЄЇ організації, в контексті якої діють: під час перемикання запит ще
  # тримає попередню, і її id ліг би в незмінний журнал нової.
  def mark_acting_context
    return unless Current.switched_context? && organization_id == Current.acting_organization_id

    self.metadata = metadata.merge("acting_organization_id" => organization_id)
  end

  def seal_subject_pii
    sealed = attributes.slice(*PII_COLUMNS)
    self.class.seal_pii!(sealed, user)
    assign_attributes(sealed)
  end

  def forbid_business_field_mutation!
    illegal = changed - MUTABLE_COLUMNS
    return if illegal.empty?

    raise ActiveRecord::ReadOnlyRecord,
          "AuditLog append-only [ARCH.57]: спроба змінити #{illegal.join(', ')}"
  end

  def compute_chain_hash
    # Prosopite.pause: запит голови виконується в before_create колбеку і є
    # навмисно повторюваним (один раз на кожен новий запис у ланцюзі).
    Prosopite.pause if defined?(Prosopite)

    # [ARCH.57] created_at входить у payload → фіксуємо ДО хешування, щоб значення
    # в хеші гарантовано збіглося зі збереженим (незалежно від порядку AR-колбеків).
    self.created_at ||= Time.current

    previous_hash = self.class
                      .where(organization_id: organization_id)
                      .order(id: :desc)
                      .pick(:chain_hash) || GENESIS_HASH

    self.chain_hash = Digest::SHA256.hexdigest("#{previous_hash}|#{chain_payload}")
  ensure
    Prosopite.resume if defined?(Prosopite)
  end
end
